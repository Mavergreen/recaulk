start();
let error = thrown(() => host.callSync('fail', 'the reason'));
check(error instanceof Error, 'an Error');
same([error.code, error.message], ['EH_HOST_ERROR', 'the reason']);
error = thrown(() => host.callSync('nowhere'));
same([error.code, error.message], ['EH_HOST_ERROR', 'no command nowhere']);
same(thrown(() => host.callSync('fail', '')).message, 'host call failed', 'no text');
same(host.callSync('check', {ok: true}), null, 'a result that is nothing');
end();
