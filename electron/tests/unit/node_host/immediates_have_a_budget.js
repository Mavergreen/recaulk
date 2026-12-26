// The turn's own CPU time, since on a busy machine any turn can last long without doing anything
let going = true, passes = 0;
on.ready = async () => {
  const chain = () => { passes++; if (going) setImmediate(chain); };
  chain();
  await call('after', 0.5);   // the run loop's own timer still fires
  going = false;
  const {longestCPU, turns} = host.callSync('counts');
  check(longestCPU > 0.001 && longestCPU < 0.010, `a turn of ${longestCPU} s`);
  check(passes / turns > 20, `${passes} passes in ${turns} turns`);
  end();
};
start();
