#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <recaulk/accessibility.h>

/* A consumer of the groups, for tests/objc-provider-groups.sh: one send of each member, which 10.9 lacks,
   so Drydock's strict analyzer calls each one unsupported unless it credits the group that provides it. */
@interface NSTimer (RecaulkGroupConsumer)
+ (NSTimer *)scheduledTimerWithTimeInterval:(NSTimeInterval)interval repeats:(BOOL)repeats block:(void (^)(NSTimer *timer))block;
+ (NSTimer *)timerWithTimeInterval:(NSTimeInterval)interval repeats:(BOOL)repeats block:(void (^)(NSTimer *timer))block;
@end
@interface NSColor (RecaulkGroupConsumer)
+ (NSColor *)labelColor;
+ (NSColor *)linkColor;
@end
@interface NSScreen (RecaulkGroupConsumer)
- (NSEdgeInsets)safeAreaInsets;
@end
@interface NSGraphicsContext (RecaulkGroupConsumer)
+ (NSGraphicsContext *)graphicsContextWithCGContext:(CGContextRef)graphicsPort flipped:(BOOL)initialFlippedState;
- (CGContextRef)CGContext;
@end
@interface NSTextField (RecaulkGroupConsumer)
+ (instancetype)labelWithString:(NSString *)s;
+ (instancetype)wrappingLabelWithString:(NSString *)s;
+ (instancetype)labelWithAttributedString:(NSAttributedString *)s;
+ (instancetype)textFieldWithString:(NSString *)s;
@end
@interface NSButton (RecaulkGroupConsumer)
+ (instancetype)buttonWithTitle:(NSString *)s target:(id)t action:(SEL)a;
+ (instancetype)buttonWithImage:(NSImage *)im target:(id)t action:(SEL)a;
+ (instancetype)buttonWithTitle:(NSString *)s image:(NSImage *)im target:(id)t action:(SEL)a;
+ (instancetype)checkboxWithTitle:(NSString *)s target:(id)t action:(SEL)a;
+ (instancetype)radioButtonWithTitle:(NSString *)s target:(id)t action:(SEL)a;
@end
@interface NSImageView (RecaulkGroupConsumer)
+ (instancetype)imageViewWithImage:(NSImage *)im;
@end
@interface NSView (RecaulkGroupConsumer)
- (void)setAccessibilityLabel:(NSString *)label;
- (NSString *)accessibilityLabel;
- (void)setAccessibilityRole:(NSString *)role;
- (NSString *)accessibilityRole;
- (void)setAccessibilityChildren:(NSArray *)children;
- (NSArray *)accessibilityChildren;
- (void)setAccessibilitySelectedTextRange:(NSRange)range;
- (NSRange)accessibilitySelectedTextRange;
- (NSRect)accessibilityFrame;
- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event;
- (void)didCloseMenu:(NSMenu *)menu withEvent:(NSEvent *)event;
@end
@interface NSStatusItem (RecaulkGroupConsumer)
- (id)button;
@end
@interface NSApplication (RecaulkGroupConsumer)
- (void)enumerateWindowsWithOptions:(NSInteger)options usingBlock:(void (^)(NSWindow *window, BOOL *stop))block;
@end
@interface NSApplication (RecaulkGroupConsumerLater)
- (NSAppearance *)effectiveAppearance;
@end
@interface NSWorkspace (RecaulkGroupConsumerLater)
- (BOOL)accessibilityDisplayShouldReduceTransparency;
- (void)openApplicationAtURL:(NSURL *)url configuration:(id)configuration completionHandler:(void (^)(NSRunningApplication *app, NSError *error))handler;
- (void)openURLs:(NSArray *)urls withApplicationAtURL:(NSURL *)application configuration:(id)configuration completionHandler:(void (^)(NSRunningApplication *app, NSError *error))handler;
- (void)openURL:(NSURL *)url configuration:(id)configuration completionHandler:(void (^)(NSRunningApplication *app, NSError *error))handler;
@end
@interface NSWindow (RecaulkGroupConsumerLater)
- (NSInteger)titleVisibility;
- (void)setTitleVisibility:(NSInteger)visibility;
- (NSInteger)toolbarStyle;
- (void)setToolbarStyle:(NSInteger)style;
- (void)performWindowDragWithEvent:(NSEvent *)event;
+ (BOOL)allowsAutomaticWindowTabbing;
+ (void)setAllowsAutomaticWindowTabbing:(BOOL)allows;
@end
@interface CAOpenGLLayer (RecaulkGroupConsumerLater)
- (CGColorSpaceRef)colorspace;
- (void)setColorspace:(CGColorSpaceRef)space;
@end
@interface NSColor (RecaulkGroupConsumerLater)
+ (NSColor *)secondaryLabelColor;
+ (NSColor *)tertiaryLabelColor;
+ (NSColor *)quaternaryLabelColor;
+ (NSColor *)placeholderTextColor;
+ (NSColor *)systemBlueColor;
+ (NSColor *)systemBrownColor;
+ (NSColor *)systemGrayColor;
+ (NSColor *)systemGreenColor;
+ (NSColor *)systemOrangeColor;
+ (NSColor *)systemPinkColor;
+ (NSColor *)systemPurpleColor;
+ (NSColor *)systemRedColor;
+ (NSColor *)systemYellowColor;
+ (NSColor *)systemTealColor;
+ (NSColor *)findHighlightColor;
+ (NSColor *)unemphasizedSelectedTextColor;
+ (NSColor *)unemphasizedSelectedTextBackgroundColor;
+ (NSColor *)unemphasizedSelectedContentBackgroundColor;
+ (NSColor *)selectedContentBackgroundColor;
+ (NSColor *)separatorColor;
+ (NSArray *)alternatingContentBackgroundColors;
+ (NSColor *)controlAccentColor;
+ (NSColor *)systemIndigoColor;
+ (NSColor *)colorWithColorSpace:(NSColorSpace *)space hue:(CGFloat)h saturation:(CGFloat)s brightness:(CGFloat)v alpha:(CGFloat)a;
@end
@interface NSViewController (RecaulkGroupConsumer)
- (void)viewDidLoad;
- (void)viewWillAppear;
- (void)viewDidAppear;
- (void)viewWillDisappear;
- (void)viewDidDisappear;
- (void)viewWillLayout;
- (void)viewDidLayout;
@end
@interface NSCell (RecaulkGroupConsumer)
- (void)setAccessibilityLabel:(NSString *)label;
- (NSString *)accessibilityLabel;
- (void)setAccessibilityRole:(NSString *)role;
- (NSString *)accessibilityRole;
- (void)setAccessibilityChildren:(NSArray *)children;
- (NSArray *)accessibilityChildren;
- (void)setAccessibilitySelectedTextRange:(NSRange)range;
- (NSRange)accessibilitySelectedTextRange;
- (NSRect)accessibilityFrame;
@end

/* A class of the consumer's own with only a 10.10 getter, which the accessibility bridge (an own-absent group) is
   called on with a literal class, so Drydock checks the class and credits the bridge's IMPs. */
@interface RecaulkGroupBridged : NSView
- (NSString *)accessibilityRole;
@end
@implementation RecaulkGroupBridged
- (NSString *)accessibilityRole { return NSAccessibilityButtonRole; }
@end

int main(int argc, char **argv) {
	(void)argv;
	recaulk_accessibility_bridge([RecaulkGroupBridged class]);
	if (argc > 5) {
		[NSTimer scheduledTimerWithTimeInterval:1 repeats:NO block:^(NSTimer *t) { (void)t; }];
		[NSTimer timerWithTimeInterval:1 repeats:NO block:^(NSTimer *t) { (void)t; }];
		[NSColor labelColor];
		[NSColor linkColor];
		[[NSGraphicsContext currentContext] CGContext];
		[[NSScreen mainScreen] safeAreaInsets];
		[NSTextField labelWithString:@"Hi"];
		[NSTextField wrappingLabelWithString:@"Hi"];
		[NSTextField labelWithAttributedString:nil];
		[NSTextField textFieldWithString:@"Hi"];
		[NSButton buttonWithTitle:@"Hi" target:nil action:NULL];
		[NSButton buttonWithImage:nil target:nil action:NULL];
		[NSButton buttonWithTitle:@"Hi" image:nil target:nil action:NULL];
		[NSButton checkboxWithTitle:@"Hi" target:nil action:NULL];
		[NSButton radioButtonWithTitle:@"Hi" target:nil action:NULL];
		[NSImageView imageViewWithImage:nil];
		[NSGraphicsContext graphicsContextWithCGContext:NULL flipped:NO];
		/* receivers from sends the 10.9 SDK types with the class (Drydock's floor-signatures.tsv): alloc,
		   -[NSWindow contentView] and -[NSControl cell] return id there, which leaves every send after it unresolved */
		NSView *view = [[NSMenuItem separatorItem] view];
		NSCell *cell = [[[NSApplication sharedApplication] mainWindow] defaultButtonCell];
		[view setAccessibilityLabel:@"x"];
		(void)[view accessibilityLabel];
		[view setAccessibilityRole:@"x"];
		(void)[view accessibilityRole];
		[view setAccessibilityChildren:nil];
		(void)[view accessibilityChildren];
		[view setAccessibilitySelectedTextRange:NSMakeRange(0, 0)];
		(void)[view accessibilitySelectedTextRange];
		(void)[view accessibilityFrame];
		[view willOpenMenu:nil withEvent:nil];
		[view didCloseMenu:nil withEvent:nil];
		NSViewController *vc = [[NSSpellChecker sharedSpellChecker] substitutionsPanelAccessoryViewController];
		[vc viewDidLoad];
		[vc viewWillAppear];
		[vc viewDidAppear];
		[vc viewWillDisappear];
		[vc viewDidDisappear];
		[vc viewWillLayout];
		[vc viewDidLayout];
		[cell setAccessibilityLabel:@"x"];
		(void)[cell accessibilityLabel];
		[cell setAccessibilityRole:@"x"];
		(void)[cell accessibilityRole];
		[cell setAccessibilityChildren:nil];
		(void)[cell accessibilityChildren];
		[cell setAccessibilitySelectedTextRange:NSMakeRange(0, 0)];
		(void)[cell accessibilitySelectedTextRange];
		(void)[cell accessibilityFrame];
		(void)[[[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength] button];
		[[NSApplication sharedApplication] enumerateWindowsWithOptions:0 usingBlock:^(NSWindow *w, BOOL *stop) {
			(void)w;
			(void)stop;
		}];
		NSWindow *window = [[NSApplication sharedApplication] mainWindow];
		NSWorkspace *workspace = [NSWorkspace sharedWorkspace];
		(void)[[NSApplication sharedApplication] effectiveAppearance];
		(void)[workspace accessibilityDisplayShouldReduceTransparency];
		[window setTitleVisibility:1];
		(void)[window titleVisibility];
		[window setToolbarStyle:3];
		(void)[window toolbarStyle];
		[window performWindowDragWithEvent:[NSApp currentEvent]];
		[NSWindow setAllowsAutomaticWindowTabbing:NO];
		(void)[NSWindow allowsAutomaticWindowTabbing];
		(void)[NSColor secondaryLabelColor];
		(void)[NSColor tertiaryLabelColor];
		(void)[NSColor quaternaryLabelColor];
		(void)[NSColor placeholderTextColor];
		(void)[NSColor systemBlueColor];
		(void)[NSColor systemBrownColor];
		(void)[NSColor systemGrayColor];
		(void)[NSColor systemGreenColor];
		(void)[NSColor systemOrangeColor];
		(void)[NSColor systemPinkColor];
		(void)[NSColor systemPurpleColor];
		(void)[NSColor systemRedColor];
		(void)[NSColor systemYellowColor];
		(void)[NSColor systemTealColor];
		(void)[NSColor findHighlightColor];
		(void)[NSColor unemphasizedSelectedTextColor];
		(void)[NSColor unemphasizedSelectedTextBackgroundColor];
		(void)[NSColor unemphasizedSelectedContentBackgroundColor];
		(void)[NSColor selectedContentBackgroundColor];
		(void)[NSColor separatorColor];
		(void)[NSColor alternatingContentBackgroundColors];
		(void)[NSColor controlAccentColor];
		(void)[NSColor systemIndigoColor];
		(void)[NSColor colorWithColorSpace:[NSColorSpace sRGBColorSpace] hue:0.1 saturation:0.8 brightness:0.9 alpha:1];
		[workspace openApplicationAtURL:nil configuration:nil completionHandler:nil];
		[workspace openURLs:nil withApplicationAtURL:nil configuration:nil completionHandler:nil];
		[workspace openURL:nil configuration:nil completionHandler:nil];
	}
	return 0;
}
