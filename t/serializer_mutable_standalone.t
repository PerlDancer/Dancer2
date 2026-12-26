use strict;
use warnings;

use Test::More;

# Serializer::Mutable used on its own, without Dancer2 or its DSL loaded.
# Every other Mutable test loads Dancer2, which loads the DSL, so only a test
# file of its own can show that Mutable does not depend on it (GH #1820).

use Dancer2::Serializer::Mutable;

ok !$INC{'Dancer2/Core/DSL.pm'}, 'loading Mutable does not load the DSL';

my @logged;
my $mutable = Dancer2::Serializer::Mutable->new(
    log_cb => sub { push @logged, $_[1] },
);

# With no request to pick a format from, Mutable uses JSON.
is_deeply $mutable->deserialize('{"a": 1}'), { a => 1 },
  'deserializes a JSON body';
is $mutable->serialize( { a => 1 } ), '{"a":1}', 'serializes to JSON';
is_deeply \@logged, [], '... reporting no failure';

is $mutable->deserialize('{"a": 1,'), undef,
  'a body that does not parse gives undef';
is scalar @logged, 1, '... reporting one failure';
like $logged[0], qr/\AFailed to deserialize content: \S/,
  '... with the parser error';

ok !$INC{'Dancer2/Core/DSL.pm'}, 'using Mutable does not load the DSL';

done_testing;
