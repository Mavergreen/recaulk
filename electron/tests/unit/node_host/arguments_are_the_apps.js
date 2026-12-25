// arguments: one --two -psn_0_123 --trace-warnings
same(process.argv.slice(1), ['one', '--two', '--trace-warnings']);
same(process.execArgv, []);
start(); end();
