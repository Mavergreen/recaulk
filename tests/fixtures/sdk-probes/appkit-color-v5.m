#define RECAULK_OBJC_PROVIDER_color_system 1
#define RECAULK_OBJC_PROVIDER_color_teal 1
#define RECAULK_OBJC_PROVIDER_color_find 1
#define RECAULK_OBJC_PROVIDER_color_content 1
#define RECAULK_OBJC_PROVIDER_color_indigo 1
#import <AppKit/AppKit.h>
NSArray *probe(void) {
    return @[ [NSColor secondaryLabelColor], [NSColor systemBlueColor], [NSColor systemTealColor],
              [NSColor findHighlightColor], [NSColor controlAccentColor], [NSColor systemIndigoColor],
              [NSColor alternatingContentBackgroundColors][0] ];
}
