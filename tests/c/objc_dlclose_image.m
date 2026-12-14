/* An image the host dlopens and dlcloses: built as a bundle or a dylib, linking librecaulk-objc.a with the timer
 * group's root (whose constructor adds +[NSTimer timerWithTimeInterval:repeats:block:], its IMP in this image), or
 * with an Objective-C class of its own and no Recaulk (-DOWN_CLASS), or as plain C (-DPLAIN_C). */
#ifndef PLAIN_C
#import <Foundation/Foundation.h>
#endif

#ifdef OWN_CLASS
@interface RecaulkDlcloseProbe : NSObject
@end
@implementation RecaulkDlcloseProbe
@end
#endif

__attribute__((visibility("default"))) int image_marker(void) { return 42; }
