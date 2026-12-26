use strict;
use warnings;

use Test::More;
use Plack::Test;
use HTTP::Request::Common;

# When the request cannot be built, dispatch answers 400 before any route
# runs. If an error hook dies while that 400 is built and an
# on_hook_exception hook halts the response, the hook wrapper leaves the
# halted response in place for the dispatcher to read. It must not still be
# there for the next request, which may come from another client.

{
    package HaltingApp;
    use Dancer2;
    set logger     => 'null';
    set serializer => 'JSON';

    my $fail = 1;
    hook before_error => sub {
        if ($fail) { $fail = 0; die "error hook failed\n" }
    };
    hook on_hook_exception => sub {
        my ($app) = @_;
        $app->response->status(418);
        $app->response->halt;
    };

    post '/' => sub { { got => request->data } };
}

my $test = Plack::Test->create( HaltingApp->to_app );

my $refused = $test->request(
    POST '/',
    Content_Type => 'application/json',
    Content      => '{"a": 1,',
);
is $refused->code, 400, 'a malformed body is refused';

my $res = $test->request(
    POST '/',
    Content_Type => 'application/json',
    Content      => '{"a": 1}',
);
is $res->code, 200, 'the next request is answered by its route';
is $res->content, '{"got":{"a":1}}', '... with its own data';

done_testing;
