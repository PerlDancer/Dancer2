=pod

Same as t/serializer_mutable.t, but exercise the configurable
mappings

=cut

use strict;
use warnings;

use Test::More tests => 13;
use Dancer2::Serializer::Mutable;
use Plack::Test;
use HTTP::Request::Common;
use Encode;
use JSON::MaybeXS;
use YAML;
use Ref::Util qw<is_coderef>;
use Test::Fatal;

{
    package Dancer2::Serializer::Other;

    use Moo;
    with 'Dancer2::Core::Role::Serializer';

    has '+content_type' => ( default => 'text/other' );

    sub serialize   { '{thing}' }
    sub deserialize { '{thing}' }

}

{
    package My::Not::A::Serializer;

    use Moo;
}

{
    package My::Awesome::Serializer;

    use Moo;
    with 'Dancer2::Core::Role::Serializer';

    has '+content_type' => ( default => 'text/x-awesome' );

    # bar=baz <-> { bar => 'baz' }
    sub serialize {
        my ( $self, $entity ) = @_;
        return join ',', map "$_=$entity->{$_}", sort keys %$entity;
    }

    sub deserialize {
        my ( $self, $content ) = @_;
        return +{ map { split /=/, $_, 2 } split /,/, $content };
    }
}

{
    package MyApp;
    use Dancer2;

    BEGIN {
        setting engines => { serializer => { Mutable => { mapping => {
            'text/x-yaml'        => 'YAML',
            'text/x-json'        => 'JSON',
            'application/json'   => 'JSON',
            'text/other'         => 'Other',
            'text/x-awesome'     => '+My::Awesome::Serializer',
        } } } };
    }

    use Ref::Util qw<is_hashref>;

    set serializer => 'Mutable';

    get '/serialize'     => sub { +{ bar => 'baz' } };
    post '/deserialize'  => sub {
        return request->data &&
               is_hashref( request->data ) &&
               request->data->{bar} ? { bar => request->data->{bar} } : { ret => '?' };
    };
}

my $app = MyApp->to_app;
ok is_coderef($app), 'Got app';

test_psgi $app, sub {
    my $cb = shift;

    # Configure all test cases
    my $d = {
        yaml    => {
                types       => [ qw(text/x-yaml) ],
                value       => encode('UTF-8', YAML::Dump({ bar => 'baz' })),
                last_val    => "---bar:baz",
            },
        other    => {
                types       => [ qw(text/other) ],
                value       => '{thing}',
                last_val    => "{thing}",
            },
        awesome => {
                types       => [ qw(text/x-awesome) ],
                value       => 'bar=baz',
                last_val    => 'bar=baz',
            },
        json    => {
                types       => [ qw(text/x-json application/json) ],
                value       => JSON::MaybeXS::encode_json({ bar => 'baz' }),
                last_val    => '{"bar":"baz"}',
            },
    };

    for my $format (keys %$d) {
        subtest "Format: $format" => sub {

            my $s = $d->{$format};

            # Response with implicit call to the serializer
            for my $content_type ( @{ $s->{types} } ) {
                subtest $content_type => sub {
                    for my $ct (qw/Content-Type Accept/) {

                        # Test getting the value serialized in the correct format
                        my $res = $cb->( GET '/serialize', $ct => $content_type );

                        is( $res->code, 200, "status" );
                        is( $res->content, $s->{value}, "content" );
                        is(
                            $res->headers->content_type,
                            $content_type,
                            "content-type headers",
                        );
                    }

                    # Test sending the value serialized in the correct format
                    # needs to be de-serialized and returned
                    my $req = $cb->( POST '/deserialize',
                                        'Content-Type' => $content_type,
                                        content        => $s->{value} );

                    my $content = $req->content;
                    $content =~ s/\s//g;
                    is( $req->code, 200, "status" );
                    is( $content, $s->{last_val}, "content" );
                }
            }
        }
    }

};

{
    my $mutable = Dancer2::Serializer::Mutable->new(
        config => { mapping => { 'text/x-data-dumper' => 'Dumper' } },
    );

    like(
        exception { $mutable->mapping },
        qr/enable_dumper/,
        'Mapping Dumper without enable_dumper croaks',
    );
}

# Must run before the SKIP blocks below load Dancer2::Serializer::Dumper;
# after that, the !$INC{...} check fails even when Mutable refuses the mapping.
{
    my $mutable = Dancer2::Serializer::Mutable->new(
        config => {
            mapping => {
                'text/x-data-dumper' => '+Dancer2::Serializer::Dumper',
            },
        },
    );

    like(
        exception { $mutable->mapping },
        qr/enable_dumper/,
        'Mapping +Dancer2::Serializer::Dumper without enable_dumper croaks',
    );
    ok(
        !$INC{'Dancer2/Serializer/Dumper.pm'},
        '... before the Dumper serializer is loaded',
    );
}

{
    my $mutable = Dancer2::Serializer::Mutable->new(
        config => {
            mapping => { 'text/x-missing' => '+My::Missing::Serializer' },
        },
    );

    like(
        exception { $mutable->mapping },
        qr{My/Missing/Serializer\.pm},
        'Mapping a missing + class croaks',
    );
}

{
    my $mutable = Dancer2::Serializer::Mutable->new(
        config => {
            mapping => { 'text/x-not' => '+My::Not::A::Serializer' },
        },
    );

    like(
        exception { $mutable->mapping },
        qr/My::Not::A::Serializer does not consume Dancer2::Core::Role::Serializer/,
        'Mapping a + class that is not a serializer croaks',
    );
}

SKIP: {
    eval { require Dancer2::Serializer::Dumper; 1 }
        or skip 'Dancer2::Serializer::Dumper is not installed', 1;

    my $mutable = Dancer2::Serializer::Mutable->new( enable_dumper => 1 );
    my $mapping = $mutable->mapping;

    is(
        $mapping->{'text/x-data-dumper'},
        'Dumper',
        'enable_dumper adds text/x-data-dumper to the default mapping',
    );
}

SKIP: {
    eval { require Dancer2::Serializer::Dumper; 1 }
        or skip 'Dancer2::Serializer::Dumper is not installed', 2;

    my $mutable = Dancer2::Serializer::Mutable->new(
        enable_dumper => 1,
        config        => {
            mapping => {
                'text/x-data-dumper' => '+Dancer2::Serializer::Dumper',
            },
        },
    );

    is(
        exception { $mutable->mapping },
        undef,
        'Mapping +Dancer2::Serializer::Dumper with enable_dumper is allowed',
    );
    isa_ok(
        $mutable->_engines->{'+Dancer2::Serializer::Dumper'},
        'Dancer2::Serializer::Dumper',
        'The + mapping value',
    );
}
