package Dancer2::Serializer::YAML;
# ABSTRACT: Serializer for handling YAML data

use Moo;
use Carp 'croak';
use Encode;
use Module::Runtime 'use_module';
use Sub::Defer;

with 'Dancer2::Core::Role::Serializer';

has '+content_type' => ( default => sub {'text/x-yaml'} );

# deferred helpers. These are called as class methods, but need to
# ensure YAML is loaded.
#
# They run outside a Dancer2 app, so there is no app logger for the engine to
# send diagnostics to, and a failed parse would otherwise return undef and say
# nothing at all. Warn instead, so the caller still gets to see what went
# wrong.
sub _warn_log_cb {
    my ( $level, $message ) = @_;

    # The message is whatever the parser left in $@, and whether it ends in a
    # newline varies by backend, so strip the line ending it came with and
    # supply exactly one: no blank line after a message that already ended in
    # one, and no "at <this file> line <n>" appended by warn to one that did not.
    $message =~ s/\r?\n\z//;
    warn "$message\n";
    return 1;
}

my $_from_yaml = defer_sub 'Dancer2::Serializer::YAML::from_yaml' => sub {
    use_module('YAML');
    sub { __PACKAGE__->new( log_cb => \&_warn_log_cb )->deserialize(@_) };
};

my $_to_yaml = defer_sub 'Dancer2::Serializer::YAML::to_yaml' => sub {
    use_module('YAML');
    sub { __PACKAGE__->new( log_cb => \&_warn_log_cb )->serialize(@_) };
};

# class definition
sub BUILD { use_module('YAML') }

sub serialize {
    my ( $self, $entity ) = @_;
    encode('UTF-8', YAML::Dump($entity));
}

sub deserialize {
    my ( $self, $content ) = @_;

    # Content reaching here is untrusted -- for an app with 'serializer: YAML'
    # (or Serializer::Mutable, which maps both text/x-yaml and text/html to
    # this class) it is the raw request body.
    #
    # YAML tags can ask the loader to build things that are not data.
    # !!perl/hash:Some::Class instantiates an arbitrary blessed object, which
    # is the entry point for DESTROY/AUTOLOAD gadget chains, and !!perl/code
    # asks for a string eval. Both are refused here.
    #
    # These are set explicitly rather than left to YAML.pm's defaults so the
    # behaviour does not depend on which YAML.pm the user resolved: LoadBlessed
    # only defaults to 0 from YAML 1.30, and the variable itself only exists
    # from 1.25 (which is why cpanfile floors YAML -- see the note there).
    #
    # UseCode must be zeroed as well: YAML::Loader::Base decides on code
    # loading with a plain OR -- load_code($YAML::LoadCode || $YAML::UseCode) --
    # so LoadCode = 0 alone is defeated by an ambient $YAML::UseCode = 1, and
    # the !!perl/code string eval is not gated on LoadBlessed at all.
    local $YAML::LoadBlessed = 0;
    local $YAML::LoadCode    = 0;
    local $YAML::UseCode     = 0;

    my $data;
    eval {
        $data = YAML::Load(decode('UTF-8', $content));
        1;
    } or do {
        my $error = $@ || 'Zombie Error';
        # The loader ends its error with "at <its own file> line <n>.", on
        # a line of its own, and the error is sent to the client in a 400:
        # remove it, as the JSON serializer does, and rethrow.
        $error =~ s/\s+at \S+ line \d+\.$//;
        die $error;
    };
    return $data;
}

1;

__END__

=head1 DESCRIPTION

This is a serializer engine that allows you to turn Perl data structures into
YAML output and vice-versa.

=head1 METHODS

=attr content_type

Returns 'text/x-yaml'

=func fom_yaml($content)

This is an helper available to transform a YAML data structure to a Perl data structures.

=func to_yaml($content)

This is an helper available to transform a Perl data structure to YAML.

Calling this function will B<not> trigger the serialization's hooks.

=method serialize($content)

Serializes a data structure to a YAML structure.

=method deserialize($content)

Deserializes a YAML structure to a data structure.
