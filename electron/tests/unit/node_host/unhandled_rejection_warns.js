// status: 1
// stderr: UnhandledPromiseRejectionWarning
// It warns and goes on, and the app's status becomes 1, unless it sets another
on.ready = () => {
  Promise.reject(new Error('unhandled'));
  setTimeout(() => { same(process.exitCode, 1); process.exitCode = 0; Promise.reject(new Error('again')); setTimeout(end, 20); }, 50);
};
start();
