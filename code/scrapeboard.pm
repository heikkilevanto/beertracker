# Part of my beertracker
# Routines for scraping beer lists and updating brews and producers


package scrapeboard;
use strict;
use warnings;
use feature 'unicode_strings';
use utf8;  # Source code and string literals are utf-8
use JSON;
use URI::Escape qw(uri_escape_utf8);
use HTML::Entities;

################################################################################
# get_scraper_locations($c, $days)
# Returns a list of location names that have a scraper configured,
# sorted by most recently used (via glasses) first.
# If $days is set, only locations with glasses within that many days are returned.
################################################################################

sub get_scraper_locations {
  my $c = shift;
  my $days = shift;
  my $sql = q{
    SELECT l.Name
    FROM locations l
    LEFT JOIN glasses g ON g.Location = l.Id
    WHERE l.Scraper IS NOT NULL
      AND (l.Closed IS NULL OR l.Closed = '')
    GROUP BY l.Id
  };
  my @params;
  if (defined $days) {
    $sql .= " HAVING MAX(g.Timestamp) > datetime('now', ?)";
    push @params, "-$days days";
  }
  $sql .= " ORDER BY MAX(g.Timestamp) DESC, l.Name";
  my $sth = db::query($c, $sql, @params);
  my @locs;
  while (my $row = $sth->fetchrow_hashref) {
    push @locs, $row->{Name};
  }
  return @locs;
} # get_scraper_locations

################################################################################
# Update board: scrape and ensure brews/producers exist in DB
################################################################################

sub updateboard {
  my $c = shift;

  my $locparam = shift;
  $locparam = util::param($c,"loc") unless defined $locparam;

  $c->{scrape_status} = undef;

  my $loc_rec = db::findrecord($c, "LOCATIONS", "Name", $locparam, "collate nocase");
  my $scraper_str = undef;
  $scraper_str = $loc_rec->{Scraper} if ($loc_rec);

  if ($loc_rec && $loc_rec->{Closed}) {
    print { $c->{log} } "updateboard: skipping closed location '$locparam'\n";
    return;  # No scraping for closed places
  }

  if (!$scraper_str) {
    print { $c->{log} } "updateboard: No scraper for '$locparam'\n";
    return;  # No error page
  }

  my ($scriptfile, $arg) = split(' ', $scraper_str, 2);
  my $script = $c->{scriptdir} . $scriptfile;
  $arg = '' unless defined $arg;
  my $json = `timeout 5s perl $script $arg`;
  if ($? != 0) {
    print { $c->{log} } "updateboard: Scraper failed for $locparam (exit " . ($? >> 8) . ")\n";
    return;
  }
  chomp($json);
  if (!$json) {
    print { $c->{log} } "updateboard: No output from scraper for $locparam\n";
    return;
  }

  my $beerlist = eval { JSON->new->utf8->decode($json) };
  if ($@) {
    print { $c->{log} } "updateboard: JSON decode failed for $locparam: $@\n";
    return;
  }

  print { $c->{log} } "updateboard: Scraped " . scalar(@$beerlist) . " beers for $locparam\n";

  # Get location ID (reuse $loc_rec fetched earlier for scraper lookup)
  my $loc_id = $loc_rec->{Id};

  # Fetch current board upfront: tap_num -> { Id, Brew, BrewName, Producer, prices, DefPrice }
  my %current_board;
  my $cur_sth = db::query($c, "
    SELECT ct.Tap, ct.Brew, ct.Id, ct.BrewName, ct.Producer,
           tb.SizeS, tb.PriceS, tb.SizeM, tb.PriceM, tb.SizeL, tb.PriceL,
           b.DefPrice
    FROM current_taps ct
    JOIN tap_beers tb ON tb.Id = ct.Id
    JOIN brews b ON b.Id = ct.Brew
    WHERE ct.Location = ?
  ", $loc_id);
  while (my $row = $cur_sth->fetchrow_hashref) {
    $current_board{$row->{Tap}} = $row;
  }

  my $inserted_brews = 0;
  my $inserted_producers = 0;

  foreach my $e (@$beerlist) {
    my $maker = $e->{maker} || "";
    my $beer = $e->{beer} || "";
    my $style = $e->{type} || "";
    my $alc = $e->{alc} || "";
    my $tap_num = $e->{id};

    # Decode HTML entities to guard against scrapers that don't
    $maker = decode_entities($maker);
    $beer = decode_entities($beer);

    next unless $maker && $beer;  # Skip incomplete entries

    # Check if this tap is unchanged - reuse brew_id without any DB lookups
    my $cur = $current_board{$tap_num};
    if ($cur && ($cur->{BrewName} // '') eq $beer && ($cur->{Producer} // '') eq $maker) {
      $e->{brew_id} = $cur->{Brew};

      # If DB has no prices but scraper does, update prices directly
      my ($sizes, $sp) = util::sizeprices($e->{sizePrice});
      if (@$sizes) {
        my $db_has_prices = $cur->{PriceS} || $cur->{PriceM} || $cur->{PriceL};
        unless ($db_has_prices) {
          db::execute($c,
            "UPDATE tap_beers SET SizeS=?, PriceS=?, SizeM=?, PriceM=?, SizeL=?, PriceL=? WHERE Id=?",
            $sp->{SizeS}, $sp->{PriceS}, $sp->{SizeM}, $sp->{PriceM}, $sp->{SizeL}, $sp->{PriceL}, $cur->{Id});
          print { $c->{log} } "updateboard: Added prices to tap $tap_num ($beer) at location $locparam\n";

          set_defprice_if_needed($c, $cur->{Brew}, $cur->{DefPrice}, $sizes);
        }
      }

      next;
    }

    # Tap is new or changed - ensure producer exists
    # Normalize the scraper's country (e.g. "DK" -> "Denmark") so it can be
    # stored on both the producer and the brew.
    my $scraper_country = $e->{country} // "";
    my $norm_country = "";
    if ($scraper_country ne "" && $scraper_country ne "??") {
      $norm_country = util::normalize_country($c, $scraper_country);
    }
    my $prod_rec = db::findrecord($c, "LOCATIONS", "Name", $maker, "collate nocase");
    # Fall back to OfficialName for scrapers that use variant names
    if (!$prod_rec) {
      $prod_rec = db::findrecord($c, "LOCATIONS", "OfficialName", $maker, "collate nocase");
    }
    my $prod_id;
    if ($prod_rec) {
      $prod_id = $prod_rec->{Id};
      # Update producer country when missing and we have one from the scraper.
      if (($prod_rec->{Country} // "") eq "" && $norm_country ne "") {
        db::execute($c, "UPDATE LOCATIONS SET Country = ? WHERE Id = ?",
          $norm_country, $prod_id);
        print { $c->{log} } "updateboard: Updated producer '$maker' country to '$norm_country'\n";
      }
    } else {
      # Insert new producer, with country when the scraper provided one.
      my @locfields = qw(Name LocType LocSubType);
      my @locvalues = ($maker, 'Producer', 'Beer');
      if ($norm_country ne "") {
        push @locfields, "Country";
        push @locvalues, $norm_country;
      }
      my $loclist = "(" . join( ", ", @locfields ) . ")";
      my $lqlist  = "(" . join( ", ", ( "?" ) x @locfields ) . ")";
      my $sql = "INSERT INTO LOCATIONS $loclist VALUES $lqlist";
      $prod_id = db::insertrow($c, $sql, @locvalues);
      $inserted_producers++;
      print { $c->{log} } "updateboard: Inserted producer '$maker' (id $prod_id)\n";
    }

    # Ensure brew exists
    my $sql_check = "SELECT Id, DefPrice FROM BREWS WHERE Name = ? AND ProducerLocation = ?";
    my ($brew_id, $defprice) = db::queryarray($c, $sql_check, $beer, $prod_id);

    if (!$brew_id) {
      # Insert new brew
      my $short_style = styles::shortbeerstyle($style);
      # Extract year from beer name if present
      my $year = undef;
      if ($beer =~ /(20[123][0-9])/) {
        $year = $1;
      }
      # Fill Country/Region from the producer when missing on the brew.
      # The scraper's country takes precedence for the brew; region still
      # comes from the producer (only when countries match).
      my ($brew_country, $brew_region) =
        brews::brew_country_region($c, $norm_country, "", $prod_id);
      my @fields = qw(Name BrewType SubType BrewStyle Alc ProducerLocation Year);
      my @values = ($beer, 'Beer', $short_style, $style, $alc, $prod_id, $year);
      if ($brew_country ne "") {
        push @fields, "Country";
        push @values, $brew_country;
      }
      if ($brew_region ne "") {
        push @fields, "Region";
        push @values, $brew_region;
      }
      my $fieldlist = "(" . join( ", ", @fields ) . ")";
      my $qlist     = "(" . join( ", ", ( "?" ) x @fields ) . ")";
      my $sql = "INSERT INTO BREWS $fieldlist VALUES $qlist";
      $brew_id = db::insertrow($c, $sql, @values);
      $inserted_brews++;
      print { $c->{log} } "updateboard: Inserted brew '$beer' by '$maker' (id $brew_id)\n";
    } else {
      # Brew already exists - backfill Country/Region when missing.
      my $brew_rec = db::getrecord($c, "BREWS", $brew_id);
      my $cur_country = $brew_rec->{Country} // "";
      my $cur_region  = $brew_rec->{Region}  // "";
      my ($brew_country, $brew_region) =
        brews::brew_country_region($c, $cur_country, $cur_region, $prod_id);
      # Scraper country takes precedence for an existing brew with no country.
      if ($cur_country eq "" && $norm_country ne "") {
        $brew_country = $norm_country;
      }
      my @updates;
      my @updvals;
      if ($cur_country eq "" && $brew_country ne "") {
        push @updates, "Country = ?";
        push @updvals, $brew_country;
      }
      if ($cur_region eq "" && $brew_region ne "") {
        push @updates, "Region = ?";
        push @updvals, $brew_region;
      }
      if (@updates) {
        push @updvals, $brew_id;
        my $sql = "UPDATE BREWS SET " . join( ", ", @updates ) . " WHERE Id = ?";
        db::execute($c, $sql, @updvals);
        print { $c->{log} } "updateboard: Updated brew '$beer' (id $brew_id) country='$brew_country' region='$brew_region'\n";
      }
    }
    $e->{brew_id} = $brew_id;
    my ($sizes) = util::sizeprices($e->{sizePrice});
    set_defprice_if_needed($c, $brew_id, $defprice, $sizes);
  }

  print { $c->{log} } "updateboard: $inserted_brews new brews inserted\n" if $inserted_brews;

  # Log if any tap numbers were renumbered (have fractional part)
  my @renumbered;
  my %seen_tap;
  foreach my $e (@$beerlist) {
    my $tap = $e->{id} // 0;
    my $intpart = int($tap);
    my $frac = $tap - $intpart;
    if ($frac > 0 && !$seen_tap{$intpart}) {
      push @renumbered, $tap;
      $seen_tap{$intpart} = 1;
    }
  }
  if (@renumbered) {
    print { $c->{log} } "updateboard: Duplicate or missing tap numbers renumbered: " . join(", ", sort { $a <=> $b } @renumbered) . "\n";
  }

  # Update taps
  my $taps_changed = taps::update_taps($c, $loc_id, $beerlist, \%current_board);

  $c->{scrape_status} = "${inserted_brews} new brews, ${inserted_producers} new producers, ${taps_changed} taps changed";

  # Redirect back to showing the board, for this location (web context only)
  $c->{redirect_url} = "$c->{url}?o=Board&loc=" . uri_escape_utf8($locparam)
    if $c->{url};
}

# Helper to create a POST form for triggering an operation
sub post_form {
  my ($c, $op, $loc, $label) = @_;
  my $form_id = "form_" . $op . "_" . ($loc || 'none');
  $form_id =~ s/\W/_/g;  # sanitize
  my $form = "<form id='$form_id' method='POST' accept-charset='UTF-8' action='$c->{url}' style='display:inline;'>";
  $form .= "<input type='hidden' name='o' value='$op'>";
  $form .= "<input type='hidden' name='loc' value='" . util::htmlesc($loc) . "'>" if $loc;
  $form .= "</form>";
  $form .= "<a href='#' onclick='document.getElementById(\"$form_id\").submit(); return false;'><i>$label</i></a>\n";
  return $form;
}


# Set DefPrice and DefVol on a brew from the largest scraped size, if not already set
# Args: $c, $brew_id, $defprice (current value, may be undef), $sizes (from util::sizeprices)
sub set_defprice_if_needed {
  my ($c, $brew_id, $defprice, $sizes) = @_;
  return unless @$sizes;
  return if $defprice;
  my $largest = $sizes->[-1];
  db::execute($c, "UPDATE brews SET DefPrice = ?, DefVol = ? WHERE Id = ?",
    $largest->{price}, $largest->{vol}, $brew_id);
  print { $c->{log} } "updateboard: Set brew $brew_id DefPrice=$largest->{price} DefVol=$largest->{vol}\n";
} # set_defprice_if_needed

################################################################################
# Tell Perl the module loaded fine
1;
