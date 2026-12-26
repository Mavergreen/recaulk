// The receipt's fuses, and what they let reach Node from outside. No Node here, so that the loader can hold it.
#ifndef EH_NODE_FILTER_H
#define EH_NODE_FILTER_H

#ifdef __cplusplus
extern "C" {
#endif

// For the app and for run-as-Node. A bit that isn't set is a fuse that is off, or that couldn't be read: always the stricter.
enum {
    EHFuseNodeOptions = 1 << 0,   // off: NODE_OPTIONS and NODE_EXTRA_CA_CERTS are ignored
    EHFuseInspect = 1 << 1,       // off: nothing from outside opens Node's inspector. A program's own inspector.open()
                                  // does, as in Electron. Unlike Electron, Node mode then refuses --env-file and
                                  // --config-file, and the first even as the program's own argument unless "--" is before
    EHFuseRunAsNode = 1 << 2      // off: recaulk_run_as_node refuses
};

// EHNodeFilter.c

enum { EHNodeFilterApp = 1, EHNodeFilterNode = 2 };   // EHNodeKept.mode is 0 while nothing was filtered
enum { EHNodeKeptCount = 5 };
// What was set aside. The caller owns it and starts it from zeros, or a call that failed might pass for one that didn't. The
// strings last as long as the process.
typedef struct {
    int mode;
    unsigned flags;
    struct { const char *name; char *value; } variables[EHNodeKeptCount];   // value is NULL if it was not set
} EHNodeKept;

// The only change to the environment that the runtime makes. Once per process, while it has one thread: loading WebKit
// leaves 3 running on 10.9.5, and getenv on one of them would race with it. Each copy of EHNodeFilter.c counts for itself, so
// the core must have none: the loader has one, for the app, and runasnode another. 0, or -1 and *error (malloc'd), with
// nothing changed, if it was called before.
//
// App:  Electron's rules for a packaged app, by flags. Sets aside OPENSSL_CONF, OPENSSL_MODULES, OPENSSL_ENGINES,
//       SSL_CERT_FILE and SSL_CERT_DIR, for good. With the inspect fuse off, blocks SIGUSR1 on this thread.
// Node: Electron's rules for ELECTRON_RUN_AS_NODE. NODE_OPTIONS stays whole if this same program started this one. Sets
//       aside OPENSSL_CONF only, and the caller puts it back once Node has started. recaulk_run_as_node does both itself.
// Both: removes the names the runtime once set for its own child, and the libraries it once inserted into one.
int EHNodeFilterEnvironment(int mode, unsigned flags, EHNodeKept *kept, char **error);

// EHNodeArguments.c

// The app's arguments that Node may parse. out has room for argc pointers, and gets argv's own, but for argv[0]: Node looks
// for options there too, so one that begins with "-" becomes "node". Returns their count.
int EHNodeFilterArguments(int argc, char **argv, unsigned flags, char **out);

#ifdef __cplusplus
}
#endif

#endif
