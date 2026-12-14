# DB migration system for beertracker
# Detects when the DB is older than the running code, shows a confirmation form
# (GET, o=migrate), and applies forward-only migrations (POST, o=migrate).

package migrate;
use strict;
use warnings;
use feature 'unicode_strings';
use utf8;
use File::Copy;

#
# Adding a migration:
#   1. Write a sub mig_NNN_description below.
#   2. Register it in @MIGRATIONS (keep numeric order).
#   3. Bump $CODE_DB_VERSION to the highest migration id.
#
# Remember to add comments in create table/view statements about what is the
# purpose of the table/view, and to each column that is not immediately obvious.


################################################################################
# Migration registry
# Each entry: [ id (integer), description (string), \&sub ]
# The runner executes entries with id > globals.db_version, in list order.
################################################################################

our $CODE_DB_VERSION = 57;  # Bump this when you add migrations

# Note - the description should always start with the issue number, if known.
# Note - the function names must reflect the DB version number!

our @MIGRATIONS = (
  # Keep this here, it is needed when starting from an empty database
  [1, 'create globals table', \&mig_001_create_globals_table],
  # Issue 784 - free-form tags on brews, like persons and locations already have
  [55, 'Add Tags column to brews and seed xmas tags', \&mig_055_add_brews_tags],
  # Add a rating_list column so displays can show individual or min/avg/max
  [56, 'Add rating_list to brew_ratings view', \&mig_056_brew_ratings_list],
  # Brew-level comments created without a glass were missing from the ratings
  [57, 'Include glass-less brew comments in brew_ratings view', \&mig_057_brew_ratings_glassless],
);

################################################################################
# startup_check($c)
# Called from index.fcgi after db::open_db($c,'ro') and before htmlhead().
# - Missing globals table  → treat db_version as 0.
# - db_version > code      → fatal error.
# - db_version < code      → take backup, set $c->{op}='migrate', return.
# - db_version == code     → no-op.
################################################################################
sub startup_check {
  my $c = shift;

  my $db_version = _read_db_version($c);

  if ( $db_version > $CODE_DB_VERSION ) {
    util::error("DB version ($db_version) is newer than code version ($CODE_DB_VERSION). " .
                "Please update the code.");
  }

  if ( $db_version < $CODE_DB_VERSION ) {
    print { $c->{log} } "migrate: DB version $db_version < code version $CODE_DB_VERSION — migration needed\n";
    _backup_db($c);
    $c->{op} = 'migrate';
  }
  # If equal: no-op.
} # startup_check

################################################################################
# migrate_form($c)
# GET handler: show pending migrations and a POST button.
################################################################################
sub migrate_form {
  my $c = shift;

  my $db_version = _read_db_version($c);
  my @pending = grep { $_->[0] > $db_version } @MIGRATIONS;

  print qq{<div class='content'>
<h2>Database Migration Required</h2>
<p>DB version: <b>$db_version</b> &nbsp; Code version: <b>$CODE_DB_VERSION</b></p>
<p>The following migrations will be applied:</p>
<ul>
};
  foreach my $m (@pending) {
    print qq{<li><b>$m->[0]</b>: $m->[1]</li>\n};
  }
  print qq{</ul>
<form method="POST" action="$c->{url}?o=migrate" accept-charset="UTF-8">
  <input type='hidden' name='o' value='migrate'>
  <button type='submit'>Run migrations</button>
</form>
</div>
};
} # migrate_form

################################################################################
# run_migrations($c)
# POST handler (called inside the shared BEGIN TRANSACTION / COMMIT block).
# That also handles clearing the memory cache.
# Runs each pending migration in order; updates globals.db_version after each.
################################################################################
sub run_migrations {
  my $c = shift;

  $c->{migrating} = 1;

  my $db_version = _read_db_version($c);
  my @pending = grep { $_->[0] > $db_version } @MIGRATIONS;

  if ( !@pending ) {
    print { $c->{log} } "migrate: nothing to do (db_version=$db_version)\n";
  }

  foreach my $m (@pending) {
    my ($id, $desc, $sub) = @$m;
    print { $c->{log} } "migrate: running migration $id: $desc\n";
    $sub->($c);
    # Update db_version immediately after each migration so a partial run
    # can be resumed and we don't re-apply earlier migrations.
    db::execute($c,
      "INSERT OR REPLACE INTO globals(k,v) VALUES('db_version',?)", $id);
    print { $c->{log} } "migrate: migration $id done, db_version=$id\n";
  }
  # Make sure we have the current db_version
  # Needed when starting with an empty database, and no real migrations done.
  db::execute($c, "INSERT OR REPLACE INTO globals(k,v) VALUES('db_version', '$CODE_DB_VERSION')");

  $c->{migrating} = 0;
  # Success — the caller (index.fcgi) will COMMIT.
  # On any error DBI throws, the caller rolls back and db_version stays unchanged.
  $c->{redirect_url} = $c->{url};  # After migration, go to the default page.
} # run_migrations

################################################################################
# Private helpers
################################################################################

# Read globals.db_version; return 0 if the table does not exist yet.
sub _read_db_version {
  my $c = shift;
  # Check whether the globals table exists at all
  my ($exists) = $c->{dbh}->selectrow_array(
    "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='globals'");
  return 0 unless $exists;
  my ($v) = $c->{dbh}->selectrow_array(
    "SELECT v FROM globals WHERE k='db_version'");
  if (defined($v)) { return int($v); }
  return 0;
} # _read_db_version

# Back up the database
sub _backup_db {
  my $c = shift;
  my $dbfile = db::dbfile();
  my $backup = "$dbfile.bak";
  File::Copy::copy($dbfile, $backup)
    or print { $c->{log} } "migrate: WARNING: could not back up $dbfile to $backup: $!\n";
  print { $c->{log} } "migrate: backup created: $backup\n";
} # _backup_db

################################################################################
# Migration subs
################################################################################

# Do not delete, this is needed to bootstrap an empty database
sub mig_001_create_globals_table {
  my $c = shift;
  db::execute($c, "CREATE TABLE IF NOT EXISTS globals (k TEXT PRIMARY KEY, v TEXT)");
  db::execute($c, "INSERT OR REPLACE INTO globals(k,v) VALUES('db_version','0')");
} # mig_001_create_globals_table

# Issue 784 - free-form tags on brews, space separated words.
# Also seed the obvious ones: a name containing a word that starts with a
# holiday keyword gets 'xmas'. A word starts at the beginning of the name or
# after anything that is not a letter, so digits and punctuation delimit too
# ("3XMAS" matches). Deliberately crude - false positives and negatives are
# expected, and get fixed by hand afterwards.
sub mig_055_add_brews_tags {
  my $c = shift;
  db::execute($c, "ALTER TABLE brews ADD COLUMN Tags TEXT DEFAULT ''");

  my $holiday = qr/(?:^|[^A-Za-z])(?:Jule|Yule|Xmas|Christmas|Noel|Santa|Nisse)/i;
  my $sth = db::query($c, "SELECT Id, Name FROM brews");
  my @ids;
  while ( my ($id, $name) = $sth->fetchrow_array ) {
    push @ids, $id if ( defined $name && $name =~ $holiday );
  }
  $sth->finish;
  foreach my $id (@ids) {
    db::execute($c, "UPDATE brews SET Tags = 'xmas' WHERE Id = ?", $id);
  }
  print { $c->{log} } "migrate: tagged " . scalar(@ids) . " brews as xmas\n";
} # mig_055_add_brews_tags

# Recreate brew_ratings with a comma-separated list of the individual ratings,
# so the display can show all values for 1-3 ratings and min/avg/max beyond.
sub mig_056_brew_ratings_list {
  my $c = shift;
  db::execute($c, "DROP VIEW IF EXISTS brew_ratings");
  db::execute($c, q{
    create view brew_ratings as
        select
            g.Username,
            g.brew,
            count(g.brew) as glass_count,
            count(case when c.rating is not null and c.rating != '' then 1 end) as rating_count,
            avg(case when c.rating is not null and c.rating != '' then c.rating end) as average_rating,
            count(case when c.comment is not null and c.comment != '' then 1 end) as comment_count,
            group_concat(case when c.rating is not null and c.rating != '' then c.rating end) as rating_list
        from glasses g
        left join comments c on c.glass = g.id and c.CommentType = 'brew'
        where g.brew is not null
        group by g.Username, g.brew
  });
} # mig_056_brew_ratings_list

# Brew comments can be created without a glass (from the brew page). They were
# never joined by the old view, so their ratings were missing from the summary.
# Rebuild the view on a per-user/brew base that also includes such comments, and
# aggregate both glass-attached and glass-less 'brew' comments.
sub mig_057_brew_ratings_glassless {
  my $c = shift;
  db::execute($c, "DROP VIEW IF EXISTS brew_ratings");
  db::execute($c, q{
    create view brew_ratings as
        select
            b.Username,
            b.brew,
            b.glass_count,
            count(case when m.Rating is not null and m.Rating != '' then 1 end) as rating_count,
            avg(case when m.Rating is not null and m.Rating != '' then m.Rating end) as average_rating,
            count(case when m.Comment is not null and m.Comment != '' then 1 end) as comment_count,
            group_concat(case when m.Rating is not null and m.Rating != '' then m.Rating end) as rating_list
        from (
            select Username, brew, sum(glass_count) as glass_count
            from (
                select Username, brew, count(*) as glass_count
                from glasses
                where brew is not null
                group by Username, brew
                union all
                select Username, Brew as brew, 0 as glass_count
                from comments
                where Glass is null and Brew is not null
                  and CommentType = 'brew' and Username is not null
            )
            group by Username, brew
        ) b
        left join (
            select g.Username as Username, g.brew as brew,
                   c.Rating as Rating, c.Comment as Comment
            from glasses g
            join comments c on c.Glass = g.Id and c.CommentType = 'brew'
            union all
            select c.Username as Username, c.Brew as brew,
                   c.Rating as Rating, c.Comment as Comment
            from comments c
            where c.Glass is null and c.Brew is not null
              and c.CommentType = 'brew'
        ) m on m.Username = b.Username and m.brew = b.brew
        group by b.Username, b.brew
  });
} # mig_057_brew_ratings_glassless




################################################################################

# Tell the module loaded succesfully
1;
