use strict;
use warnings;

use Test::More;
use Plack::Test;
use HTTP::Request::Common;
use JSON::MaybeXS ();
use YAML ();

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

    post '/'     => sub { { route_ran => 1 } };
    post '/data' => sub { { data => request->data } };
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
        unlike $error->{message}, qr/ at \S+ line \d+/,
          '... without the file and line it was raised at';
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

subtest 'the YAML serializer used directly' => sub {
    {
        package YamlOnly;
        use Dancer2;
        set logger     => 'null';
        set serializer => 'YAML';

        post '/' => sub { { route_ran => 1 } };
    }

    my $res = Plack::Test->create( YamlOnly->to_app )->request(
        POST '/',
        Content_Type => 'text/x-yaml',
        Content      => "---\na: [1,\n",
    );

    is $res->code, 400, 'refuses a malformed body with a 400';
    my $error = YAML::Load( $res->content );
    like $error->{message}, qr/\AFailed to deserialize content: YAML Error/,
      '... with the parser error';
    unlike $error->{message}, qr/ at \S+ line \d+/,
      '... without the file and line it was raised at';
};

subtest 'a refused body is answered in the format it asked for' => sub {
    my ($app) = grep { $_->name eq 'DefaultMapping' } @{ Dancer2->runner->apps };
    my $res = Plack::Test->create( DefaultMapping->to_app )->request(
        POST '/data',
        Accept       => 'text/x-yaml',
        Content_Type => 'application/json',
        Content      => '{"a": 1,',
    );

    is $res->code, 400, 'refused with a 400';
    is $res->content_type, 'text/x-yaml', '... in the format it asked for';
    like YAML::Load( $res->content )->{message},
      qr/\AFailed to deserialize content: /, '... with the parser error';
    ok !$app->serializer_engine->has_request,
      '... and the serializer keeps no request';
};

# Mutable picks the format from the request attached to it. A request whose
# body is refused must not stay attached, or the next request's body is read
# by the refused one's Content-Type.
subtest 'a refused body does not decide how the next one is read' => sub {
    my ($app) = grep { $_->name eq 'DefaultMapping' } @{ Dancer2->runner->apps };
    my $test = Plack::Test->create( DefaultMapping->to_app );

    my @orders = (
        [ 'application/json', '{"a": 1,',    'text/x-yaml',      "---\na: 2\n" ],
        [ 'text/x-yaml',      "---\na: [1,\n", 'application/json', '{"a": 2}' ],
    );

    for my $order (@orders) {
        my ( $bad_type, $bad_body, $good_type, $good_body ) = @{$order};

        # Start from no attached request, so that what one order leaves
        # behind cannot decide the next.
        $app->serializer_engine->clear_request;

        my $refused = $test->request(
            POST '/data',
            Accept       => $bad_type,
            Content_Type => $bad_type,
            Content      => $bad_body,
        );
        is $refused->code, 400, "$bad_type: the malformed body is refused";
        ok !$app->serializer_engine->has_request,
          '... and the serializer keeps no request';

        my $res = $test->request(
            POST '/data',
            Accept       => 'application/json',
            Content_Type => $good_type,
            Content      => $good_body,
        );
        is $res->code, 200, "$good_type: the next body is read by its own type";
        is $res->content_type, 'application/json',
          '... and answered in the format it asked for';
        is_deeply JSON::MaybeXS::decode_json( $res->content ),
          { data => { a => 2 } }, '... with its data';
    }
};

done_testing;
