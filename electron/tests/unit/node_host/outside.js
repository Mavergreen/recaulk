// What got in from outside. EH_QUESTION is the question; an ordinary node can be asked the same, as the control, by its
// first argument
const app = typeof host !== 'undefined';
const print = (answer) => app ? say(answer) : console.log(String(answer));
const quit = () => app ? end() : process.exit();
const get = app ? require('module').createRequire('/nowhere/app.js') : require;
const {spawnSync} = get('child_process');
const child = (name) => spawnSync('/bin/sh', ['-c', `echo "\${${name}-unset}"`], {encoding: 'utf8'}).stdout.trim();
const url = () => get('inspector').url()?.replace(/\d+\/.*/, 'PORT') ?? 'no inspector';
// A server with a certificate of our own CA, and whether a client that asks for nothing special trusts it
const tls = `(done) => {
  const tls = require('tls'), fs = require('fs'), {EH_KEY: key, EH_CERT: cert} = process.env;
  const server = tls.createServer({key: fs.readFileSync(key), cert: fs.readFileSync(cert)}, (s) => s.on('error', () => {}));
  server.listen(0, '127.0.0.1', () => {
    const socket = tls.connect({port: server.address().port, host: '127.0.0.1', servername: 'localhost', rejectUnauthorized: false});
    socket.on('secureConnect', () => {
      const answer = [socket.authorized ? 'trusted' : 'not trusted', socket.getEphemeralKeyInfo().name || 'other'];
      socket.destroy(); server.close(); done(answer);
    });
  });
}`;
const connect = (index) => Function('require', `return ${tls}`)(get)((answer) => { print(answer[index]); quit(); });
const questions = {
  options() { print(`${get('http').maxHeaderSize}, child ${child('NODE_OPTIONS')}`); quit(); },
  starts() { print('started'); quit(); },
  paths() {
    for (const name of ['by-node-path', 'by-home']) {
      try { print(get(name)); } catch (error) { print(error.code); }
    }
    quit();
  },
  usr1() {
    process.kill(process.pid, 'SIGUSR1');
    setTimeout(() => {
      print(url());
      if (app) print(host.callSync('threads').includes('SignalInspector') ? 'watched' : 'not watched');
      quit();
    }, 500);
  },
  usr1Child() {
    print(spawnSync('/bin/sh', ['-c', 'kill -USR1 $$; echo survived'], {encoding: 'utf8'}).stdout.trim() || 'ended');
    get('child_process').execFile('/bin/sh', ['-c', 'kill -USR1 $$; echo survived'], (error) => { print(error?.signal); quit(); });
  },
  inspect() { print(url()); quit(); },
  arguments() { print(process.traceProcessWarnings === true ? 'warnings traced' : 'not traced'); quit(); },
  trust() { connect(0); },
  trustInWorker() {
    const {Worker} = get('worker_threads');
    new Worker(`(${tls})((answer) => require('worker_threads').parentPort.postMessage(answer))`, {eval: true})
      .on('message', ([answer]) => { print(answer); quit(); });
  },
  trustAfterChild() { child('HOME'); connect(0); },
  // The app's own environment, a child's, and what the child_process wrapper could give a child
  aside() {
    for (const name of ['OPENSSL_CONF', 'OPENSSL_MODULES', 'OPENSSL_ENGINES', 'SSL_CERT_FILE', 'SSL_CERT_DIR'])
      print([process.env[name], child(name), app ? host.kept[name] : 'no host'].map(String).join(' '));
    quit();
  },
  group() { connect(1); }};
if (app) { on.ready = questions[process.env.EH_QUESTION]; start(); } else questions[process.argv[2]]();
