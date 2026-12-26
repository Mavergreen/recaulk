start();
same(host.callSync('what'), '2 0');
same(host.post('what'), undefined, 'post');
receiver.reply = (id, error, value) => {
  same([id, error, value], [9007199254740991, null, '1 9007199254740991']);
  end();
};
for (const id of [0, -1, 1.5, 9007199254740992, NaN, '1', undefined, 1n, null])
  same(thrown(() => host.call('fail', '', id)).name, 'TypeError', `id ${String(id)}`);
same(thrown(() => host.post(1)).name, 'TypeError', 'a method that is no string');
same(host.call('what', null, 9007199254740991), undefined, 'call');
