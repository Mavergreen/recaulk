on.ready = async () => {
  const start = Date.now();
  same(await call('thread', 0.2), 'woken');
  const took = Date.now() - start;
  check(took >= 190 && took < 1000, `${took} ms`);
  end();
};
start();
