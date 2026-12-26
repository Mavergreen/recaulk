// What a snapshot made with node_host/make-snapshot.js left on the global object
say(`marker ${globalThis.snapshotMarker}`);
on.ready = () => setTimeout(() => new (require('worker_threads').Worker)('', {eval: true}).on('exit', end), 5);
start();
