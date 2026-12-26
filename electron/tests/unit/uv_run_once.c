// platform: host-agnostic -- plain C
// spec: tests/electron/node-host.sh -- stands in for uv_run in a host whose guard was taken out, so that the host can count
//       what it does wrong while libuv itself is never entered twice, which may crash
int uv_run(void *loop, int mode);
int EHTestRunOnce(void *loop, int mode);
int EHTestRunOnce(void *loop, int mode) {
    static int running;
    if (running) return 0;
    running = 1;
    int alive = uv_run(loop, mode);
    running = 0;
    return alive;
}
