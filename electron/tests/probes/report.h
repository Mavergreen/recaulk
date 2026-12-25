// spec: verify.py -- one JSON report per probe process: {"mode", "status", "reason"?, "webkit", "checks"}
#import <Foundation/Foundation.h>

void reportBegin(NSString *mode, NSString *outPath);

// control, when the check has a positive control, is what the legitimate path showed; nil when it has none.
void reportCheck(NSString *name, id value, id control);

// The WebKit image mapped into this process: {"mapped_current_version": the mapped header's LC_ID_DYLIB
// current_version as "X.Y.Z", "version": the CFBundleVersion of the Info.plist on disk beside its path,
// "path": image path}, each NSNull when unknown.
NSDictionary *loadedWebKit(void);

// PATH, a file or a directory this process made, is removed by reportFinish if it is still there: a self-timeout
// ends the process from another thread, past any @finally. A directory is given before what is made in it.
void reportTransient(NSString *path);

// Removes PATH now, a file or else an empty directory, and forgets it.
void reportRemoveTransient(NSString *path);

// Writes the report and ends the process: status 0 once it is written. status is "ok" or "incomplete"; reason
// is nil for "ok". Safe from any thread: the first caller's report is the one written.
void reportFinish(NSString *status, NSString *reason) __attribute__((noreturn));
