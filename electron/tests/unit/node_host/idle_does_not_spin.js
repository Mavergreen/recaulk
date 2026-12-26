on.ready = async () => { const turns = await call('idleTurns'); check(turns < 5, `${turns} turns in 1 s`); end(); };
start();
