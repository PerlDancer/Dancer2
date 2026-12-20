use strict;
use warnings;

use Test::More;
use Plack::Test;
use HTTP::Request::Common;
use JSON::MaybeXS ();

# A request body the Mutable serializer cannot parse must fail the request
# with a 400 before any route runs, as it does under the JSON or YAML
# serializer used directly. Mutable hands the body to another serializer, and
# that serializer's failure has to reach the code building the request.

{
    package Dancer2::Serializer::Broken;
    use Moo;
    with 'Dancer2::Core::Role::Serializer';

    has '+content_type' => ( default => 'text/x-broken' );

    sub serialize   { die "cannot write this\n" }
    sub deserialize { die "cannot read this\n" }
}

{
    package DefaultMapping;
    use Dancer2;
    set logger     => 'null';
    set serializer => 'Mutable';

    post '/' => sub { { route_ran => 1 } };
}

{
    package CustomMapping;
    use Dancer2;

    BEGIN {
        set engines => {
            serializer => {
                Mutable => {
                    mapping => {
                        'application/json' => 'JSON',
                        'text/x-broken'    => 'Broken',
                    },
                },
            },
        };
    }

    set logger     => 'null';
    set serializer => 'Mutable';

    post '/' => sub { { route_ran => 1 } };
}

sub refused_ok {
    my ( $app, $content_type, $body, $parser_error, $name ) = @_;

    subtest $name => sub {
        my $test = Plack::Test->create( $app->to_app );
        my $res  = $test->request(
            POST '/',
            Accept       => q{application/json},
            Content_Type => $content_type,
            Content      => $body,
        );

        is $res->code, 400, 'refused with a 400';
        my $error = JSON::MaybeXS::decode_json( $res->content );
        ok !$error->{route_ran}, 'the route did not run';
        like $error->{message},
          qr/\AFailed to deserialize content: $parser_error/,
          'the message is the parser error';
        unlike $error->{message},
          qr/Failed to deserialize content:.*Failed to deserialize content:/s,
          '... prefixed once';
    };
}

refused_ok(
    'DefaultMapping', 'application/json', '{"a": 1,',
    qr/\S/, 'malformed JSON',
);

refused_ok(
    'DefaultMapping', 'application/json; charset=utf-8', '{"a": 1,',
    qr/\S/, 'malformed JSON with a charset parameter',
);

refused_ok(
    'DefaultMapping', 'text/x-yaml', "---\na: [1,\n",
    qr/\S/, 'malformed YAML',
);

refused_ok(
    'CustomMapping', 'text/x-broken', 'anything',
    qr/cannot read this/, 'a configured serializer that fails',
);

subtest 'a body that parses still reaches the route' => sub {
    my $test = Plack::Test->create( DefaultMapping->to_app );
    my $res  = $test->request(
        POST '/',
        Content_Type => 'application/json',
        Content      => '{"a": 1}',
    );

    is $res->code, 200, 'answered 200';
    is_deeply JSON::MaybeXS::decode_json( $res->content ),
      { route_ran => 1 }, 'by the route';
};

done_testing;
