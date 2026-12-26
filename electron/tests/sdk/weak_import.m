// platform: runs where Aqua WebKit is installed; makes no view and no application
// spec: electron/runtime/host/EHWKImports.h -- a class or constant WebKit has is found, and one it lacks is nil
#import "EHWKImports.h"
#include <stdio.h>

__attribute__((availability(macos, introduced = 10.10)))
@interface WKInvented : NSObject
@end

// a subclass imports the metaclass too
@interface EHTestView : WKWebView
@end
@implementation EHTestView
@end

int main(void) {
    printf("WKWebView %s, WKInvented %s, WKWebsiteDataTypeCookies %s\n", [WKWebView class] ? "found" : "nil",
           [WKInvented class] ? "found" : "nil", &WKWebsiteDataTypeCookies ? "found" : "NULL");
    return 0;
}
