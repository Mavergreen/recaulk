// The one place that names an engine: the rest of the host has an id<EHEngine>.
#import "EHEngine.h"

// NAME: "wk", or "webkit1", which only a test host (EH_TEST_HOST) has. nil, with *error, for another, and for one that can't be made.
// TOLD is for "wk". Its keys: bundleId, the app's own; scripts, the directory of electron/runtime/js; versions, argv, env and
// systemVersion, as a preload is told them; observe, a block, EHWKSetup's. The last two may be missing.
id<EHEngine> EHMakeEngine(NSString *name, NSDictionary *told, NSError **error);

// Whether the WebKit that this process has loaded is VERSION, by its CFBundleVersion, and has what "wk" is made with.
BOOL EHHasWebKit(NSString *version, NSError **error);

#ifdef EH_TEST_HOST
// Whether that engine says which document speaks, and so has worlds and clone.js's text (EHFrameRef attributed).
BOOL EHEngineAttributes(NSString *name);
#endif
