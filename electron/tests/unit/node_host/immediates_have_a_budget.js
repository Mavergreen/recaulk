let going = true, passes = 0;
on.ready = async () => {
  const chain = () => { passes++; if (going) setImmediate(chain); };
  chain();
  await call('after', 0.5);   // the run loop's own timer still fires
  going = false;
  const {longest} = host.callSync('counts');
  check(longest < 0.010, `a turn of ${longest} s`);
  check(passes > 5000, `${passes} passes`);
  end();
};
start();
