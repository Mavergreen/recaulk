#import <AppKit/AppKit.h>
NSDictionary *probe(NSImage *icon, NSString *version) {
    return @{NSAboutPanelOptionApplicationIcon: icon, NSAboutPanelOptionApplicationVersion: version};
}
