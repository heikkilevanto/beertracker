# Part of my beertracker
# Beer style utilities: colors, display, shortening


package styles;

use strict;
use warnings;
use feature 'unicode_strings';
use utf8;  # Source code and string literals are utf-8
use Carp qw(longmess);

################################################################################
# Brew colors
################################################################################

my %warned; # Track what warnings we have already logged

# Emoji for known brew tags. Unknown tags fall back to a small '#'.
my %TAG_EMOJI = (
  xmas => "\x{1F384}", # 🎄
);

# Returns the background color for the brew
# Takes a style string as the argument. That way it can also
# be used for the few non-brew items that need special color, like restaurants
# Returns just the color string with no prefix.
sub brewcolor {
  my $c = shift;
  my $brew = shift;  # A string with the brew (or location) type
  my $line = shift || "";  # Optional caller context for log messages

  # TODO - Add prefixes for beers
  # TODO - Check against actual brew styles in the db
  my @drinkcolors = (   # color, pattern. First match counts, so order matters
    "003000", "restaurant|bar|night|meal|producer|home|hall|church|null", # regular bg color, no highlight
    "808080", "adjustment", # gray for payment adjustments
    "eac4a6", "wine[, ]+white",
    "801414", "wine[, ]+red",
    "4f1717", "wine[, ]+port",
    "aa7e7e", "wine",
    "f2f21f", "Pils|Lager|Keller|Bock|Helle|IPL|Kölsch",
    "e5bc27", "vienna",
    "7A5C33", "Dark|dunkel|schwarz|juleb|Classic|Altbi|alt",
    "adaa9d", "smoke|rauch|sc?h?lenkerla",
    "350f07", "stout|port|porter|black",
    "1a8d8d", "sour|kriek|framb|lambie?c?k?|gueuze|gueze|geuz|geuez|berl|gose|oud|farm|Sais|Saison|wild",
    "8cf2ed", "booze|spirit|sc?h?nap+s|whisky|coctail",
    "e07e1d", "cider",
    "eaeac7", "weiss|wit|wheat|weizen|white",
    "66592c", "Black IPA|BIPA",
    "9ec91e", "NEIPA|NEPA|New England",
    "b3cc29", "DIPA",
    "c9d613", "IPA|NE|WC",  # pretty late, NE matches pilsNEr
    "d8d80f", "Pale|PA",
    "8B5E14", "Old|Brown|Bruin|Red|Ale|Light|Belg|Trip|Dubbe|Quad|IDA|Vienn" .
              "|Beer|Blond|cream|Irish|bw|cask|mixed|Bitter|English|Amber" .
              "|ESB|Ginger|Table" ,
                # Any kind of ales (after Pale Ale)
    "00ff00", "Non", # non-alcoholic beers
    "dbb83b", "misc|mix|random",
    );

  # Use configured background color as the default first color
  $drinkcolors[0] = $c->{bgcolor};
  $drinkcolors[0] =~ s/^#?([0-9a-f]+).*/$1/i;  # Strip off any leading '#'

  # Strip surrounding brackets only; match against the full string
  (my $type = $brew) =~ s/^\[|\]$//g;

  for ( my $i = 0; $i < scalar(@drinkcolors); $i+=2) {
    my $pat = $drinkcolors[$i+1];
    if ( $type =~ /$pat/i ) {
      return $drinkcolors[$i] ;
    }
  }
  if ( ! $warned{$type} ) {  # Not already warned about this type
    my $logline = $line;
    my $trace = "";
    $trace = longmess("  trace") unless ($line);
    $trace =~ s/\n/\n  /g if $trace;  # Indent trace lines for readability
    print { $c->{log} } "OOPS! Can not get color for '$brew' $logline $trace\n";
    $warned{$type} = 1;
  }
  return  "9400d3"; # dark-violet, aggressive pink to show we don't have a color
}

# Returns a HTML style definition for the brew or style string
# Guesses a contrasting foreground color
sub brewtextstyle {
  my $c = shift;
  my $brew = shift;
  my $line = shift || "";  # Optional caller context for log messages
  my $bkg = brewcolor($c, $brew, $line);
  my $lum = ( hex($1) + hex($2) + hex($3) ) /3  if ($bkg =~ /^(..)(..)(..)/i );
  my $fg = $c->{bgcolor};
  if ($lum < 64) {  # If a fairly dark color
    $fg = "#ffffff"; # put white text on it
  }
  return "style='background-color:#$bkg;color:$fg;'";
}

# Returns HTML with an emoji for each known tag. Unknown tags get a small '#'.
sub tag_emojis {
  my $tags = shift // "";
  my $html = "";
  foreach my $tag ( split /\s+/, $tags ) {
    next unless $tag;
    $tag =~ s/^#+//;
    next unless $tag;
    $tag = lc($tag);
    if ( exists $TAG_EMOJI{$tag} ) {
      $html .= $TAG_EMOJI{$tag};
    } else {
      $html .= "<span style='font-size: smaller;'>#</span>";
    }
  }
  return $html;
} # tag_emojis

# Emoji for tags that mark a seasonal beer. Returns the first matching marker,
# or an empty string.
my %SEASONAL_MARKER = (
  xmas => "\x{1F384}", # 🎄
);

sub seasonal_marker {
  my $tags = shift // "";
  foreach my $tag ( split /\s+/, $tags ) {
    next unless $tag;
    $tag =~ s/^#+//;
    next unless $tag;
    $tag = lc($tag);
    return $SEASONAL_MARKER{$tag} if exists $SEASONAL_MARKER{$tag};
  }
  return "";
} # seasonal_marker

my %COUNTRY_FLAGS;
my $UNKNOWN_COUNTRY_FLAG = "\x{1F3F4}\x{200D}\x{2620}\x{FE0F}"; # 🏴‍☠️

# Returns the Unicode flag for a known country. Denmark is deliberately blank.
# Unknown countries get a pirate flag.
sub country_flag {
  my $country = shift // "";
  $country =~ s/^\s+|\s+$//g;
  return "" unless $country;
  unless (%COUNTRY_FLAGS) {
    foreach my $name ( keys %util::COUNTRY_CODES ) {
      my @codes = split /,\s*/, $util::COUNTRY_CODES{$name};
      next unless @codes;
      my $code = uc($codes[0]);
      $COUNTRY_FLAGS{uc($name)} = $code;
      foreach my $alias (@codes) {
        $COUNTRY_FLAGS{uc($alias)} = $code;
      }
    }
  }
  my $code = $COUNTRY_FLAGS{uc($country)} // "";
  return "" if $code eq "DK";
  return $UNKNOWN_COUNTRY_FLAG unless $code =~ /^[A-Z]{2}$/;
  return join("", map { chr(0x1F1E6 + ord($_) - ord("A")) } split //, $code);
} # country_flag

# Returns HTML for a styled display of the brew type and subtype
sub brewstyledisplay {
  my $c = shift;
  my $brewtype = shift;
  my $subtype = shift;
  my $line = shift || "";  # Optional caller context for log messages
  my $tags = shift || "";  # Optional space-separated brew tags
  my $style_str;
  if ($brewtype eq 'Beer') {
    $style_str = $subtype || 'Beer';
  } else {
    $style_str = $brewtype;
    $style_str .= ",$subtype" if $subtype;
  }
  my $dispstyle = brewtextstyle($c, $style_str, $line);
  my $emoji = tag_emojis($tags);
  return "<span $dispstyle>[$style_str$emoji]</span>";
}

# Helper to shorten a beer style
sub shortbeerstyle {
  my $sty = shift || "";
  return "" unless $sty;
  $sty =~ s/\b(Beer|Style)\b//i; # Stop words
  $sty =~ s/\W+/ /g;  # non-word chars, typically dashes
  $sty =~ s/\s+/ /g;  # multiple spaces etc
  if ( $sty =~ /(\bPA\b|Pale Ale)/i ) {
    return "APA"   if ( $sty =~ /America|US/i );
    return "Belgian" if ( $sty =~ /Belg/i );
    return "NEPA"  if ( $sty =~ /Hazy|Haze|New England|NE/i);
    return "PA";
  }
  if ( $sty =~ /(IPA|India)/i ) {
    return "SIPA"  if ( $sty =~ /Session/i);
    return "BIPA"  if ( $sty =~ /Black/i);
    return "DIPA"  if ( $sty =~ /(Double|Triple).*(New England|NE|Hazy)/i);
    return "DIPA"  if ( $sty =~ /Double|Dipa|Triple/i);
    return "WIPA"  if ( $sty =~ /Wheat/i);
    return "NEIPA" if ( $sty =~ /New England|NE|Hazy/i);
    return "NZIPA" if ( $sty =~ /New Zealand|NZ/i);
    return "WC"    if ( $sty =~ /West Coast|WC/i);
    return "AIPA"  if ( $sty =~ /America|US/i);
    return "IPA";
  }
  return "Dunkel" if ( $sty =~ /Dark|Dunkel|Schwarz/i);
  return "Bock"   if ( $sty =~ /Bock/i);
  return "Smoke"  if ( $sty =~ /(Smoke|Rauch)/i);
  return "Lager"  if ( $sty =~ /Lager|Keller|Pils|Zwickl/i);
  return "Berl"     if ( $sty =~ /Berliner/i);
  return "Wheat"    if ( $sty =~ /Hefe|Weizen|Hvede|Wit/i);
  return "Stout"    if ( $sty =~ /Stout|Porter|Imperial/i);
  return "Farm"     if ( $sty =~ /Farm/i);
  return "Saison"   if ( $sty =~ /Saison/i);
  return "Brown"   if ( $sty =~ /Brown/i);
  return "Strong"  if ( $sty =~ /Strong/i);
  return "Belgian" if ( $sty =~ /Bruin|Dubbel|Dubl|Tripel|Triple|Tripple|Quadrupel|Trappist|Blond|Double|Belg/i);
  return "BW"    if ( $sty =~ /Barley.*Wine/i);
  return "Sour"  if ( $sty =~ /Lambic|Gueuze|Sour|Kriek|Framboise/i);
  return "Misc";
} # shortbeerstyle

# Returns a hash of display values for a brew or location record (hashref).
# Accepts a brew/GLASSES row (BrewType + SubType) or a location row (LocType + LocSubType).
# Keys: color, textstyle, shortname, display
sub brewinfo {
  my $c   = shift;
  my $rec = shift;   # hashref
  my $line = shift || "";  # Optional caller context for log messages

  my ($type, $subtype);
  if ( defined $rec->{BrewType} ) {
    $type    = $rec->{BrewType} || "";
    $subtype = $rec->{SubType}  || "";
  } elsif ( defined $rec->{LocType} ) {
    $type    = $rec->{LocType}    || "";
    $subtype = $rec->{LocSubType} || "";
  } else {
    $type    = "";
    $subtype = "";
  }

  my $type_str = $type;
  $type_str .= ",$subtype" if $subtype;

  my $color     = brewcolor($c, $type_str, $line);
  my $textstyle = brewtextstyle($c, $type_str, $line);
  my $shortname = shortbeerstyle($subtype || $type);
  my $display   = brewstyledisplay($c, $type, $subtype, $line);

  return {
    color     => $color,
    textstyle => $textstyle,
    shortname => $shortname,
    display   => $display,
  };
} # brewinfo

1; # Return true for require
