// spec: this machine may be someone's desktop -- for each test program that links the host. After this nothing that the host calls shows,
//       starts or changes anything outside the program: each such call does nothing and is noted in calls, as "outside CLASS SELECTOR",
//       "outside NSUserDefaults SELECTOR KEY" or "outside FUNCTION"; with calls nil, in the log. A keychain item, a setting and a pasteboard
//       are kept in private. A modal session or an alert ends at once: an alert with its second button, or its only one, and a panel with
//       Cancel. What else would tell of an end never does.
//       NO, with the reason on standard error, if one isn't in place, or if the home directory is the user's own, where the host would
//       delete caches and save downloads: the program must not go on.
//       Only this process is covered. The processes that a WKWebView starts have settings and caches of their own.
// spec: tests/electron/outside.sh -- fails if the host calls something else, unless outside.txt says why that is right
//   Call it before the host can run, and after setActivationPolicy:. A program's own stand-ins come after it, and win.
#import <Foundation/Foundation.h>
BOOL standInForOutside(NSMutableArray *calls);
// Also checked before the disposable guest runs its real paste tests.
BOOL hasScratchHome(void);

// Only for the disposable guest's WebKit1 round trip. All other cookie writes stay stood in for.
BOOL withGuestCookieWrites(void (*use)(void));
