// spec: electron/content/schemas/receipt-schema.json, requirements-schema.json -- their rules for a launch
//
// A receipt that EHReceiptOpenFor reads has been held to every rule for reading it, and to none of these. The loader must
// make every one of these checks, before any of the app's code runs, and go on only if each returns 1. The library can't
// tell when one was left out.
//   webkit           the loader's own: the WebKit that is installed is at least EHReceiptWebKit, and at least the floor in
//                    EHContentRequirements, by recaulk_webkit_order (webkit_order.h); one that it can't order refuses. The
//                    observation requirement-refused says `webkit`
//   chosen           EHLaunchChosen, which looks at each Node by the rule installed. The next three, and bound, are of the one
//                    that it gives
//                    Nothing of it is loaded yet, so what they take is in EHInstalled: node_version, napi_version and
//                    module_version of its EMBEDDING, by EHJSONParse with 0 for CANONICAL and then EHJSONMember, and its
//                    PRODUCT and VERSION
//   node             EHLaunchNode
//   addons           EHLaunchAddons
//   presented        EHLaunchPresented
//   withdrawn        EHLaunchWithdrawn
//   statuses         EHLaunchStatuses
//   configurations   EHAcceptConfigurations, in EHAccept.h
//   bound            the loader's own: the core is opened with RTLD_NOW, and a name that the chosen Node lacks refuses, giving
//                    that Node's release. No other Node is tried then
//   the C++ library  the loader's own, by grammar.md "The C++ runtime": the image that Node's own library is bound to is in a
//                    prefix whose mavergreen.plist has the PRODUCT and at least the release that EMBEDDING's cxx_runtime asks for.
//                    The loader finds that image by the load commands of the libnode that is loaded, among the images that dyld
//                    has loaded, or by dladdr on a symbol taken from there, and never by its file name alone. A plist that can't
//                    be read refuses. Until then only the files were looked at, and dyld may have taken another library. The
//                    observation requirement-refused says `cxx-runtime` for whatever this refuses
//   addons, again    EHLaunchAddons with that plist's product and version, and the same NAPI and MODULES: each addon's
//                    min_version is of the library that is really loaded. The first time was for the files' alone
// Those before bound load nothing, so the core may be opened last, once an app that they refuse is out. The order changes no
// verdict: an app runs only if each check lets it. Of an app that several would refuse, only the reason that is named differs.
// Two more come later, the loader's own too, before an addon is opened:
//   its links        of an addon with no cxx_runtime in requirements.node, the load commands of it and of the payload's libraries
//                    that it loads name no libc++, libc++abi or libstdc++, or it refuses. contentlib.py's check_addon_links has it.
//                    The observation requirement-refused says `cxx-runtime`
//   load_before      files.load_before, by EHBundlePath (EHDisk.h) and EHNameSame (EHNames.h)
// A run as Node, by ELECTRON_RUN_AS_NODE where the receipt's fuse run_as_node is on, makes no window, so it skips configurations
// and the launch rules on switches, and no other check. The fuses node_options and node_cli_inspect still decide there.
// The rule creations is for the engine, at each creation, call and switch: the rest of EHAccept.h.
#ifndef EHLAUNCH_H
#define EHLAUNCH_H
#include "EHReceipt.h"

// Each returns 1, or 0 with a reason that starts with the rule's id. What couldn't be read is NULL. That refuses, but for an
// addon's needs: a PRODUCT, NAPI or MODULES that couldn't be read refuses only where an addon needs it. WHY may be NULL; no
// other pointer that a result goes to may.

// A Node that is installed, as the loader reads it from the files, before any of them is loaded
typedef struct {
    int64_t major;                      // of the product, as 24 for node24
    const char *embedding;              // the text of its share/node/embedding.json, or NULL if there is none that can be read
    size_t length;
    const char *product, *version;      // the C++ library that its libnode's load commands lead to, by the mavergreen.plist of
                                        // the prefix that holds its real path; NULL if that can't be read
} EHInstalled;
// spec: requirements-schema.json, rule chosen -- CHOSEN gets the one of INSTALLED, which has COUNT, that the app runs on. Of two
// with one major, only the first is looked at. It refuses in either mode, saying what is wrong with each Node that the content
// lists, and then CHOSEN is NULL. WHY is cut short where it doesn't fit: give it 700 bytes for each Node that the content lists,
// and 200 more. REQUIREMENT is then the word for the observation requirement-refused, by what a Node lacks: `node` if it is not
// there, or is none that the content takes; `addon` if it is, and its napi or modules won't do for an addon; `cxx-runtime` if only
// the C++ library won't, for an addon or for the Node itself. Of several Nodes, the word is of the one that is nearest to running
// the app: `cxx-runtime` before `addon`, and that before `node`. The least that is lacking is the least to put right, and one Node
// is enough, so that a second one which isn't installed at all is no reason. A strict app is allowed only the major that it was
// converted for, so no other one has a say. It isn't to free, and it is NULL if this returns 1.
int EHLaunchChosen(const EHContent *content, const EHReceipt *receipt, const EHInstalled *installed, size_t count, const EHInstalled **chosen,
                   const char **requirement, char *why, size_t size);
// The rule installed by itself, of one Node, for a report. EHLaunchChosen looks at each Node by it.
int EHLaunchInstalled(const EHContent *content, const EHInstalled *node, char *why, size_t size);

typedef struct { const char *node, *osRelease, *systemVersion; } EHMeasured;
// The observation requirement-refused says `environment` for whatever this refuses.
int EHLaunchPresented(const EHContent *content, const EHReceipt *receipt, const EHMeasured *real, char *why, size_t size);
// NODE is the version of the Node that was chosen, as "24.24.0", without a "v": node_version in its embedding.json, which is
// process.versions.node once it runs. Whether it has another major than the original's, or than the one that the app was
// converted for, goes to DIFFERS, for the observation. Such a Node refuses a strict app only. One whose version couldn't be
// read refuses an app in either mode, and then DIFFERS is 0.
int EHLaunchNode(const EHReceipt *receipt, const char *node, int *differs, char *why, size_t size);
// PRODUCT is "system", or a Mavergreen product with its VERSION. NAPI and MODULES are the chosen Node's,
// and 0 for one that couldn't be read. REQUIREMENT gets the word for the observation requirement-refused, of which there is one
// however many addons lack something: `addon` if NAPI or MODULES won't do for any of them, and `cxx-runtime` if only the C++
// library won't. It isn't to free, and it is NULL if this returns 1. WHY names the first addon that the word is for.
int EHLaunchAddons(const EHReceipt *receipt, int64_t napi, int64_t modules, const char *product, const char *version, const char **requirement,
                   char *why, size_t size);
// NAMES gets a list of the entries of the vocabulary that the app calls and the content has withdrawn, sorted, each for an
// observation. An empty list means none. It is set also where this refuses, and is the caller's, for EHJSONFree. It is NULL
// without memory, which refuses either mode; an entry that is withdrawn, a strict app only.
int EHLaunchWithdrawn(const EHContent *content, const EHReceipt *receipt, EHJSON **names, char *why, size_t size);
// WORSE gets a list of {"before", "entry", "now"}, by entry and then by "before", each once, each for an observation: NOW is null
// where the content's entry doesn't cover the app's version. An empty list means that nothing got worse. It is set also where
// this refuses, and is the caller's, for EHJSONFree. It is NULL without memory, which refuses either mode; an entry that got
// worse, a strict app only.
int EHLaunchStatuses(const EHContent *content, const EHReceipt *receipt, EHJSON **worse, char *why, size_t size);
#endif
