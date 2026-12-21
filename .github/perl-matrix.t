use strict;
use warnings;

use File::Temp qw(tempdir);
use IO::Socket::INET;
use JSON::PP qw(decode_json);
use POSIX ();
use Test::More;

# Tests .github/perl-matrix by running it as a subprocess against a stub
# Docker Hub. Run from the repository root: prove .github/perl-matrix.t

my $script = '.github/perl-matrix';
my $tmp    = tempdir( CLEANUP => 1 );
my $seq    = 0;

sub slurp {
    my ($file) = @_;
    open my $fh, '<', $file or return '';
    local $/;
    return scalar <$fh>;
}

sub spew {
    my ( $file, $content ) = @_;
    open my $fh, '>', $file or die "$file: $!";
    print {$fh} $content;
    close $fh or die "$file: $!";
}

# Starts a stub Hub in a child process. $table maps a tag to a list of
# [ status, retry_after ] responses; the last one repeats. A tag that is
# not in the table gets 404. Returns the port, the pid and a file that
# gets one line per request.
sub start_stub {
    my ($table) = @_;
    my $log = "$tmp/stub-log-" . ++$seq;
    spew( $log, '' );
    my $listen = IO::Socket::INET->new(
        Listen    => 5,
        LocalAddr => '127.0.0.1',
        LocalPort => 0,
        Proto     => 'tcp',
        ReuseAddr => 1,
    ) or die "listen: $!";
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        my %served;
        while ( my $c = $listen->accept ) {
            my $line = <$c> // '';
            while ( defined( my $h = <$c> ) ) { last if $h =~ /^\r?\n$/ }
            # Only perl-tester tags exist here: a request for any other
            # repository gets a 404.
            my ($tag) =
              $line =~ m{ /v2/repositories/perldocker/perl-tester/tags/(\S+)}x;
            $tag //= '';
            open my $lfh, '>>', $log or die $!;
            print {$lfh} "$tag\n";
            close $lfh;
            my $list = $table->{$tag} || [ [ 404 ] ];
            my $n    = $served{$tag}++;
            my ( $status, $retry ) = @{ $list->[ $n < @$list ? $n : $#$list ] };
            my $extra = defined $retry ? "Retry-After: $retry\r\n" : '';
            print {$c} "HTTP/1.1 $status X\r\n${extra}Content-Length: 2\r\n"
              . "Connection: close\r\n\r\n{}";
            close $c;
        }
        POSIX::_exit(0);
    }
    return { port => $listen->sockport, pid => $pid, log => $log,
             sock => $listen };
}

sub stop_stub {
    my ($stub) = @_;
    kill 'TERM', $stub->{pid};
    waitpid $stub->{pid}, 0;
}

sub requests_for {
    my ( $stub, $tag ) = @_;
    return scalar grep { $_ eq $tag } split /\n/, slurp( $stub->{log} );
}

# Runs the script with GITHUB_OUTPUT pointing at a fresh file.
# Returns ( exit status, stdout, GITHUB_OUTPUT contents, stderr ).
sub run_script {
    my @args = @_;
    my $out  = "$tmp/gh-output-" . ++$seq;
    my $so   = "$tmp/stdout-$seq";
    spew( $out, '' );
    local $ENV{GITHUB_OUTPUT} = $out;
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        open STDOUT, '>', $so or die $!;
        open STDERR, '>', "$so.err" or die $!;
        exec $^X, $script, @args or die "exec: $!";
    }
    waitpid $pid, 0;
    return ( $? >> 8, slurp($so), slurp($out), slurp("$so.err") );
}

sub with_stub {
    my ( $table, $code ) = @_;
    my $stub = start_stub($table);
    my $ok = eval { $code->($stub); 1 };
    my $err = $@;
    stop_stub($stub);
    die $err unless $ok;
}

my %all_ok = map { ( "5.$_" => [ [200] ] ) } 24, 26, 28, 30;

my %cases = (
    minimum => sub {
        my ( $st, undef, $out ) = run_script( 'minimum', 'cpanfile' );
        is $st, 0, 'repo cpanfile ok';
        like $out, qr/^minimum=5\.\d+$/m, 'repo cpanfile minimum';
        like $out, qr/^date=\d{4}-\d\d-\d\d$/m, 'date is UTC YYYY-MM-DD';
        unlike $out, qr/::warning::/, 'no warning in output file';

        spew( "$tmp/cf26", "requires 'perl', 5.026000;\nrequires 'X';\n" );
        ( $st, undef, $out ) = run_script( 'minimum', "$tmp/cf26" );
        is $st, 0, 'temp cpanfile ok';
        like $out, qr/^minimum=5\.26$/m, 'temp cpanfile minimum';

        spew( "$tmp/cffat", "requires 'perl' => '5.028000';\n" );
        ( $st, undef, $out ) = run_script( 'minimum', "$tmp/cffat" );
        is $st, 0, 'fat comma cpanfile ok';
        like $out, qr/^minimum=5\.28$/m, 'fat comma cpanfile minimum';

        spew( "$tmp/cfnone", "requires 'X';\n" );
        ( $st, undef, $out ) = run_script( 'minimum', "$tmp/cfnone" );
        isnt $st, 0, 'no perl line fails';
        is $out, '', 'nothing written on failure';
    },

    versions_all_found => sub {
        with_stub( { %all_ok }, sub {
            my ($stub) = @_;
            my $f = "$tmp/v-all";
            my ( $st, undef, $out ) = run_script(
                'versions', '--minimum', '5.24', '--file', $f,
                '--hub', "http://127.0.0.1:$stub->{port}",
                '--max-wait', 0,
            );
            is $st, 0, 'exit 0';
            is slurp($f), "5.24\n5.26\n5.28\n5.30\n", 'file lists versions';
            is $out, "fresh=true\n", 'only fresh=true in output file';
        } );
    },

    versions_first_404 => sub {
        with_stub( {}, sub {
            my ($stub) = @_;
            my $f = "$tmp/v-404";
            spew( $f, "untouched\n" );
            my ( $st, undef, $out ) = run_script(
                'versions', '--minimum', '5.24', '--file', $f,
                '--hub', "http://127.0.0.1:$stub->{port}",
                '--max-wait', 0,
            );
            isnt $st, 0, 'exit non-zero';
            is slurp($f), "untouched\n", 'file untouched';
            is $out, '', 'output file empty';
        } );
    },

    versions_500 => sub {
        with_stub( { '5.24' => [ [200] ], '5.26' => [ [500] ] }, sub {
            my ($stub) = @_;
            my $f = "$tmp/v-500";
            spew( $f, "untouched\n" );
            my ( $st, undef, $out ) = run_script(
                'versions', '--minimum', '5.24', '--file', $f,
                '--hub', "http://127.0.0.1:$stub->{port}",
                '--max-wait', 0,
            );
            isnt $st, 0, 'exit non-zero';
            is slurp($f), "untouched\n", 'file untouched';
            is $out, '', 'output file empty';
        } );
    },

    versions_retry_then_ok => sub {
        with_stub(
            { '5.24' => [ [429], [429], [200] ], '5.26' => [ [404] ] },
            sub {
                my ($stub) = @_;
                my $f = "$tmp/v-retry";
                my ( $st, undef, $out ) = run_script(
                    'versions', '--minimum', '5.24', '--file', $f,
                    '--hub', "http://127.0.0.1:$stub->{port}",
                    '--max-wait', 0,
                );
                is $st, 0, 'exit 0';
                is slurp($f), "5.24\n", 'file lists 5.24';
                is requests_for( $stub, '5.24' ), 3, '3 requests for 5.24';
                is $out, "fresh=true\n", 'fresh=true';
            }
        );
    },

    versions_429_always => sub {
        with_stub( { '5.24' => [ [ 429, 0 ] ] }, sub {
            my ($stub) = @_;
            my $f = "$tmp/v-429";
            my ( $st, undef, $out ) = run_script(
                'versions', '--minimum', '5.24', '--file', $f,
                '--hub', "http://127.0.0.1:$stub->{port}",
                '--max-wait', 0,
            );
            isnt $st, 0, 'exit non-zero';
            is requests_for( $stub, '5.24' ), 4, '4 requests for 5.24';
            ok !-e $f, 'file not created';
            is $out, '', 'output file empty';
        } );
    },

    versions_fallback => sub {
        with_stub( { '5.24' => [ [429] ] }, sub {
            my ($stub) = @_;
            my $f   = "$tmp/v-fb";
            my $key = 'perl-versions-5.24-2026-12-20';
            spew( $f, "5.24\n5.26" );
            my ( $st, $stdout, $out ) = run_script(
                'versions', '--minimum', '5.24', '--file', $f,
                '--hub', "http://127.0.0.1:$stub->{port}",
                '--max-wait', 0, '--fallback-key', $key,
            );
            is $st, 0, 'exit 0';
            is slurp($f), "5.24\n5.26", 'file unchanged';
            like $stdout, qr/^::warning::.*from \Q$key\E$/m,
              'warning names the cache key';
            is $out, "fresh=false\n", 'fresh=false, no warning in file';
        } );
    },

    versions_fallback_empty => sub {
        with_stub( { '5.24' => [ [429] ] }, sub {
            my ($stub) = @_;
            my $f = "$tmp/v-fb-empty";
            spew( $f, '' );
            my ( $st, undef, $out ) = run_script(
                'versions', '--minimum', '5.24', '--file', $f,
                '--hub', "http://127.0.0.1:$stub->{port}",
                '--max-wait', 0,
                '--fallback-key', 'perl-versions-5.24-2026-12-20',
            );
            isnt $st, 0, 'exit non-zero';
            is $out, '', 'output file empty';
        } );
    },

    versions_closed_port => sub {
        my $l = IO::Socket::INET->new(
            Listen => 1, LocalAddr => '127.0.0.1', LocalPort => 0 )
          or die $!;
        my $port = $l->sockport;
        close $l;
        my $f = "$tmp/v-closed";
        my ( $st, undef, $out, $stderr ) = run_script(
            'versions', '--minimum', '5.24', '--file', $f,
            '--hub', "http://127.0.0.1:$port", '--max-wait', 0,
        );
        isnt $st, 0, 'exit non-zero';
        is $out, '', 'output file empty';
        like $stderr, qr/Could not connect|Connection refused/i,
          'failure says why the connection failed';
    },

    versions_https_without_ssl => sub {

        # A IO::Socket::SSL that dies on load makes HTTP::Tiny->can_ssl
        # report that https is unavailable.
        my $lib = "$tmp/nossl";
        mkdir $lib;
        mkdir "$lib/IO";
        mkdir "$lib/IO/Socket";
        spew( "$lib/IO/Socket/SSL.pm", "die 'stub: SSL not installed';\n1;\n" );
        local $ENV{PERL5LIB} = $lib;
        with_stub( { '5.24' => [ [200] ] }, sub {
            my ($stub) = @_;
            my $f = "$tmp/v-nossl";
            spew( $f, "untouched\n" );
            my ( $st, undef, $out, $stderr ) = run_script(
                'versions', '--minimum', '5.24', '--file', $f,
                '--hub', "https://127.0.0.1:$stub->{port}",
                '--max-wait', 0,
            );
            isnt $st, 0, 'exit non-zero';
            like $stderr, qr/IO::Socket::SSL/, 'reason names the module';
            is requests_for( $stub, '5.24' ), 0, 'no request was made';
            is slurp($f), "untouched\n", 'file untouched';
            is $out, '', 'output file empty';

            spew( $f, "5.24\n" );
            my $stdout;
            ( $st, $stdout, $out ) = run_script(
                'versions', '--minimum', '5.24', '--file', $f,
                '--hub', "https://127.0.0.1:$stub->{port}",
                '--max-wait', 0, '--fallback-key', 'k1',
            );
            is $st, 0, 'falls back with a cached list';
            like $stdout, qr/^::warning::.*IO::Socket::SSL.*from k1$/m,
              'warning gives the SSL reason';
            is $out, "fresh=false\n", 'fresh=false';
        } );
    },

    matrix_ok => sub {
        my $f = "$tmp/m-ok";
        spew( $f, "5.24\n5.26\n5.44\n" );
        my ( $st, undef, $out ) =
          run_script( 'matrix', '--minimum', '5.24', '--file', $f );
        is $st, 0, 'exit 0';
        my %got = $out =~ /^(\w+)=(.*)$/mg;
        is_deeply [ sort keys %got ], [qw(clean images newest tester)],
          'tester=, clean=, images= and newest= lines'
          or return;
        is_deeply decode_json( $got{tester} ), [qw(5.24 5.26 5.44)],
          'tester: every stable Perl';
        is_deeply decode_json( $got{clean} ), [qw(5.24 5.44 devel)],
          'clean: the minimum, the newest and devel';
        is_deeply decode_json( $got{images} ),
          {
            '5.24' => 'perl:5.24-buster',
            '5.44' => 'perl:5.44',
            devel  => 'perl:devel',
          },
          'images: the plain perl image for each clean Perl';
        is $got{newest}, '5.44', 'newest';
    },

    matrix_one_perl => sub {
        my $f = "$tmp/m-one";
        spew( $f, "5.26\n" );
        my ( $st, undef, $out ) =
          run_script( 'matrix', '--minimum', '5.26', '--file', $f );
        is $st, 0, 'exit 0';
        my %got = $out =~ /^(\w+)=(.*)$/mg;
        is_deeply decode_json( $got{clean} // 'null' ), [qw(5.26 devel)],
          'clean lists the Perl once when it is both minimum and newest';
    },

    matrix_bad => sub {
        my $n = 0;
        for my $bad ( "perl:evil\n", "5.24; rm -rf\n", "5.22\n", '' ) {
            my $f = "$tmp/m-bad-" . $n++;
            spew( $f, $bad );
            my ( $st, undef, $out ) =
              run_script( 'matrix', '--minimum', '5.24', '--file', $f );
            isnt $st, 0, "rejects " . ( length $bad ? $bad =~ s/\n//r : 'empty file' );
            is $out, '', 'output file empty';
        }
    },
);

for my $name ( sort keys %cases ) {
    subtest $name => $cases{$name};
}

done_testing;
