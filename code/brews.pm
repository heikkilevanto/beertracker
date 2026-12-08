# Part of my beertracker
# Stuff for listing, selecting, adding, and editing brews


package brews;

use strict;
use warnings;
use feature 'unicode_strings';
use utf8;  # Source code and string literals are utf-8
use URI::Escape qw(uri_escape_utf8);

our $brew_field_order = [
  [ "Name",            "The name of the brew", "r" ],
  [ "ShortName",       "Shorthand name", "a" ],
  [ "BrewType",        "Beer, Cider, Wine, Spirit, etc.", "r" ],
  [ "SubType",         "NEIPA, Imperial Stout, etc." ],
  [ "BrewStyle",       "Style description (West Coast IPA, etc.)" ],
  [ "Tags",            "Space separated tags, e.g. xmas" ],
  [ "ProducerLocation","The brewery or producer" ],
  [ "Country",         "", "a" ],
  [ "Region",          "Region within the country", "a" ],
  [ "Alc",             "Alcohol percentage" ],
  [ "Year",            "Vintage year" ],
  [ "Flavor",          "Hops, grapes, fruit, etc" ],
  [ "Details",         "Additional information" ],
  [ "Released",        'year or full date, e.g. "2019" or "-3d" or "Y"' ],
  [ "Discontinued",    "empty = still available" ],
  [ "FirstSeen",       "auto-set from first tap/glass" ],
  [ "DefPrice",        "Default price per unit" ],
  [ "DefVol",          "Default volume in cl" ],
  [ "Barcode",         "from a label etc" ],
  [ "DetailsLink",     "URL to Untappd or similar" ],
  [ "IsGeneric",       "Check for a generic entry (not a specific brand)" ],
  [ "Parent",          "Parent brew ID if this is a variant" ],
];

################################################################################
# List of brews
################################################################################
sub listbrews {
  my $c = shift; # context

  if ( $c->{edit} ) {
    editbrew($c);
    return;
  }
  print listrecords::listrecords($c,
    qq{WITH users AS (
      SELECT DISTINCT Username FROM glasses
    )
    SELECT
      brews.Id AS "Id_A_link=Brew",
      brews.Name AS "Name_A_cont",
      brews.BrewType || ', ' || brews.SubType AS "Type_A_cont",
      r.rating_count || ';' || r.average_rating || ';' || r.comment_count || ';' || r.rating_list AS "Stats_as=Stats",
      brews.Tags AS "Tags_A",
      COALESCE(NULLIF(brews.Country,''), ploc.Country) AS xCountry,
      (SELECT Id || ':' || Filename FROM photos WHERE Brew = brews.Id ORDER BY Ts DESC LIMIT 1)
        AS "Photo_R3_noheader_nofilter",

      '' AS TR1,
      brews.Alc AS "Alc",
      ploc.Id AS "PlocId_A_link=Location_noheader_cont",
      ploc.Name AS "Producer_A_cont",

      '' AS TR2,
      count(glasses.Id) AS "Count",
      locations.Id AS "LocId_A_link=Location_noheader_cont",
      locations.Name AS "Location_A_as=LocName_cont",
      } . db::lastseen_sql() . qq{ AS "Last",

      users.Username AS xUsername
    FROM brews
    CROSS JOIN users
    LEFT JOIN locations ploc ON ploc.Id = brews.ProducerLocation
    LEFT JOIN glasses ON glasses.Brew = brews.Id AND glasses.Username = users.Username
    LEFT JOIN locations ON locations.Id = glasses.Location
    LEFT JOIN brew_ratings r ON r.Brew = brews.Id AND r.Username = users.Username
    GROUP BY brews.Id, users.Username
    ORDER BY "Last" DESC},
    { where => "xUsername = ?", params => $c->{username}, title => "Brews", sql_limit => 500 });
  return;
} # listbrews

################################################################################
# List latest prices at various locations
################################################################################
sub listbrewprices {
  my $c = shift; # context
  my $brew = shift;
  print "<!-- listbrewprices -->\n";

  my $sql = qq{
    SELECT
      l.Name AS "Location_A",
      g.Volume AS "Vol",
      g.Price AS "Pr",
      count(*) AS "Count",
      strftime('%Y-%m-%d', max(g.Timestamp), '-06:00') AS "LastSeen_90px",
      strftime('%Y-%m-%d', min(g.Timestamp), '-06:00') AS "FirstSeen_90px"
    FROM glasses g
    LEFT JOIN locations l ON l.Id = g.Location
    WHERE g.Price > 0
      AND g.Brew = ?
      AND g.Username = ?
    GROUP BY g.Location, g.Volume, g.Price
    ORDER BY LastSeen_90px DESC
  };
  my ($rowcount) = db::queryarray($c,
      "SELECT count(*) FROM glasses WHERE Price > 0 AND Brew = ? AND Username = ?",
      $brew->{Id}, $c->{username});
  return unless $rowcount;  # no prices at all — hide section

  my $def_summary = "";
  if ( $brew->{DefPrice} && $brew->{DefVol} ) {
    $def_summary = " (def: " . util::unit($brew->{DefVol},"c") . "at " . util::unit($brew->{DefPrice},",-") . ")";
  }

  print "<div onclick='toggleElement(this.nextElementSibling);'>";
  print "Latest prices for <b>$brew->{Name}</b>$def_summary <br/>\n";
  print "</div>\n";

  print "<div style='overflow-x: auto;'>\n";
  print listrecords::listrecords($c, $sql, {
      params => [$brew->{Id}, $c->{username}],
      title => "prices",
      maxrecords => 5,
      no_new_link => 1,
      allbutton => 1,
      hide_headers_default => 1,
  });
  print "</div>\n";

  print "<!-- listbrewprices end -->\n";
  print "<hr/>\n";

} # listbrewprices

################################################################################
sub update_brew_defaults {
  my ($c, $brew_id, $price, $vol) = @_;
  my $rows = db::execute($c, "UPDATE brews SET DefPrice = ?, DefVol = ? WHERE Id = ?", $price, $vol, $brew_id);
  if (!defined $rows || $rows != 1) {
    util::error("Failed to update defaults for brew $brew_id");
  }
  print { $c->{log} } "Updated brew $brew_id DefPrice to $price, DefVol to $vol\n";
} # update_brew_defaults

################################################################################
# List all glasses for the given brew
################################################################################
sub listbrewglasses {
  my $c = shift; # context
  my $brew = shift;
  print "<!-- listbrewglasses -->\n";
  print "<div onclick='toggleElement(this.nextElementSibling);'><br/>";
  print "When and where: </div>\n";
  print "<div style='overflow-x: auto; display:none'>\n";
  # One row per glass: comments are pulled with correlated subqueries, so a
  # glass with several comments does not appear more than once. All glasses
  # are fetched (no sql_limit) so client-side filtering sees the whole
  # history - typing a year in the Date column replaces the old year summaries.
  my $sql = qq{
    SELECT
      g.Id AS "Id_A_link=Full_noheader_nofilter",
      strftime('%Y-%m-%d', g.Timestamp, '-06:00') AS "Date",
      CASE WHEN strftime('%H:%M', g.Timestamp) < '06:00'
           THEN '(' || strftime('%H:%M', g.Timestamp) || ')'
           ELSE strftime('%H:%M', g.Timestamp) END AS "Time",
      g.Volume AS "Vol",
      g.Price AS "Pr",
      (SELECT c.Rating FROM comments c
        WHERE c.Glass = g.Id AND c.Rating IS NOT NULL AND c.Rating != ''
        ORDER BY c.Id DESC LIMIT 1) AS "Rating_as=Rate",
      (CASE WHEN (SELECT count(*) FROM comments c
                  WHERE c.Glass = g.Id
                    AND c.Comment IS NOT NULL AND c.Comment != '') > 0
            THEN '*' ELSE '' END) AS "Com",
      loc.Id   AS "Lid_A_link=Location_noheader_cont",
      loc.Name AS "Location_A_as=LocName_cont"
    FROM glasses g
    LEFT JOIN locations loc ON loc.Id = g.Location
    WHERE g.Brew = ?
      AND g.Username = ?
    ORDER BY g.Timestamp DESC};
  print listrecords::listrecords($c, $sql, {
      params => [$brew->{Id}, $c->{username}],
      title => "Glasses",
      maxrecords => 5,
      no_new_link => 1,
      allbutton => 1,
      hide_headers_default => 1,
      norecmessage => "Not a single glass",
  });
  print "</div>\n";
  print "<!-- listbrewglasses end -->\n";
  print "<hr/>\n";

} # listbrewglasses

################################################################################
# brewdeduplist - List all brews, for selecting those that duplicate the current
################################################################################
sub brewdeduplist {
  my $c = shift; # context
  my $brew = shift;
  print "<!-- brewdeduplist -->\n";
  print "<div onclick='toggleElement(this.nextElementSibling);'>";
  print "<b>Deduplicate</b><br/>\n";
  print "</div>\n";
  print "<div style='display: none;'>\n";
  print "<form method='POST' accept-charset='UTF-8' class='no-print' >\n";
  print "Mark brews that are duplicates of [$brew->{Id}] $brew->{Name} ";
  print "and click here: \n";
  print "<input type=submit name=submit value='Deduplicate' />\n";
  print "<input type=hidden name='o' value='$c->{op}' />\n";
  print "<input type=hidden name='e' value='$c->{edit}' />\n";
  print "<input type=hidden name='dedup' value='1' />\n";
  print "<br/>\n";
  my $extra = {};
  $extra->{refname} = $brew->{Name};
  print listrecords::listrecords($c,
      qq{WITH users AS (
        SELECT DISTINCT Username FROM glasses
      )
      SELECT
        brews.Id AS "Id_A_link=Brew",
        brews.Name,
        '?' AS Sim,
        r.rating_count || ';' || r.average_rating || ';' || r.comment_count || ';' || r.rating_list AS Stats,
        brews.Alc AS Alc,
        brews.BrewType || ', ' || brews.Subtype AS "Type_A",
        brews.Tags AS xTags,
        COALESCE(NULLIF(brews.Country,''), ploc.Country) AS xCountry,
        '' AS TR1,
        'Chk' AS Chk,
        ploc.Name AS Producer,
        count(glasses.Id) AS Count,
        } . db::lastseen_sql() . qq{ AS Last,
        locations.Name AS "Location_C2",
        users.Username AS xUsername
      FROM brews
      CROSS JOIN users
      LEFT JOIN locations ploc ON ploc.id = brews.ProducerLocation
      LEFT JOIN glasses ON glasses.Brew = brews.Id AND glasses.Username = users.Username
      LEFT JOIN locations ON locations.id = glasses.Location
      LEFT JOIN brew_ratings r ON r.Brew = brews.Id AND r.Username = users.Username
      GROUP BY brews.id, users.Username ORDER BY "Last" DESC},
      { where => qq{"Id_A_link=Brew" <> ? AND xUsername = ?},
        params => [$brew->{Id}, $c->{username}], extraparams => $extra,
        browsersortcol => "Sim", title => "Similar brews",
        norecmessage => "No similar brews" });
  print "</form>\n";
  print "</div>\n";
  print "<!-- brewdeduplist end -->\n";
  print "<hr/>\n";
} # brewdeduplist

################################################################################
# Dropdown for selecting/adding BrewType
################################################################################
sub selectbrewtype_dropdown {
  my $c = shift;
  my $selected = shift || "";
  my $disabled = shift || "";
  my $sql = "SELECT DISTINCT BrewType FROM brews WHERE BrewType IS NOT NULL AND BrewType != '' AND BrewType != 'Adjustment' ORDER BY BrewType";
  my $sth = db::query($c, $sql);
  my $opts = "";
  while ( my $bt = $sth->fetchrow_array ) {
    my $escbt = util::htmlesc($bt);
    $opts .= "<div class='dropdown-item' id='$escbt'>$escbt</div>\n";
  }
  return inputs::dropdown($c, "BrewType", $selected, $selected, $opts,
    { disabled => $disabled, simplenew => 1, required => 1 });
} # selectbrewtype_dropdown

################################################################################
# Dropdown for selecting/adding SubType, with brewtype data attribute for cascading
################################################################################
sub selectbrewsubtype_dropdown {
  my $c = shift;
  my $selected = shift || "";
  my $disabled = shift || "";
  my $inputprefix = shift || "";
  my $inputname = $inputprefix . "SubType";
  my $sql = "
    SELECT s.BrewType, s.SubType,
           CASE WHEN r.rn = 1 THEN 1 ELSE 0 END AS is_default
    FROM (SELECT DISTINCT BrewType, SubType FROM brews
          WHERE SubType IS NOT NULL AND SubType != '') s
    LEFT JOIN (
      SELECT BrewType, SubType,
             ROW_NUMBER() OVER (PARTITION BY BrewType ORDER BY COUNT(*) DESC) AS rn
      FROM brews
      WHERE SubType IS NOT NULL AND SubType != ''
      GROUP BY BrewType, SubType
    ) r ON s.BrewType = r.BrewType AND s.SubType = r.SubType
    ORDER BY s.BrewType, s.SubType";
  my $sth = db::query($c, $sql);
  my $opts = "";
  while ( my $st = $sth->fetchrow_hashref ) {
    next unless $st->{SubType};
    my $sub   = util::htmlesc($st->{SubType});
    my $btype = util::htmlesc($st->{BrewType});
    my $defattr = $st->{is_default} ? " data-default='1'" : "";
    $opts .= "<div class='dropdown-item' id='$sub' brewtype='$btype'$defattr>$sub</div>\n";
  }
  # In a nested new-form (inputprefix set) render data-required instead of
  # required, so the hidden filter does not block the outer form's submission
  # (issue #776). initDropdown promotes it to required when the sub-form opens.
  my %ddopts = ( disabled => $disabled, simplenew => 1 );
  if ( $inputprefix ) {
    $ddopts{data_required} = 1;
  } else {
    $ddopts{required} = 1;
  }
  return inputs::dropdown($c, $inputname, $selected, $selected, $opts, \%ddopts);
} # selectbrewsubtype_dropdown

################################################################################
# Editbrew - Show a form for editing a brew record
################################################################################


sub editbrew {
  my $c = shift;
  my $p = {};
  my $submit = "Update";
  my $duplicate_id = $c->{duplicate};
  if ($duplicate_id) {
    # Load the brew to duplicate
    $p = db::getrecord($c, "BREWS", $duplicate_id);
    $p ||= {};
    $p->{Id} = "new";
    $p->{Parent} = $duplicate_id;  # New brew inherits from the duplicated one
    $submit = "Insert";
    print "<b>Duplicating Brew $duplicate_id: $p->{Name}</b><br/>\n";
  } elsif ( $c->{edit} =~ /new/i ) {
    $p->{Id} = "new";
    $p->{BrewType} = "Beer"; # Some decent defaults
    $p->{SubType} = "NEIPA"; # More for guiding the input than true values
    # Country left empty so it can be auto-filled from the selected producer
    print "<b>Inserting a new brew<br/>\n";
    $submit = "Insert";
  } else {
    $p = db::getrecord($c, "BREWS", $c->{edit});
    if ( $p && $p->{Id} ) {
      print "<b>Editing Brew $p->{Id}: $p->{Name}</b><br/>\n";
    }
  }
  if ( $p->{Id} ) {  # found the brew
    print "\n<form method='POST' accept-charset='UTF-8' class='no-print' " .
        "enctype='multipart/form-data'>\n";
    print "<input type='hidden' name='e' value='$p->{Id}' />\n";
    print "<input type='hidden' name='id' value='$p->{Id}' />\n";

    print inputs::inputform($c, "BREWS", $p, undef, undef, undef, undef,
        db::all_tags($c, "BREWS"), $brew_field_order);


    if ( $p->{Id} ne "new" ) {
      # Editing existing record: show Edit button, hide submit
      print "<button type='button' class='edit-enable-btn' onclick=\"enableEditing(this.form); var d=document.getElementById('dropdown-BrewType'); if(d)d.classList.remove('open'); var n=document.querySelector('input[name=\\'Name\\']'); if(n)n.focus();\">Edit</button>\n";
      print "<button type='button' onclick=\"window.location.href='$c->{url}?o=$c->{op}&e=new&duplicate=$p->{Id}'\">Duplicate</button>\n";
      print "<input type='submit' name='submit' value='$submit Brew' class='edit-submit-btn' hidden />\n";
      if ( db::can_delete($c, "BREWS", $p->{Id}) && !photos::has_photos($c, "Brew", $p->{Id}) ) {
        print "<input type='submit' name='submit' value='Delete Brew' class='edit-submit-btn' hidden />\n";
      }
    } else {
      # New record: normal submit button
      print "<input type='submit' name='submit' value='$submit Brew' />\n";
    }
    print "<a href='$c->{url}?o=$c->{op}'><span>Cancel</span></a>\n";
    print "<br/>\n";

    # Come back to here after updating
    print "<input type='hidden' name='o' value='$c->{op}' />\n";
    print "</form>\n";
    if ( $p->{Id} ne "new" ) {
      # Search line: producer (if SearchLink set), untappd, ddg
      my $prodname = "";
      my $search_html = "Search: ";
      if ($p->{ProducerLocation}) {
        my $prod = db::getrecord($c, "LOCATIONS", $p->{ProducerLocation});
        if ($prod) {
          $prodname = $prod->{Name} // "";
          if ($prod->{SearchLink}) {
            my $sq = $prod->{SearchLink} . uri_escape_utf8($p->{Name});
            $search_html .= util::extlink($sq, "producer") . " ";
          }
        }
      }
      my $prodprefix = "";
      $prodprefix = "$prodname " if ($prodname);
      my $uq = uri_escape_utf8($prodprefix . ($p->{Name} // ""));
      $search_html .= util::extlink("https://untappd.com/search?q=$uq", "untappd") . " ";
      if ($p->{BrewType} =~ /^Wine/i) {
        $search_html .= util::extlink("https://www.vivino.com/search/wines?q=$uq", "vivino") . " ";
      } elsif ($p->{BrewType} =~ /^Cider/i) {
        my $ciderq = uri_escape_utf8(($p->{ShortName} || $p->{Name} || ""));
        $search_html .= util::extlink("https://www.ciderexpert.com/Cider/SearchList?query=$ciderq", "ciderexpert") . " ";
      } elsif ($p->{BrewType} =~ /^Spirit/i) {
        my $spiritq = uri_escape_utf8(($p->{ShortName} || $p->{Name} || ""));
        $search_html .= util::extlink("https://distiller.com/search?term=$spiritq", "distiller") . " ";
      }
      my $gq = uri_escape_utf8($prodprefix . ($p->{Name} // "") . " beer");
      $search_html .= util::extlink("https://duckduckgo.com/?q=$gq", "search");
      print "$search_html<br/>\n";
      print "<hr/>\n";
      my $return_url = "$c->{url}?o=$c->{op}&e=$p->{Id}";
      print photos::thumbnails_html($c, 'Brew', $p->{Id});
      print photos::photo_form($c, brew => $p->{Id}, public_default => 1, return_url => $return_url);
      print "&nbsp;<a href='$c->{url}?o=Comment&e=new&brew=$p->{Id}&commenttype=brew'><span>(new comment)</span></a>\n";
      print "<hr/>\n";
      print "<div style='overflow-x: auto;'>\n";
      print listrecords::listrecords($c, comments::comments_list_sql(), {
          where => q{EXISTS (SELECT 1 FROM comments c2
                     LEFT JOIN glasses g2 ON g2.Id = c2.Glass
                     WHERE c2.Id = "Id_A_link=Comment"
                       AND (c2.Brew = ? OR g2.Brew = ?))
                     AND xUsername = ?},
          params => [$p->{Id}, $p->{Id}, $c->{username}],
          title => "Comments",

          hide_headers_default => 1,
          no_new_link => 1,
          wrapper_id => "ratings",
          norecmessage => "No comments for $p->{Name}",
      });
      print "</div>\n";
      print "<hr/>\n";
      listbrewrelations($c, $p);
      listbrewtaps($c, $p);
      listbrewprices($c, $p);
      listbrewglasses($c, $p);
      brewdeduplist($c, $p);
    }
  } else {
    print "Oops - Brew id '$c->{edit}' not found <br/>\n";
  }
} # editbrew


################################################################################
# listbrewrelations - Show parent/child relationships for a brew
################################################################################
sub listbrewrelations {
  my $c = shift;
  my $brew = shift;

  my $parent = undef;
  if ( $brew->{Parent} ) {
    $parent = db::getrecord($c, "BREWS", $brew->{Parent});
  }

  my $sth = db::query($c, "SELECT * FROM BREWS WHERE Parent = ? ORDER BY Name", $brew->{Id});
  my $children = $sth->fetchall_arrayref({});

  return unless ($parent || @$children);

  print "<!-- listbrewrelations -->\n";

  if ($parent) {
    print "Inherits from: <a href='$c->{url}?o=$c->{op}&e=$parent->{Id}'><span>[$parent->{Id}] $parent->{Name}</span></a><br/>\n";
    brewfielddiff($c, $parent, $brew, "Parent", "This brew");
  }

  if (@$children) {
    print "Variants of this brew:<br/>\n";
    foreach my $child (@$children) {
      print "<a href='$c->{url}?o=$c->{op}&e=$child->{Id}'><span>[$child->{Id}] $child->{Name}</span></a><br/>\n";
      brewfielddiff($c, $brew, $child, "This brew", $child->{Name});
    }
  }

  print "<hr/>\n";

} # listbrewrelations

################################################################################
# brewfielddiff - Print a table of differing fields between two brew records
################################################################################
sub brewfielddiff {
  my $c    = shift;
  my $base = shift;  # hashref - the reference brew (left column)
  my $comp = shift;  # hashref - the brew to compare (right column)
  my $baselabel = shift || "Base";
  my $complabel = shift || "This brew";

  my @diffs;
  foreach my $field ( db::tablefields($c, "BREWS", "Id|Parent", 1) ) {
    my $bval = $base->{$field} // "";
    my $cval = $comp->{$field} // "";
    next if ($bval eq $cval);
    my $bdisp = "&mdash;";
    $bdisp = util::htmlesc($bval) if ($bval ne "");
    my $cdisp = "&mdash;";
    $cdisp = util::htmlesc($cval) if ($cval ne "");
    push @diffs, "<tr><td>$field</td><td>$bdisp</td><td>&rarr;</td><td>$cdisp</td></tr>\n";
  }
  if (@diffs) {
    print "<table>\n";
    print "<tr><th>Field</th><th>$baselabel</th><th></th><th>$complabel</th></tr>\n";
    print @diffs;
    print "</table>\n";
  }
} # brewfielddiff

################################################################################
# Select a brew
# A key component of the main input form
################################################################################
# TODO - Display the brew details under the selection, with an edit link

sub selectbrew {
  my $c = shift; # context
  my $selected = shift || "";  # The id of the selected brew
  my $brewtype = shift || "";
  my $disable_new = shift || "";

  # The opts list is expensive (large join over all brews). Cache it per user
  # and brewtype for the lifetime of the FastCGI process; cleared after POSTs.
  my $cache_key = "selectbrew_opts:$c->{username}:$brewtype";
  my $opts = cache::get($c, $cache_key);

  if ( !defined $opts ) {
    my $sql = "
      SELECT
        BREWS.Id, BREWS.Brewtype, BREWS.SubType, Brews.Name,
        BREWS.IsGeneric,
        Locations.Name AS Producer,
        BREWS.Alc,
        BREWS.DefPrice,
        BREWS.DefVol,
        BREWS.Tags,
        GROUP_CONCAT(DISTINCT SeenLocations.Name) AS SeenAt,
        br.rating_count,
        br.average_rating,
        br.comment_count,
        br.rating_list
      FROM BREWS
      LEFT JOIN GLASSES ON GLASSES.Brew = BREWS.ID
      LEFT JOIN LOCATIONS ON LOCATIONS.Id = BREWS.ProducerLocation
      LEFT JOIN LOCATIONS AS SeenLocations ON SeenLocations.Id = GLASSES.Location
      LEFT JOIN (SELECT brew, rating_count, average_rating, comment_count, rating_list
                 FROM brew_ratings WHERE Username = ?) br ON br.brew = BREWS.Id
      WHERE (BREWS.Discontinued IS NULL OR BREWS.Discontinued = '')
      GROUP BY BREWS.id
      ORDER BY max(GLASSES.Timestamp) DESC
      ";
    my $list_sth = db::query($c, $sql, $c->{username});

    $opts = "";
    while ( my ($id, $bt, $su, $na, $generic, $pr, $alc, $defprice, $defvol, $tags, $seenat, $rating_count, $average_rating, $comment_count, $rating_list )  = $list_sth->fetchrow_array ) {
      my $disp = "";
      if ($pr && $na !~ /\Q$pr\E/ ) {
        $disp .= "<i><span style='font-size: x-small;'>$pr:</span></i> ";
      }
      $disp .= "<b>$na</b>" if ($na);
      $disp .= " <span style='font-size: xx-small;'>";
      $disp .= " " . util::unit($alc, "%") if $alc;
      my $style_html = styles::brewstyledisplay($c, $bt, $su, "brew:$id '$na' $bt/" . ($su // ""), $tags);
      # Remove main type if there's a subtype (e.g., [Wine,Red] -> [Red])
      if ($su) {
        $style_html =~ s/\[$bt,([^\]]+)\]/[$1]/;
      }
      $disp .= $style_html;
      $disp .= "&nbsp;(Gen)" if $generic;
      $disp .= " " . comments::avgratings($c, $rating_count, $average_rating, $comment_count, $rating_list) if (!$generic);
      $disp .= "</span>";
      $alc = $alc || "";
      $defprice = $defprice || "";
      $defprice = " $defprice" if ($defprice =~ /^-\d/);  # Leading space = container price; JS will pre-fill with space so onfocus trim activates
      $defvol = $defvol || "";
      $seenat = $seenat || "";
      my $tags_str = "";
      if ($su) {
          $tags_str = lc($su);
      }
      my $tags_attr = "";
      $tags_attr = " tags='" . util::htmlesc($tags_str) . "'" if ($tags_str);
      $opts .= "<div class='dropdown-item' id='$id' alc='" . util::htmlesc($alc) . "' " .
         "defprice='" . util::htmlesc($defprice) . "' defvol='" . util::htmlesc($defvol) .
         "' brewtype='" . util::htmlesc($bt) . "' seenat='" . util::htmlesc($seenat) . "'$tags_attr>$disp</div>\n";
    }
    cache::set($c, $cache_key, $opts);
  }

  # Look up the display name of the selected brew (cheap primary-key lookup)
  my $current = "";
  if ( $selected ) {
    ($current) = db::queryarray($c, "SELECT Name FROM BREWS WHERE Id = ?", $selected);
    $current //= "";
  }

  my $defaults = {};
  $defaults->{BrewType} = $brewtype if $brewtype;
  my $s = inputs::dropdown( $c, "Brew", $selected, $current, $opts, { table => "BREWS", newfield => $disable_new ? "" : "newbrew", scan => 1, defaults => $defaults, fieldorder => $brew_field_order } );

  return $s;
} # selectbrew

################################################################################
# Deduplicate brews
################################################################################
sub dedupbrews {
  my $c = shift;
  my $id = $c->{edit}; # The brew we keep
  foreach my $paramname ($c->{cgi}->param) {
    if ( $paramname =~ /^Chk(\d+)$/ ) {
      my $dup = $1;
      # Merge all fields from the duplicate before it is deleted.
      # Released/FirstSeen: earliest wins; Discontinued: latest wins; other
      # fields are copied if the kept brew lacks a value, conflicts are logged.
      db::merge_fields($c, "BREWS", $id, $dup,
        { earliest => [qw(Released FirstSeen)], latest => [qw(Discontinued)] });

      my $sql = "UPDATE GLASSES SET Brew = ? WHERE Brew = ?  ";
      print { $c->{log} } "$sql with '$id' and '$dup' \n";
      my $rows = db::execute($c, $sql, $id, $dup);
      util::error("Deduplicate brews: Failed to update glasses") unless $rows;
      print { $c->{log} } "Updated $rows glasses from $dup to $id\n";

      $sql = "UPDATE COMMENTS SET Brew = ? WHERE Brew = ?  ";
      print { $c->{log} } "$sql with '$id' and '$dup' \n";
      $rows = db::execute($c, $sql, $id, $dup);
      util::error("Deduplicate brews: Failed to update comments") unless defined $rows;
      print { $c->{log} } "Updated $rows comments from $dup to $id\n";

      $sql = "UPDATE TAP_BEERS SET Brew = ? WHERE Brew = ?  ";
      print { $c->{log} } "$sql with '$id' and '$dup' \n";
      $rows = db::execute($c, $sql, $id, $dup);
      util::error("Deduplicate brews: Failed to update tap_beers") unless defined $rows;
      print { $c->{log} } "Updated $rows tap_beers from $dup to $id\n";

      $sql = "UPDATE PHOTOS SET Brew = ? WHERE Brew = ?  ";
      print { $c->{log} } "$sql with '$id' and '$dup' \n";
      $rows = db::execute($c, $sql, $id, $dup);
      util::error("Deduplicate brews: Failed to update photos") unless defined $rows;
      print { $c->{log} } "Updated $rows photos from $dup to $id\n";

      $sql = "UPDATE BREWS SET Parent = ? WHERE Parent = ?  ";
      print { $c->{log} } "$sql with '$id' and '$dup' \n";
      $rows = db::execute($c, $sql, $id, $dup);
      util::error("Deduplicate brews: Failed to update child Parent pointers") unless defined $rows;
      print { $c->{log} } "Updated $rows child Parent pointers from $dup to $id\n";

      $sql = "DELETE FROM Brews WHERE Id = ? ";
      $rows = db::execute($c, $sql, $dup);
      util::error("Deduplicate brews: Failed to delete brew '$dup'") unless $rows;
      print { $c->{log} } "Deleted $rows brews with id  $dup\n";
    }
  }
} # dedupbrews

################################################################################
# Fill a brew's Country/Region from its producer when missing.
# Returns ($country, $region). Read-only lookup of LOCATIONS.
################################################################################
sub brew_country_region {
  my $c = shift;
  my $brew_country = shift // "";
  my $brew_region  = shift // "";
  my $producer_id  = shift // "";
  return ($brew_country, $brew_region)
    unless defined $producer_id && $producer_id =~ /^\d+$/;
  my $prod = db::getrecord($c, "LOCATIONS", $producer_id);
  return ($brew_country, $brew_region) unless $prod;
  my $prod_country = $prod->{Country} // "";
  my $prod_region  = $prod->{Region}  // "";
  if ($brew_country eq "" && $prod_country ne "") {
    $brew_country = $prod_country;
  }
  # Corner case: brew has a country but no region - take region from producer
  # only when the producer is in the same country.
  if ($brew_country ne "" && $brew_region eq "" &&
      $prod_country ne "" && $prod_country eq $brew_country && $prod_region ne "") {
    $brew_region = $prod_region;
  }
  return ($brew_country, $brew_region);
} # brew_country_region

################################################################################
# Update a brew, posted from the form in the selection above
################################################################################
sub postbrew {
  my $c = shift; # context
  my $id = shift || $c->{edit};
  my $submit = util::param($c, "submit");
  if ($submit =~ /Delete/i) {
    db::deleterecord($c, "BREWS", $id);
    return $id;
  }
  if ( util::param($c,"dedup") ) {
    dedupbrews($c);
    return;
  }
  if ( $id eq "new" ) {
    my $section = "newbrew"; # as when inserted from main list
    my $name = util::param($c, "newbrewName");
    if ( !$name ) {
      $name = util::param($c, "Name");
      $section = "";
    }
    util::error ("A brew must have a name" ) unless $name;
    #util::error ("A brew must have a type" ) unless util::param($c, "newbrewBrewType");

    # An 'x' tag means "no tags" (same convention as an x price) - clear it.
    my $tagparam = $section . "Tags";
    my $tagval = util::clean_tags(util::param($c, $tagparam));
    if ( $tagval =~ /^x$/i ) {
      $c->{cgi}->param($tagparam, "");
    } elsif ( $tagval eq "" ) {
      my $holiday = qr/(?:^|[^A-Za-z])(?:Jule|Yule|Joulu|Xmas|X-mas|Christmas|Noel|Santa|Nisse)/i;
      $c->{cgi}->param($tagparam, "xmas") if $name =~ $holiday;
    }

    my $defaults = {};
    $defaults->{BrewType} = util::param($c, "selbrewtype");
    $defaults->{IsGeneric} = "0";
    my $pfx = $section;
    my ($brew_country, $brew_region) = brew_country_region($c,
        util::param($c, $pfx . "Country"),
        util::param($c, $pfx . "Region"),
        util::param($c, $pfx . "ProducerLocation"));
    $defaults->{Country} = $brew_country if $brew_country ne "";
    $defaults->{Region}  = $brew_region  if $brew_region  ne "";
    $id = db::insertrecord($c,  "BREWS", $section, $defaults);
    return $id;

  } else {
    util::error ("A brew must have a name" ) unless util::param($c, "Name");
    util::error ("A brew must have a type" ) unless util::param($c, "BrewType");
    $id = db::updaterecord($c, "BREWS", $id,  "");
  }
  return $id;
} # postbrew

################################################################################
# List tap information for the given brew
################################################################################
sub listbrewtaps {
  my $c = shift; # context
  my $brew = shift;
  print "<!-- listbrewtaps -->\n";

  my $sql = qq{
    SELECT * FROM brew_taps WHERE Brew = ? ORDER BY Gone DESC, FirstSeen DESC
  };
  my $sth = db::query($c, $sql, $brew->{Id});
  my $taps = $sth->fetchall_arrayref({});

  my @current = grep { !defined $_->{Gone} } @$taps;
  my @history = grep { defined $_->{Gone} } @$taps;
  my $history_count = scalar(@history);

  my %loc_sum;
  my %loc_cnt;
  my $global_sum = 0;
  my $global_cnt = 0;
  foreach my $tap (@history) {
    next if $tap->{Days} >= 45 || $tap->{Unusual};
    $global_sum += $tap->{Days};
    $global_cnt++;
    $loc_sum{$tap->{Location}} += $tap->{Days};
    $loc_cnt{$tap->{Location}}++;
  }

  my %loc_avg;
  foreach my $loc (keys %loc_cnt) {
    $loc_avg{$loc} = $loc_sum{$loc} / $loc_cnt{$loc} if $loc_cnt{$loc} >= 2;
  }
  my $global_avg = $global_cnt >= 2 ? $global_sum / $global_cnt : undef;

  if (@current) {
    print "<div style='white-space: nowrap;'>\n";
    foreach my $tap (@current) {
      my $marker = ($tap->{Days} >= 45 || $tap->{Unusual}) ? " ???" : "";
      print "<b>#$tap->{Tap}</b> at <b><a href='$c->{url}?o=Location&e=$tap->{Location}'><span>$tap->{LocationName}</span></a></b> since $tap->{Since} ($tap->{Days} days)$marker<br/>\n";
      if (exists $loc_avg{$tap->{Location}}) {
        my $avg = $loc_avg{$tap->{Location}};
        my $remaining = $avg - $tap->{Days};
        if ($remaining > 0) {
          print "&nbsp;&nbsp;&nbsp;<i>Seems to stay on for " . sprintf("%.1f", $avg) . " days, might last about " . sprintf("%.1f", $remaining) . " days</i><br/>\n";
        } else {
          print "&nbsp;&nbsp;&nbsp;<i>Seems to stay on for " . sprintf("%.1f", $avg) . " days, should be empty soon</i><br/>\n";
        }
      }
    }
    print "</div>\n";
  } else {
    print "This beer is not currently on tap anywhere.<br/>\n";
  }

  if ($history_count > 0) {
    print "<br/>\n";
    print "<div onclick='toggleElement(this.nextElementSibling);'>\n";
    print "<b>Tap history, $history_count entries</b><br/>\n";
    print "</div>\n";
    print "<div style='display: none; white-space: nowrap;'>\n";
    foreach my $tap (@history) {
      my $marker = ($tap->{Days} >= 45 || $tap->{Unusual}) ? " ???" : "";
      print "<b>#$tap->{Tap}</b> at <b><a href='$c->{url}?o=Location&e=$tap->{Location}'><span>$tap->{LocationName}</span></a></b> $tap->{Since} to $tap->{GoneFormatted} ($tap->{Days} days)$marker<br/>\n";
    }
    if (defined $global_avg) {
      print "<i>Seems to stay on for " . sprintf("%.1f", $global_avg) . " days</i><br/>\n";
    }
    print "</div>\n";
  } else {
    print "<br/>\n(no tap history)\n";
  }

  print "<hr/>\n";
} # listbrewtaps

################################################################################
# Report module loaded ok
1;
