use strict;
use warnings;

use Test::More;
use Plack::Test;
use HTTP::Request::Common;
use Path::Tiny ();
use URI;

# The stacktrace page shows the source around the "at FILE line N" it finds in
# the error message. That text can come from the client, so only the source of
# files perl has loaded may be shown.

my $dir = Path::Tiny->tempdir;
plan skip_all => 'needs a path without whitespace' if $dir =~ /\s/;

my $private = $dir->child('private.conf');
$private->spew_utf8("one\nPRIVATE-CONTENT\nthree\n");

my $loaded = $dir->child('loaded.pl');
$loaded->spew_utf8("sub loaded_dies {\n    die 'LOADED-SOURCE';\n}\n1;\n");
do "$loaded" or die $@ || $!;

{
    package ContextApp;
    use Dancer2;
    set logger          => 'null';
    set show_stacktrace => 1;

    get '/die'    => sub { die 'DIES-HERE' };
    get '/loaded' => sub { main::loaded_dies() };
    get '/echo'   => sub { die 'Bad name: ' . query_parameters->get('n') . "\n" };
    get '/send'   => sub { send_error( query_parameters->get('n'), 500 ) };
}

my $test = Plack::Test->create( ContextApp->to_app );

sub page {
    my ( $path, @query ) = @_;
    my $uri = URI->new($path);
    $uri->query_form(@query);
    my $response = $test->request( GET $uri );
    is $response->code, 500, "$path is a 500";
    return $response->content;
}

subtest 'source of loaded files is shown' => sub {
    like page('/die'), qr{<tr class="errline"><th>\d+</th><td>.*DIES-HERE},
      'the script itself';
    like page('/loaded'), qr{<tr class="errline"><th>2</th><td>.*LOADED-SOURCE},
      'a file loaded from elsewhere';
};

subtest 'other files are not' => sub {
    for my $path (qw( /echo /send )) {
        for my $where ( "at $private line 2", "at ($private:2)" ) {
            my $page = page( $path, n => $where );
            like $page, qr/\Q$private\E/, "$path: '$where' is in the message";
            unlike $page, qr/PRIVATE-CONTENT/, '... but the file is not shown';
            unlike $page, qr/class="context"/, '... nor any other source';
        }
    }
};

done_testing;
