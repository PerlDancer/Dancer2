use strict;
use warnings;

use Test::More;
use Plack::Test;
use HTTP::Request::Common;
use JSON::MaybeXS;

# GH #1814: params('body') in list context dereferenced the deserialized body
# as a hash, so a client could make a route die just by sending a JSON array.

{
    package App::JSON;
    use Dancer2;
    set serializer => 'JSON';

    post '/list' => sub {
        my @list = params('body');
        return { count => scalar @list, params => {@list} };
    };
    post '/scalar'  => sub { return { body => scalar params('body') } };
    post '/all'     => sub { my %all = params; return \%all };
    post '/forward' => sub { forward '/list' };
}

{
    package App::YAML;
    use Dancer2;
    set serializer => 'YAML';

    post '/list' => sub {
        my @list = params('body');
        return { count => scalar @list };
    };
}

my $json = Plack::Test->create( App::JSON->to_app );
my $yaml = Plack::Test->create( App::YAML->to_app );

sub post_json {
    my ( $path, $content ) = @_;
    my $res = $json->request(
        POST $path,
        'Content-Type' => 'application/json',
        Content        => $content,
    );
    is( $res->code, 200, "POST $path with $content" )
        or diag $res->content;
    return $res->code == 200 ? decode_json( $res->content ) : undef;
}

subtest 'list context' => sub {
    for my $body ( '[1,2,3]', '[1,2]', '[]', '[{"foo":"bar"}]' ) {
        is_deeply( post_json( '/list', $body ), { count => 0, params => {} },
            '... an array has no key/value pairs' );
    }

    is_deeply(
        post_json( '/list', '{"foo":"bar","list":[1,2]}' ),
        { count => 4, params => { foo => 'bar', list => [ 1, 2 ] } },
        '... an object still gives its pairs',
    );
    is_deeply( post_json( '/list', '{}' ), { count => 0, params => {} },
        '... and an empty object gives none' );
};

subtest 'list context after a forward' => sub {
    is_deeply( post_json( '/forward', '[1,2,3]' ), { count => 0, params => {} },
        '... an array has no key/value pairs' );
    is_deeply( post_json( '/forward', '{"foo":"bar"}' ),
        { count => 2, params => { foo => 'bar' } },
        '... an object still gives its pairs' );
};

subtest 'scalar context' => sub {
    is_deeply( post_json( '/scalar', '[1,2,3]' ), { body => [ 1, 2, 3 ] },
        '... returns the deserialized array' );
    is_deeply( post_json( '/scalar', '{"foo":"bar"}' ),
        { body => { foo => 'bar' } },
        '... returns the deserialized object' );
};

subtest 'merged params' => sub {
    is_deeply( post_json( '/all?foo=query', '[1,2,3]' ), { foo => 'query' },
        '... still have the query params' );
};

subtest 'a body that is a plain string' => sub {
    my $res = $yaml->request(
        POST '/list',
        'Content-Type' => 'text/x-yaml',
        Content        => "--- foo\n",
    );
    is( $res->code, 200, 'POST /list with a YAML string' );
    like( $res->content, qr/^count: 0$/m, '... it has no key/value pairs' );
};

done_testing();
