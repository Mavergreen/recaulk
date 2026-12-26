// platform: macOS-only
// spec: verify.py "N1_PLANTED" -- one executable holds two hosts, whose pumps differ. build-electron-node-probes.sh compiles
//       this file and EHNodeHost.cc twice: as they are, and with EH_NODE_PROBE_DEFAULT_MODE_ONLY and each of the host's names
//       defined as another
#include "probe.h"

#ifdef EH_NODE_PROBE_DEFAULT_MODE_ONLY
extern const char EHNodeProbeDefaultModeOnly;   // in no other build of EHNodeHost.cc, so a wrong pairing does not link
#define TABLE probePlanted
__attribute__((used)) static const char *const marker = &EHNodeProbeDefaultModeOnly;
#define PUMP "default"
#else
#define TABLE probeCommon
#define PUMP "common"
#endif

static void *create(const EHNodeFacts *f, int c, char **v, const EHNodeKept *k, EHNodeCallbacks b, char **e) {
    return EHNodeHostCreate(f, c, v, k, b, e);
}
static int run(void *h, const char *bootstrap, void *settings) { return EHNodeHostRun(h, bootstrap, settings); }
static void event(void *h, const char *name, CFTypeRef payload) { EHNodeEvent(h, name, payload); }
static int request(void *h, const char *m, CFTypeRef p, CFTypeRef *r, char **e) { return EHNodeRequest(h, m, p, r, e); }
static int depth(void *h) { return EHNodeDepth(h); }
static void wake(void *h) { EHNodeWake(h); }
static int stop(void *h) { return EHNodeHostStop(h); }
__attribute__((noreturn)) static void end(void *h, int code) { EHNodeHostEnd(h, code); }
static EHNodeCounts counts(void *h) { return EHNodeHostCounts(h); }

const ProbeHost TABLE = {PUMP, create, run, event, request, depth, wake, stop, end, counts};
