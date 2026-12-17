use strict;
use warnings;

use Test::More;
use Plack::Test;
use HTTP::Request;
use Path::Tiny ();

# The AutoPage handler turns the request path into a view name, so it must
# not let that name lead outside the views directory. It used to:
#
# - with the Tiny engine, view_pathname joined views with the page name
#   without collapsing '..', so /../private/secret rendered
#   views/../private/secret.tt;
# - with Template Toolkit, Dancer2 sets ABSOLUTE => 1 and view_pathname
#   returns the bare name, so //some/dir/secret - left as /some/dir/secret
#   once the single leading slash is stripped - was loaded by TT as an
#   absolute template path.
#
# Both engines are run against every request, since each was open to a
# different spelling and the fix should not depend on which engine is in use.

my $DIR   = Path::Tiny->tempdir;
my $VIEWS = $DIR->child('views');
$VIEWS->child('layouts')->mkpath;
$VIEWS->child('sub')->mkpath;
$DIR->child('private')->mkpath;

$VIEWS->child('page.tt')->spew_utf8('PUBLIC-PAGE');
$VIEWS->child( 'sub', 'deep.tt' )->spew_utf8('DEEP-PAGE');
$VIEWS->child( 'layouts', 'main.tt' )->spew_utf8('MAIN-LAYOUT');
$DIR->child( 'private', 'secret.tt' )->spew_utf8('PRIVATE-OUTSIDE-VIEWS');

# The same file, named absolutely - what a request beginning '//' reaches.
my $ABS_SECRET = $DIR->realpath->child( 'private', 'secret' )->stringify;

{
    package AutoPageTraversalApp;
    use Dancer2;

    set auto_page => 1;
    set views     => $VIEWS->stringify;
    set layout    => undef;
    set logger    => 'null';
}

my @refused = (
    '/../private/secret',
    '/%2e%2e/private/secret',
    '/sub/../../private/secret',
    '/sub/%2e%2e/%2e%2e/private/secret',
    '/..%2Fprivate%2Fsecret',
    '/..%5Cprivate%5Csecret',
    "/$ABS_SECRET",
    "/%2F$ABS_SECRET",
);

for my $engine (qw< Tiny template_toolkit >) {
    subtest "with the $engine engine" => sub {
        AutoPageTraversalApp::set( template => $engine );
        my $test = Plack::Test->create( AutoPageTraversalApp->to_app );

        # HTTP::Request leaves the path as given; nothing on the way to the
        # app normalises '..' or '//' away, as a front-end proxy might.
        my $get = sub {
            $test->request( HTTP::Request->new( GET => "http://localhost$_[0]" ) );
        };

        is( $get->('/page')->content, 'PUBLIC-PAGE',
            'a page inside views is still served' );
        is( $get->('/sub/deep')->content, 'DEEP-PAGE',
            'as is one in a subdirectory of views' );
        is( $get->('/layouts/main')->code, 404,
            'a layout is still refused' );

        for my $path (@refused) {
            my $response = $get->($path);
            is( $response->code, 404, "$path is refused" );
            unlike( $response->content, qr/PRIVATE-OUTSIDE-VIEWS/,
                '... and the template outside views is not rendered' );
        }
    };
}

done_testing();
