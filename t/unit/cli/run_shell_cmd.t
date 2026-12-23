use strict;
use warnings;

use Test::More;
use Dancer2::CLI::Gen;

# _run_shell_cmd runs git for `dancer2 gen -g` and throws its output away.
# It used to connect the output to pipes it never read, so a command that
# wrote more than a pipe holds blocked forever. Windows pipes are small and
# git's line-ending warnings filled them; here a command writes more than
# even a Linux pipe holds.
my $big = 256 * 1024;

# The alarm's die is caught inside _run_shell_cmd and becomes exit status
# 1, so the handler also sets a flag that the test checks.
for my $stream (qw(STDOUT STDERR)) {
    my $timed_out = 0;
    local $SIG{ALRM} = sub { $timed_out = 1; die "timed out\n" };
    alarm 30;
    my $status = Dancer2::CLI::Gen::_run_shell_cmd( $^X, '-e',
        "print $stream 'x' x $big" );
    alarm 0;
    ok( !$timed_out, "a command writing $big bytes to $stream finishes" );
    is( $status, 0, 'and its exit status is returned' );
}

is( Dancer2::CLI::Gen::_run_shell_cmd( $^X, '-e', 'exit 3' ),
    3, 'a failing exit status is returned too' );

done_testing;
