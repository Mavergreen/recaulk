// spec: verify.py -- one JSON report per probe process: {"mode", "status", "reason"?, "webkit", "checks"}
#import <Foundation/Foundation.h>

void reportBegin(NSString *mode, NSString *outPath);

// control, when the check has a positive control, is what the legitimate path showed; nil when it has none.
void reportCheck(NSString *name, id value, id control);

// The WebKit image mapped into this process: {"mapped_current_version": the mapped header's LC_ID_DYLIB
// current_version as "X.Y.Z", "version": the CFBundleVersion of the Info.plist on disk beside its path,
// "path": image path}, each NSNull when unknown.
NSDictionary *loadedWebKit(void);

// Writes the report and ends the process: status 0 once it is written. status is "ok" or "incomplete"; reason
// is nil for "ok". Safe from any thread: the first caller's report is the one written.
void reportFinish(NSString *status, NSString *reason) __attribute__((noreturn));
