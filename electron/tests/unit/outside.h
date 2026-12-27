// spec: this machine may be someone's desktop -- for each test program that links the host. After this nothing that the host calls shows,
//       starts or changes anything outside the program: each such call does nothing and is noted in calls, as "outside CLASS SELECTOR" or
//       "outside FUNCTION"; with calls nil, in the log. A keychain item and a pasteboard are kept in private. A modal session or an alert
//       ends at once, with the second button; what else would tell of an end never does.
//       NO, with the reason on standard error, if one isn't in place: the program must not go on.
// spec: tests/electron/outside.sh -- fails if the host calls something else, unless outside.txt says why that is right
//   Call it before the host can run, and after setActivationPolicy:. A program's own stand-ins come after it, and win.
#import <Foundation/Foundation.h>
BOOL standInForOutside(NSMutableArray *calls);
