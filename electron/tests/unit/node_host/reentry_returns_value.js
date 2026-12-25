// callSync, inside it a request to the app, and the app's answer: each a value of its own
on.double = ({n}) => ({doubled: n * 2, sync: host.callSync('echo', 'three deep')});
start();
const got = host.callSync('request', {method: 'double', payload: {n: 21}});
same(got.value, {doubled: 42, sync: 'three deep'});
same(got.status, 0);
same(host.callSync('request', {method: 'nothing', payload: 1}).error, 'on[method] is not a function');
on.quiet = () => undefined;
same(host.callSync('request', {method: 'quiet'}).type, 'nothing', 'undefined');
on.none = () => null;
same(host.callSync('request', {method: 'none'}).type, 'null', 'null');
end();
