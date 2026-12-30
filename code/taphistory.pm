# Part of my beertracker
# Tap Timeline - location tap history visualization (plan 750)
#
# Renders a per-day, per-tap timeline of what beer was on each tap at a
# location. Daily granularity only: each (tap, day) cell shows the single
# most-recent beer that was on that tap that day. Consecutive same-beer days
# are merged with colspan for a Gantt-like look.
#
# Entry points:
#   o=Taps&loc=<name>                            location timeline (default: first scraper loc)
#   o=Taps&loc=<name>&tap=<N>                    single-tap detail (full known history for that tap)
#   o=Taps&loc=<name>&days=14d|30d|3m|6m|1y       number of daily columns (default 30d; a bare number also works)
#   o=Taps&loc=<name>&from=YYYY-MM-DD            anchor day for the first (rightmost) column (default today)

package taphistory;

use strict;
use warnings;
use feature 'unicode_strings';
use utf8;
use open ':encoding(UTF-8)';
use Time::Local qw(timelocal);
use POSIX qw(strftime);
use JSON;
use URI::Escape qw(uri_escape_utf8);

# styles.pm is loaded by index.fcgi via require; call styles::* directly.

# Period tokens -> number of daily columns
my %PERIOD = ( "14d" => 14, "30d" => 30, "3m" => 90, "6m" => 180, "1y" => 365 );

################################################################################
# Helpers
################################################################################

# Foreground color for a hex background, matching styles::brewtextstyle.
sub fg_for {
    my ($c, $hex) = @_;
    $hex =~ s/^#//;
    my ($r, $g, $b) = ($hex =~ /(..)(..)(..)/);
    return "#ffffff" unless $r;
    my $lum = (hex($r) + hex($g) + hex($b)) / 3;
    return $lum < 64 ? "#ffffff" : $c->{bgcolor};
} # fg_for

my @MON_ABBR = qw(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec);
my @WDAY_ABBR = qw(Sun Mon Tue Wed Thu Fri Sat);

# Format a price as Finnish euros: integer -> "54.-", fractional -> "54,50".
sub eurofmt {
    my ($p) = @_;
    return "" unless defined $p && $p ne "";
    $p =~ s/,/./;
    if ($p =~ /^(\d+)(?:\.0+)?$/) { return "$1.-"; }
    $p =~ s/\./,/;
    return $p;
} # eurofmt

# Latest scrape timestamp for a location. The NULL/NULL marker row stores the
# true last-scrape time in LastSeen (FirstSeen is frozen at the row's creation),
# so read LastSeen; fall back to actual beer activity if no marker exists.
sub latest_scrape {
    my ($c, $loc_id) = @_;
    my ($latest) = db::queryarray($c, q{
        SELECT MAX(LastSeen) FROM tap_beers
        WHERE Location = ? AND Tap IS NULL AND Brew IS NULL
    }, $loc_id);
    if (!$latest) {
        ($latest) = db::queryarray($c, q{
            SELECT MAX(ts) FROM (
                SELECT FirstSeen AS ts FROM tap_beers WHERE Location = ?
                UNION SELECT Gone FROM tap_beers
                WHERE Location = ? AND Gone IS NOT NULL
            )
        }, $loc_id, $loc_id);
    }
    return $latest;
} # latest_scrape

# Collect the available prices of a tap_beers row, formatted via eurofmt.
sub keg_prices {
    my ($r) = @_;
    my @p;
    if ($r->{PriceS}) { push @p, eurofmt($r->{PriceS}); }
    if ($r->{PriceM}) { push @p, eurofmt($r->{PriceM}); }
    if ($r->{PriceL}) { push @p, eurofmt($r->{PriceL}); }
    return @p;
} # keg_prices

################################################################################
# Main entry
################################################################################

sub taphistory {
    my $c = shift;

    # Resolve location
    my $locparam = util::param($c, "loc");
    if (!$locparam) {
        my @scraper = scrapeboard::get_scraper_locations($c);
        $locparam = $scraper[0] if @scraper;
    }
    my $locrec = db::findrecord($c, "LOCATIONS", "Name", $locparam, "collate nocase");

    my $view = "timeline";
    $view = "summary" if util::param($c, "view") eq "summary";

    # From parameter: anchor day for the first (rightmost) column, default today
    my $from = util::param($c, "from");
    if (!$from || $from !~ /^\d{4}-\d{2}-\d{2}$/) {
        if ($from && $from =~ /^(\d{1,2})$/) {
            # A bare 1-2 digit number is a month: use the previous occurrence,
            # anchored on the last day of that month.
            my $m = $1 + 0;
            my @t = localtime(time());
            my $cur_m = $t[4] + 1;
            my $y = $t[5] + 1900;
            $y-- if $m >= $cur_m;
            my $nm = ($m == 12) ? 1 : $m + 1;
            my $ny = ($m == 12) ? $y + 1 : $y;
            my $first_next = timelocal(0, 0, 12, 1, $nm - 1, $ny - 1900);
            $from = strftime("%Y-%m-%d", localtime($first_next - 86400));
        } else {
            my @t = localtime(time());
            $from = strftime("%Y-%m-%d", @t);
        }
    }

    # Days: accept either a period token (14d/30d/3m/6m/1y) or a bare number
    my $dp = util::param($c, "days") || "30d";
    my $days = $PERIOD{$dp};
    if (!defined $days && $dp =~ /^\d+$/) {
        $days = $dp + 0;
    }
    $days = 30 unless defined $days;

    if (!$locrec) {
        render_selector_only($c, $locparam, $days, $from, $view);
        return;
    }

    my $loc_id = $locrec->{Id};
    my $locname = $locrec->{Name};

    # Single-tap detail view
    my $tap = util::param($c, "tap");
    if (defined $tap && $tap =~ /^\d+$/) {
        render_single_tap($c, $loc_id, $locname, $tap, $days, $from, $view);
        return;
    }

    if ($view eq "summary") {
        render_summary($c, $loc_id, $locname, $days, $from, $view);
        return;
    }

    render_timeline($c, $loc_id, $locname, $days, $from, $view);
} # taphistory

################################################################################
# Timeline view
################################################################################

sub render_timeline {
    my ($c, $loc_id, $locname, $days, $from, $view) = @_;

    # Reference "now" anchored on the chosen From day (first/rightmost column)
    my $end_ref = "$from 12:00:00";
    my $end_day = dateutil::eff_day_of($end_ref);
    my $start_day = dateutil::date_plus_days($end_day, -($days - 1));

    # Day buckets (effective day D -> local half-open [D 06:00, (D+1) 06:00))
    my @buckets;
    for my $k (0 .. $days - 1) {
        my $D = dateutil::date_plus_days($start_day, $k);
        push @buckets, {
            day   => $D,
            bs    => $D . " 06:00:00",
            be    => dateutil::date_plus_days($D, 1) . " 06:00:00",
        };
    }
    my $env_start = $start_day . " 06:00:00";
    my $env_end   = dateutil::date_plus_days($end_day, 1) . " 06:00:00";
    my $today = strftime("%Y-%m-%d", localtime(time()));

    # Fetch overlapping tap periods
    my $sth = $c->{dbh}->prepare(q{
               SELECT tb.Id, tb.Tap, tb.Brew, b.Name AS BrewName,
               b.ShortName AS brew_shortname,
               b.BrewType, b.SubType, b.BrewStyle, b.Alc, b.Tags, b.IsGeneric,
               COALESCE(NULLIF(b.Country, ''), pl.Country) AS origin_country,
               tb.FirstSeen, tb.Gone, tb.Unusual,
               pl.Name AS ProducerName, pl.ShortName AS prod_shortname,
               pl.Id AS ProducerId,
               br.rating_count, br.average_rating, br.comment_count, br.rating_list,
               tb.SizeS, tb.PriceS, tb.SizeM, tb.PriceM, tb.SizeL, tb.PriceL
        FROM tap_beers tb
        LEFT JOIN brews b ON tb.Brew = b.Id
        LEFT JOIN locations pl ON b.ProducerLocation = pl.Id
        LEFT JOIN brew_ratings br ON br.brew = b.Id AND br.Username = ?
        WHERE tb.Location = ? AND tb.Tap IS NOT NULL AND tb.Brew IS NOT NULL
          AND tb.FirstSeen <= ?
          AND (tb.Gone IS NULL OR tb.Gone >= ?)
        ORDER BY tb.Tap, tb.FirstSeen
    });
    $sth->execute($c->{username}, $loc_id, $env_end, $env_start);

    my %tap_days;     # tap -> [ rec-or-undef ] x N (chronological)
    my %details;      # bid -> info
    my %kegs;         # bid -> [ keg history within the window ]
    my %seen_bid;

    while (my $r = $sth->fetchrow_hashref) {
        my $bid = $r->{Brew};
        my $type = $r->{BrewType} || "";
        my $sub = $r->{SubType} || "";

        unless ($seen_bid{$bid}) {
            $seen_bid{$bid} = 1;
            my $bg = styles::brewcolor($c, "$type,$sub");
            $details{$bid} = {
                name  => ($r->{brew_shortname} || $r->{BrewName}) || "?",
                sub   => $sub || $type || "Unknown",
                style => $r->{BrewStyle} || "",
                prod  => ($r->{prod_shortname} || $r->{ProducerName}) || "",
                prodid=> $r->{ProducerId} || "",
                alc   => $r->{Alc},
                emoji => styles::tag_emojis($r->{Tags}),
                marker => styles::seasonal_marker($r->{Tags}),
                ratings => ($r->{IsGeneric} ? "" : comments::avgratings($c,
                    $r->{rating_count}, $r->{average_rating}, $r->{comment_count},
                    $r->{rating_list})),
                prodflag => styles::country_flag($r->{origin_country}),
                color => "#$bg",
                fg    => fg_for($c, $bg),
            };
        }
        my $d = $details{$bid};

        my $ge = $r->{Gone};
        my $fs_day = substr($r->{FirstSeen}, 0, 10);
        my $ge_day = $ge ? substr($ge, 0, 10) : dateutil::eff_day_of($end_ref);
        my $dur = dateutil::day_diff($fs_day, $ge_day) + 1;  # inclusive of both ends

        my $rec = {
            bid    => $bid,
            kegid  => $r->{Id},
            name   => $d->{name},
            marker => $d->{marker},
            ratings => $d->{ratings},
            style  => $d->{style},
            prod   => $d->{prod},
            prodflag => $d->{prodflag},
            bg     => $d->{color},
            fg     => $d->{fg},
            since  => $fs_day,
            gone   => $ge ? $ge_day : "still on tap",
            days   => $dur,
            fs     => $r->{FirstSeen},
        };

        push @{$kegs{$bid}}, {
            id     => $r->{Id},
            tap    => int($r->{Tap}),
            first  => substr($r->{FirstSeen}, 0, 16),
            gone   => $ge ? substr($ge, 0, 16) : "",
            days   => $dur,
            unusual => $r->{Unusual} ? 1 : 0,
            prices => [ keg_prices($r) ],
        };

        my $tap = int($r->{Tap});
        $tap_days{$tap} = [ (undef) x scalar(@buckets) ] unless exists $tap_days{$tap};
        for my $i (0 .. $#buckets) {
            my $bk = $buckets[$i];
            next unless day_overlap($r->{FirstSeen}, $ge, $bk->{bs}, $bk->{be}, $end_ref);
            next if $ge && $bk->{day} eq $today;
            my $cur = $tap_days{$tap}->[$i];
            if (!defined($cur) || $r->{FirstSeen} gt $cur->{fs}) {
                $tap_days{$tap}->[$i] = $rec;
            }
        }
    }
    $sth->finish;

    my $latest_scrape = latest_scrape($c, $loc_id);

    # Staleness warning (above the table)
    my $warn_html = "";
    if ($latest_scrape) {
        my $ep = dateutil::ts_epoch($latest_scrape);
        if ($ep && (time() - $ep) > 86400) {
            my $days = int((time() - $ep) / 86400);
            my $latest_day = substr($latest_scrape, 0, 10);
            $warn_html = "<div class='scrape-warn'>Warning: latest scrape was "
                . util::htmlesc($latest_day) . " &mdash; about "
                . $days . " day" . ($days == 1 ? "" : "s") . " ago.</div>\n";
        }
    }

    print render_controls($c, $locname, $days, $from, $view);
    print "<div id='details'><span class='close' onclick='closeDetails()'>&#10005;</span>"
        . "<div id='details-body'></div></div>";

    # Pre-rendered [manage] blocks, one per brew (its latest keg in the window,
    # which is the one the timeline offers to manage). tap_timeline.js moves the
    # matching block into the details panel on click, and puts it back here when
    # the panel is rebuilt for another brew.
    my %latest_keg;
    foreach my $bid (keys %kegs) {
        foreach my $k (@{$kegs{$bid}}) {
            $latest_keg{$bid} = $k
                if (!$latest_keg{$bid} || $k->{first} gt $latest_keg{$bid}{first});
        }
    }
    print "<div id='tapforms' hidden>\n";
    foreach my $bid (sort keys %latest_keg) {
        my $k = $latest_keg{$bid};
        print taps::tap_action_form_html($c, $k->{id}, $locname,
            $k->{gone} ? 1 : 0, $k->{unusual} ? 1 : 0);
    }
    print "</div>\n";

    print $warn_html if $warn_html;

    my $N = scalar(@buckets);
    my $today_cols = 1;  # today's column is double width
    my $table_w = 40 + ($N - $today_cols) * 22 + $today_cols * 48 + ($N + 1) * 2;  # + border-spacing
    print "<div class='overflow-auto'>\n"
        . "<table class='timeline' style='width:" . $table_w . "px'>\n";
    # colgroup: tap column + day columns (today gets 44px, others 22px)
    print "<colgroup><col width='40'>";
    for my $bk (reverse @buckets) {
        my $w = ($bk->{day} eq $today) ? 48 : 22;
        print "<col width='$w'>";
    }
    print "</colgroup>\n";
    my $corner = ($from eq $today)
        ? "<th class='tapcol'><span>Tap</span></th>"
        : "<th class='tapcol'><a href='#' onclick='tapClearFrom(); return false;'>"
          . "<span>&laquo;&laquo;</span></a></th>";
    print "<thead><tr>$corner\n";
    my $i = 0;
    for my $bk (reverse @buckets) {
        my ($yyyy, $mm, $dd) = $bk->{day} =~ /^(\d\d\d\d)-(\d\d)-(\d\d)$/;
        my $epoch = timelocal(0, 0, 12, $dd, $mm - 1, $yyyy - 1900);
        my $wday = (localtime($epoch))[6];
        my $weekend = ($wday == 0 || $wday == 6);
        my $is_today = ($bk->{day} eq $today);
        my $cls = "daycol" . ($weekend ? " weekend" : "") . ($is_today ? " today" : "");
        my $is_first = ($i == 0) || ($dd eq "01");
        my ($mon, $daytxt);
        if ($is_today) {
            $mon = "<span class='mon'>" . $MON_ABBR[$mm - 1] . "</span>";
            $daytxt = "<span class='day'>$dd</span>";
        } elsif ($weekend) {
            $mon = "<span class='mon wd'>" . $WDAY_ABBR[$wday] . "</span>";
            $daytxt = "<span class='day'>$dd</span>";
        } elsif ($is_first) {
            $mon = "<span class='mon'>" . $MON_ABBR[$mm - 1] . "</span>";
            $daytxt = "<span class='day'>'" . substr($yyyy, 2) . "</span>";
        } else {
            $mon = "";
            $daytxt = "<span class='day'>$dd</span><span class='mon'>"
                . $MON_ABBR[$mm - 1] . "</span>";
        }
        my $dattr = util::htmlesc($bk->{day});
        if ($is_today) {
            print "<th class='$cls' style='cursor:pointer;' onclick='tapSetFrom(\"$dattr\")'>"
                . "<span class='day'>$dd</span> <span class='mon'>$MON_ABBR[$mm - 1]</span>"
                . "<br/>$yyyy</th>\n";
        } else {
            print "<th class='$cls' style='cursor:pointer;' onclick='tapSetFrom(\"$dattr\")'>"
                . "$mon$daytxt</th>\n";
        }
        $i++;
    }
    print "</tr></thead>\n<tbody>\n";

    for my $tap (sort { $a <=> $b } keys %tap_days) {
        my @cells = build_cells($tap_days{$tap});
        print "<tr>\n";
        print "<td class='tapcol'><a href='$c->{url}?o=Taps&loc="
            . uri_escape_utf8($locname) . "&amp;days=$days&amp;from="
            . util::htmlesc($from) . "&amp;tap=$tap'><span>#$tap</span></a></td>\n";
        for my $cell (@cells) {
            my ($rec, $span) = @$cell;
            if (!defined $rec) {
                print "<td colspan='$span'></td>\n";
            } else {
                my $title = util::htmlesc($rec->{name})
                    . ($rec->{style} ? " — " . util::htmlesc($rec->{style}) : "")
                    . ($rec->{prod} ? " (" . util::htmlesc($rec->{prod}) . ")" : "")
                    . " | " . util::htmlesc($rec->{since});
                print "<td colspan='$span' style='background-color:" . $rec->{bg} . "'>"
                    . "<span class='tap-cell' style='color:" . $rec->{fg} . "' "
                    . "title='" . $title . "' "
                    . "data-brewid='" . util::htmlesc($rec->{bid}) . "' "
                    . "data-kegid='" . util::htmlesc($rec->{kegid}) . "' "
                    . "onclick='showDetails(this)'>"
                    . util::htmlesc($rec->{name})
                    . ($rec->{marker} || "")
                    . ($rec->{prod} ? " <span class='tap-prod'>"
                        . ($rec->{prodflag} ? $rec->{prodflag} . " " : "")
                        . util::htmlesc($rec->{prod}) . "</span>" : "")
                    . ($rec->{ratings} ? " <span class='tap-rating'>"
                        . $rec->{ratings} . "</span>" : "")
                    . "</span></td>\n";
            }
        }
        print "</tr>\n";
    }
    print "</tbody></table>\n</div>\n";
    if ($latest_scrape) {
        my ($sc_day, $sc_time) = $latest_scrape
            =~ /^(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2})/;
        print "<div class='footer'>Last scraped: "
            . util::htmlesc("$sc_day $sc_time") . "</div>\n";
    }

    my $det = JSON->new->encode(\%details);
    my $kegs_json = JSON->new->encode(\%kegs);
    print "<script>\n"
        . "var TAP_DETAILS = $det;\n"
        . "var TAP_KEGS = $kegs_json;\n"
        . "</script>\n";
} # render_timeline

# Half-open overlap test: period covers bucket [bs, be) iff
#   FirstSeen < be  AND  bs < coalesce(Gone, end_ref)
# Timestamps are compared lexically; that is safe because the
# "YYYY-MM-DD HH:MM:SS" format sorts chronologically.
sub day_overlap {
    my ($fs, $ge, $bs, $be, $end_ref) = @_;
    $ge = $end_ref unless $ge;
    return ($fs lt $be) && ($bs lt $ge);
} # day_overlap

# Merge consecutive same-brew (or empty) cells, in display order (most recent first)
sub build_cells {
    my ($daylist) = @_;
    my @disp = reverse(@$daylist);
    my @cells;
    my $i = 0;
    while ($i < @disp) {
        my $rec = $disp[$i];
        my $j = $i;
        while ($j < @disp) {
            my $o = $disp[$j];
            my $same = (!defined($o) && !defined($rec))
                || (defined($o) && defined($rec) && $o->{bid} eq $rec->{bid} && $o->{kegid} eq $rec->{kegid});
            last unless $same;
            $j++;
        }
        push @cells, [ $rec, $j - $i ];
        $i = $j;
    }
    return @cells;
} # build_cells

################################################################################
# Single-tap detail view
################################################################################

# Render one row in the tap detail table
sub _render_tap_detail_row {
    my ($c, $r, $tap, $end_ref) = @_;

    my $ge = $r->{Gone};
    my $fs_day = substr($r->{FirstSeen}, 0, 10);
    my $ge_day = $ge ? substr($ge, 0, 10) : dateutil::eff_day_of($end_ref);
    my $dur = dateutil::day_diff($fs_day, $ge_day) + 1;  # inclusive of both ends
    my $gone_disp = $ge ? substr($ge, 0, 10) : "still on";
    my @prices = keg_prices($r);
    my $price = @prices ? join(" ", map { util::htmlesc($_) } @prices) : "";
    my $unusual = $r->{Unusual} ? "<span style='color: #c44;'>Unusual</span>" : "";

    my $style_disp = styles::brewstyledisplay($c, $r->{BrewType}, $r->{SubType},
        "tap:$tap '" . ($r->{BrewName} // "") . "'", $r->{Tags});
    my $ratings = $r->{IsGeneric} ? "" : comments::avgratings($c,
        $r->{rating_count}, $r->{average_rating}, $r->{comment_count}, $r->{rating_list});
    my $prodname = $r->{prod_shortname} || $r->{ProducerName};
    my $prodflag = styles::country_flag($r->{origin_country});
    $prodname = "$prodflag $prodname" if ($prodflag && $prodname);
    my $brewname = $r->{brew_shortname} || $r->{BrewName};
    my $prod = $prodname
        ? " <a href='$c->{url}?o=Location&e=" . util::htmlesc($r->{ProducerId})
          . "'><span><i>" . util::htmlesc($prodname) . ":</i></span></a>"
        : "";
    my $brew = "<a href='$c->{url}?o=Brew&e=" . util::htmlesc($r->{Brew})
        . "'><span><b>" . util::htmlesc($brewname || "?") . "</b></span></a>";
    my $sep = $c->{mobile} ? "<br/>" : " ";
    my $beer = "$prod$sep$brew";

    print "<tr>";
    print "<td>$style_disp"
        . ($ratings ? "<br/><span style='font-size:x-small;'>$ratings</span>" : "")
        . "</td>";
    print "<td>$beer" . ($unusual ? "<br/>$unusual" : "") . "</td>";
    print "<td>" . util::htmlesc(substr($r->{FirstSeen}, 0, 10))
        . "<br/>" . util::htmlesc($gone_disp) . "</td>";
    my $gl = $r->{my_glasses} || 0;
    print "<td>" . util::unit($dur, "days")
        . ($gl ? "<br/>" . util::unit($gl, "gl") : "") . "</td>";
    print "<td>$price</td>";
    print "</tr>\n";
    return ($dur, $r->{my_glasses} || 0);
} # _render_tap_detail_row

sub render_single_tap {
    my ($c, $loc_id, $locname, $tap, $days, $from, $view) = @_;

    my $end_ref = "$from 12:00:00";

    my $sth = $c->{dbh}->prepare(q{
        SELECT tb.Id, tb.Tap, tb.Brew, b.Name AS BrewName,
               b.ShortName AS brew_shortname,
               b.BrewType, b.SubType, b.BrewStyle, b.Tags, b.IsGeneric,
               COALESCE(NULLIF(b.Country, ''), pl.Country) AS origin_country,
               tb.FirstSeen, tb.Gone, tb.Unusual,
               pl.Name AS ProducerName, pl.ShortName AS prod_shortname,
               pl.Id AS ProducerId,
               br.rating_count, br.average_rating, br.comment_count, br.rating_list,
               (SELECT COUNT(*) FROM glasses g
                 WHERE g.Username = ? AND g.Brew = tb.Brew AND g.Location = ?
                   AND datetime(g.Timestamp) >= datetime(tb.FirstSeen)
                   AND (tb.Gone IS NULL OR datetime(g.Timestamp) <= datetime(tb.Gone))) AS my_glasses,
               tb.SizeS, tb.PriceS, tb.SizeM, tb.PriceM, tb.SizeL, tb.PriceL
        FROM tap_beers tb
        LEFT JOIN brews b ON tb.Brew = b.Id
        LEFT JOIN locations pl ON b.ProducerLocation = pl.Id
        LEFT JOIN brew_ratings br ON br.brew = b.Id AND br.Username = ?
        WHERE tb.Location = ? AND tb.Tap = ? AND tb.Brew IS NOT NULL
        ORDER BY tb.FirstSeen DESC
    });
    $sth->execute($c->{username}, $loc_id, $c->{username}, $loc_id, $tap);

    my $backtxt = "Back to timeline";
    my $backurl = $c->{url} . "?o=Taps&loc=" . uri_escape_utf8($locname)
        . "&amp;days=$days&amp;from=" . util::htmlesc($from);
    if ($view eq "summary") {
        $backtxt = "Back to summary";
        $backurl .= "&amp;view=summary";
    }
    print "<h1>Tap #$tap at " . util::htmlesc($locname) . "</h1>\n";
    print "<p><a href='$backurl'><span>&laquo; $backtxt</span></a></p>\n";

    print "<table class='tap-detail'>\n";
    print "<thead><tr><th>Style</th><th>Beer</th><th>On &ndash; Off</th>"
        . "<th>cnt</th><th>Price</th></tr></thead>\n<tbody>\n";

    my ($total_days, $total_glasses, $kegs) = (0, 0, 0);
    my (%brews, @ratings);
    while (my $r = $sth->fetchrow_hashref) {
        my ($dur, $glasses) = _render_tap_detail_row($c, $r, $tap, $end_ref);
        $total_days += $dur;
        $total_glasses += $glasses;
        $kegs++;
        if (!$brews{$r->{Brew}}) {
            $brews{$r->{Brew}} = 1;
            foreach my $v (split /,/, ($r->{rating_list} // "")) {
                $v =~ s/^\s+|\s+$//g;
                push @ratings, 0 + $v if $v =~ /^\d+(?:\.\d+)?$/;
            }
        }
    }
    print "</tbody>\n";
    if ($kegs) {
        my $nbrews = scalar(keys %brews);
        my $avg_days = sprintf("%.1f", $total_days / $kegs);
        my $avg_rating = "";
        if (@ratings) {
            my $sum = 0;
            $sum += $_ for @ratings;
            my $nr = scalar(@ratings);
            $avg_rating = "<br/>$nr rating" . ($nr == 1 ? "" : "s")
                . " averaging " . sprintf("%.1f", $sum / $nr);
        }
        print "<tfoot><tr><td>$kegs keg" . ($kegs == 1 ? "" : "s") . "</td>"
            . "<td>$nbrews brew" . ($nbrews == 1 ? "" : "s")
            . "$avg_rating</td><td></td><td>" . util::unit($avg_days, "days")
            . ($total_glasses ? "<br/>" . util::unit($total_glasses, "gl") : "")
            . "</td>"
            . "<td></td></tr></tfoot>\n";
    }
    print "</table>\n";
    $sth->finish;
} # render_single_tap

################################################################################
# Summary view
################################################################################

sub plural {
    my ($n, $word, $words) = @_;
    $words = $word . "s" unless defined $words;
    my $w = $word;
    $w = $words if $n != 1;
    return $n . " " . $w;
} # plural

sub style_chip {
    my ($c, $st) = @_;
    my $fg = fg_for($c, $st->{color});
    return "<span class='sum-style' style='background-color:" . $st->{color}
        . ";color:$fg'>" . util::htmlesc($st->{label})
        . " <b>" . $st->{count} . "</b></span>";
} # style_chip

sub render_summary {
    my ($c, $loc_id, $locname, $days, $from, $view) = @_;

    my $today = strftime("%Y-%m-%d", localtime(time()));

    my $sth = $c->{dbh}->prepare(q{
        SELECT tb.Id, tb.Tap, tb.Brew, b.Name AS BrewName,
               b.ShortName AS brew_shortname,
               b.BrewType, b.SubType, b.Tags, b.IsGeneric,
               tb.FirstSeen, tb.Gone,
               br.rating_count, br.average_rating, br.rating_list,
               (SELECT COUNT(*) FROM glasses g
                 WHERE g.Username = ? AND g.Brew = tb.Brew AND g.Location = ?
                   AND datetime(g.Timestamp) >= datetime(tb.FirstSeen)
                   AND (tb.Gone IS NULL OR datetime(g.Timestamp) <= datetime(tb.Gone))
               ) AS my_glasses
        FROM tap_beers tb
        LEFT JOIN brews b ON tb.Brew = b.Id
        LEFT JOIN brew_ratings br ON br.brew = b.Id AND br.Username = ?
        WHERE tb.Location = ? AND tb.Tap IS NOT NULL AND tb.Brew IS NOT NULL
        ORDER BY tb.Tap, tb.FirstSeen
    });
    $sth->execute($c->{username}, $loc_id, $c->{username}, $loc_id);

    my %taps;
    my %all_styles;
    my ($total_kegs, $total_glasses) = (0, 0);

    while (my $r = $sth->fetchrow_hashref) {
        my $tap = int($r->{Tap});
        my $t = $taps{$tap};
        if (!$t) {
            $t = $taps{$tap} = {
                kegs    => 0,
                days    => 0,
                glasses => 0,
                brews   => {},
                styles  => {},
                ratings => {},
                seen_bid => {},
            };
        }
        my $bid = $r->{Brew};
        my $ge = $r->{Gone};
        my $fs_day = substr($r->{FirstSeen}, 0, 10);
        my $ge_day = $today;
        $ge_day = substr($ge, 0, 10) if $ge;
        my $dur = dateutil::day_diff($fs_day, $ge_day) + 1;
        my $gl = $r->{my_glasses} || 0;

        $t->{kegs}++;
        $t->{days} += $dur;
        $t->{glasses} += $gl;
        $t->{brews}{$bid} = 1;
        $total_kegs++;
        $total_glasses += $gl;

        my $type = $r->{BrewType} || "";
        my $sub = $r->{SubType} || "";
        my $label = $sub || $type || "Unknown";
        my $skey = lc($label);
        my $color = "#" . styles::brewcolor($c, "$type,$sub");
        unless ($t->{styles}{$skey}) {
            $t->{styles}{$skey} = { label => $label, count => 0, color => $color };
        }
        $t->{styles}{$skey}->{count}++;
        unless ($all_styles{$skey}) {
            $all_styles{$skey} = { label => $label, count => 0, color => $color };
        }
        $all_styles{$skey}->{count}++;

        if (!$ge) {
            if (!$t->{current} || $r->{FirstSeen} gt $t->{current}{first}) {
                my $name = $r->{brew_shortname} || $r->{BrewName} || "?";
                $t->{current} = {
                    name  => $name,
                    first => $r->{FirstSeen},
                    days  => $dur,
                    color => $color,
                    fg    => fg_for($c, $color),
                };
            }
        }

        unless ($t->{seen_bid}{$bid}) {
            $t->{seen_bid}{$bid} = 1;
            my @rv;
            foreach my $v (split /,/, ($r->{rating_list} // "")) {
                $v =~ s/^\s+|\s+$//g;
                push @rv, 0 + $v if $v =~ /^\d+(?:\.\d+)?$/;
            }
            if (@rv) {
                my $sum = 0;
                $sum += $_ for @rv;
                $t->{ratings}{$bid} = $sum / scalar(@rv);
            } elsif (defined $r->{average_rating} && $r->{average_rating} ne "") {
                $t->{ratings}{$bid} = $r->{average_rating} + 0;
            }
        }
    }
    $sth->finish;

    print render_controls($c, $locname, $days, $from, $view);

    my $ntaps = scalar(keys %taps);
    my @gst = sort { $b->{count} <=> $a->{count} || $a->{label} cmp $b->{label} }
        values %all_styles;
    my $top = "";
    if (@gst) {
        $top = " &middot; most common: " . style_chip($c, $gst[0]);
    }
    print "<div class='sum-overview'><b>" . util::htmlesc($locname) . "</b>: "
        . plural($ntaps, "tap") . " &middot; " . plural($total_kegs, "keg")
        . " &middot; " . plural($total_glasses, "glass", "glasses") . " from taps"
        . $top . "</div>\n";

    my $mobile = 0;
    $mobile = 1 if $c->{mobile};

    print "<div class='overflow-auto'>\n<table class='tap-summary'>\n";
    print "<thead><tr><th>Tap</th><th>Current</th>";
    if ($mobile) {
        print "<th class='num'>Kegs<br/>Beers</th>";
    } else {
        print "<th class='num'>Kegs</th><th class='num'>Beers</th>";
    }
    print "<th class='num'>Avg days</th><th class='num'>Rate<br/>Gl</th>"
        . "<th>Top styles</th></tr></thead>\n<tbody>\n";

    foreach my $tap (sort { $a <=> $b } keys %taps) {
        my $t = $taps{$tap};
        my $tapurl = $c->{url} . "?o=Taps&loc=" . uri_escape_utf8($locname)
            . "&amp;days=$days&amp;from=" . util::htmlesc($from)
            . "&amp;tap=$tap";
        $tapurl .= "&amp;view=summary" if $view eq "summary";
        print "<tr>";
        print "<td><a href='$tapurl'><span>#$tap</span></a></td>";

        my $cur = "&mdash;";
        if ($t->{current}) {
            my $full = $t->{current}{name};
            my @words = split /\s+/, $full;
            my $short = $words[0];
            $cur = "<span class='sum-cur' style='background-color:" . $t->{current}{color}
                . ";color:" . $t->{current}{fg} . "' title='" . util::htmlesc($full) . "'>"
                . util::htmlesc($short) . "</span>"
                . " <span class='sum-n'>(" . $t->{current}{days} . "d)</span>";
        }
        print "<td>$cur</td>";

        my $nbrews = scalar(keys %{$t->{brews}});
        if ($mobile) {
            print "<td class='num'>" . $t->{kegs} . "<br/>" . $nbrews . "</td>";
        } else {
            print "<td class='num'>" . $t->{kegs} . "</td>";
            print "<td class='num'>" . $nbrews . "</td>";
        }

        my $avgdays = sprintf("%.1f", $t->{days} / $t->{kegs});
        print "<td class='num'>$avgdays</td>";

        my $rat = "";
        my $nr = scalar(keys %{$t->{ratings}});
        if ($nr) {
            my $sum = 0;
            $sum += $_ for values %{$t->{ratings}};
            my $avg = $sum / $nr;
            my $rcls = comments::get_rating_class($avg);
            $rat = "(" . sprintf("<b class='%s'>%.1f</b>", $rcls, $avg) . ")<br/>";
        }
        print "<td class='num'>" . $rat
            . util::unit($t->{glasses}, "gl") . "</td>";

        my @st = sort { $b->{count} <=> $a->{count} || $a->{label} cmp $b->{label} }
            values %{$t->{styles}};
        my @chips;
        my $shown = 0;
        foreach my $st (@st) {
            last if $shown >= 3;
            push @chips, style_chip($c, $st);
            $shown++;
        }
        print "<td>" . join(" ", @chips) . "</td>";
        print "</tr>\n";
    }
    print "</tbody></table>\n</div>\n";
} # render_summary

################################################################################
# Controls / selector-only fallback
################################################################################

sub render_controls {
    my ($c, $locname, $days, $from, $view) = @_;
    $view = "timeline" unless defined($view) && $view eq "summary";
    my @locs = scrapeboard::get_scraper_locations($c);
    my $sel = "<label>Taps: <select id='tap-loc' onchange='tapGoto()' "
        . "style='width:5.5em;'>\n";
    for my $l (@locs) {
        my $s = ($l eq $locname) ? " selected" : "";
        $sel .= "<option value='" . util::htmlesc($l) . "'$s>" . util::htmlesc($l) . "</option>\n";
    }
    $sel .= "</select></label>\n";

    my $range = "";
    if ($view ne "summary") {
        my $day = "<select id='tap-days' onchange='tapGoto()'>\n";
        for my $k (qw(14d 30d 3m 6m 1y)) {
            my $v = $PERIOD{$k};
            my $s = ($v == $days) ? " selected" : "";
            $day .= "<option value='$v'$s>$k</option>\n";
        }
        $day .= "</select>\n";
        my $fromf = "<label>From: <input type='text' id='tap-from' size='10' "
            . "value='" . util::htmlesc($from) . "' onfocus='this.select();' "
            . "onchange='tapGoto()' /></label>\n";
        $range = $day . $fromf;
    }

    my $locq = "o=Taps&loc=" . uri_escape_utf8($locname);
    my $rangeq = "&amp;days=$days&amp;from=" . util::htmlesc($from);
    my $tl_url = $c->{url} . "?$locq$rangeq&amp;view=timeline";
    my $sum_url = $c->{url} . "?$locq$rangeq&amp;view=summary";
    my $tl_cls = "";
    $tl_cls = " class='viewactive'" if $view eq "timeline";
    my $sum_cls = "";
    $sum_cls = " class='viewactive'" if $view eq "summary";
    my $tabs = "<span class='tap-tabs'>"
        . "<a href='$tl_url'$tl_cls><span>Timeline</span></a> "
        . "<a href='$sum_url'$sum_cls><span>Summary</span></a>"
        . "</span>\n";
    my $hidden = "<input type='hidden' id='tap-view' value='$view' />\n";
    return "<br/>\n<div class='controls'>$sel$range$tabs$hidden</div>\n";
} # render_controls

sub render_selector_only {
    my ($c, $locparam, $days, $from, $view) = @_;
    my $title = "Tap Timeline";
    $title = "Tap Summary" if defined($view) && $view eq "summary";
    print "<h1>$title</h1>\n";
    print "<p>No scraper location found. Choose a location:</p>\n";
    print render_controls($c, $locparam || "", $days, $from, $view);
} # render_selector_only

1; # Return true for require
