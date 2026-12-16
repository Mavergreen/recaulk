#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <dispatch/dispatch.h>
#include <stdio.h>
#include <string.h>

/* tests/objc-dylib.sh's program: linked against libRecaulkObjC.dylib ("dylib") it checks each later name the dylib
   gives behaves; linked without it ("bare") it checks 10.9 lacks each selector, so the first proves something.
   The declarations are the later SDKs' (MacOSX11.3.sdk), as the recipes declare them. */
@interface NSApplication (RecaulkObjCDylibTest)
- (NSAppearance *)effectiveAppearance;
@end
@interface NSWorkspace (RecaulkObjCDylibTest)
- (BOOL)accessibilityDisplayShouldReduceTransparency;
- (void)openApplicationAtURL:(NSURL *)url configuration:(id)configuration
           completionHandler:(void (^)(NSRunningApplication *app, NSError *error))handler;
- (void)openURL:(NSURL *)url configuration:(id)configuration
    completionHandler:(void (^)(NSRunningApplication *app, NSError *error))handler;
@end
@interface NSWindow (RecaulkObjCDylibTest)
- (NSInteger)titleVisibility;
- (void)setTitleVisibility:(NSInteger)visibility;
- (NSInteger)toolbarStyle;
- (void)setToolbarStyle:(NSInteger)style;
- (void)performWindowDragWithEvent:(NSEvent *)event;
+ (BOOL)allowsAutomaticWindowTabbing;
+ (void)setAllowsAutomaticWindowTabbing:(BOOL)allows;
@end
@interface CAOpenGLLayer (RecaulkObjCDylibTest)
- (CGColorSpaceRef)colorspace;
- (void)setColorspace:(CGColorSpaceRef)space;
@end
@interface NSColor (RecaulkObjCDylibTest)
+ (NSColor *)secondaryLabelColor;
+ (NSColor *)tertiaryLabelColor;
+ (NSColor *)quaternaryLabelColor;
+ (NSColor *)placeholderTextColor;
+ (NSColor *)systemBlueColor;
+ (NSColor *)systemIndigoColor;
+ (NSColor *)systemTealColor;
+ (NSColor *)findHighlightColor;
+ (NSColor *)separatorColor;
+ (NSColor *)controlAccentColor;
+ (NSArray *)alternatingContentBackgroundColors;
@end

#ifdef WITH_DYLIB
@interface CAMetalLayer : CALayer
@end
@interface MTLTextureDescriptor : NSObject
@end
@interface MTLDepthStencilDescriptor : NSObject
@end
@interface MTLRenderPassDescriptor : NSObject
@end
@interface MTLRenderPipelineDescriptor : NSObject
@end
@interface MTLSamplerDescriptor : NSObject
@end
@interface NSAccessibilityElement : NSObject
@end
@interface NSWorkspaceOpenConfiguration : NSObject
+ (instancetype)configuration;
@property BOOL activates, promptsUserIfNeeded, addsToRecentItems, hides;
@property (getter=isForPrinting) BOOL forPrinting;
@property (copy) NSArray *arguments;
@end
/* a workspace whose launch call records how the open configuration reached it, and on which thread */
@interface RecaulkTestWorkspace : NSWorkspace {
@public
	NSWorkspaceLaunchOptions options;
	int launches, on_main;
}
@end
@implementation RecaulkTestWorkspace
- (NSRunningApplication *)launchApplicationAtURL:(NSURL *)url options:(NSWorkspaceLaunchOptions)o
                                   configuration:(NSDictionary *)configuration error:(NSError **)error {
	(void)url;
	(void)configuration;
	options = o;
	launches++;
	on_main = [NSThread isMainThread];
	if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError userInfo:nil];
	return nil;
}
@end
/* counts its deallocations, to see what a handler captured is freed */
static int trackers_freed;
@interface RecaulkTestTracker : NSObject
@end
@implementation RecaulkTestTracker
- (void)dealloc {
	trackers_freed++;
	[super dealloc];
}
@end
/* subclasses, as JavaFX's glass subclasses CAMetalLayer and NSAccessibilityElement: each binds its superclass by
   the later class's name */
@interface RecaulkTestMetalLayer : CAMetalLayer
@end
@implementation RecaulkTestMetalLayer
@end
@interface RecaulkTestElement : NSAccessibilityElement
@end
@implementation RecaulkTestElement
@end

extern CGColorRef CGColorCreateCopyByMatchingToColorSpace(CGColorSpaceRef, CGColorRenderingIntent, CGColorRef,
                                                          CFDictionaryRef);
extern NSString *const NSPasteboardTypeURL, *const NSPasteboardTypeFileURL,
    *const NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification;
extern id MTLCreateSystemDefaultDevice(void);
extern NSArray *MTLCopyAllDevices(void);
typedef float test_float4 __attribute__((ext_vector_type(4)));
extern const struct { test_float4 columns[4]; } matrix_identity_float4x4;
extern void *nw_path_monitor_create(void);
extern void nw_path_monitor_set_queue(void *, dispatch_queue_t);
extern void nw_path_monitor_set_update_handler(void *, void (^)(void *));
extern void nw_path_monitor_set_cancel_handler(void *, void (^)(void));
extern void nw_path_monitor_start(void *);
extern void nw_path_monitor_cancel(void *);
extern bool nw_path_is_expensive(void *), nw_path_is_constrained(void *);
extern void *nw_retain(void *);
extern void nw_release(void *);
extern id objc_alloc_init(Class), objc_opt_new(Class);
extern Class objc_opt_class(id);
extern BOOL objc_opt_isKindOfClass(id, Class), objc_opt_respondsToSelector(id, SEL);
typedef struct { uint32_t platform, version; } test_build_version;
extern bool _availability_version_check(uint32_t, test_build_version *);
#endif
/* records whether NSApp's delegate was cleared off the main thread */
@interface RecaulkTestDelegateWatcher : NSObject {
@public
	int cleared, cleared_off_main;
}
@end
@implementation RecaulkTestDelegateWatcher
- (void)observeValueForKeyPath:(NSString *)k ofObject:(id)o change:(NSDictionary *)change context:(void *)x {
	(void)k;
	(void)o;
	(void)x;
	id d = [change objectForKey:NSKeyValueChangeNewKey];
	if (d && d != [NSNull null]) return;
	cleared++;
	if (![NSThread isMainThread]) cleared_off_main++;
}
@end

static int failures;
#define CHECK(cond, ...) do { if (!(cond)) { printf("FAIL: " __VA_ARGS__); printf("\n"); failures++; } } while (0)

static int responds(Class c, SEL s, BOOL meta) {
	return (meta ? class_getClassMethod(c, s) : class_getInstanceMethod(c, s)) != NULL;
}
static const struct { const char *cls; const char *sel; BOOL meta; } sels[] = {
	{ "NSApplication", "effectiveAppearance", NO },
	{ "NSWorkspace", "accessibilityDisplayShouldReduceTransparency", NO },
	{ "NSWorkspace", "openApplicationAtURL:configuration:completionHandler:", NO },
	{ "NSWorkspace", "openURLs:withApplicationAtURL:configuration:completionHandler:", NO },
	{ "NSWorkspace", "openURL:configuration:completionHandler:", NO },
	{ "NSWindow", "setTitleVisibility:", NO },
	{ "NSWindow", "setToolbarStyle:", NO },
	{ "NSWindow", "performWindowDragWithEvent:", NO },
	{ "NSWindow", "setAllowsAutomaticWindowTabbing:", YES },
	{ "CAOpenGLLayer", "setColorspace:", NO },
	{ "NSColor", "secondaryLabelColor", YES },
	{ "NSColor", "systemTealColor", YES },
	{ "NSColor", "findHighlightColor", YES },
	{ "NSColor", "controlAccentColor", YES },
	{ "NSColor", "systemIndigoColor", YES },
};
#define NSELS (sizeof sels / sizeof sels[0])

#ifdef WITH_DYLIB
static void srgb_is(NSColor *c, double r, double g, double b, const char *what) {
	NSColor *s = [c colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
	CHECK(s && fabs([s redComponent] - r / 255) < 0.002 && fabs([s greenComponent] - g / 255) < 0.002 &&
	      fabs([s blueComponent] - b / 255) < 0.002, "%s is not sRGB %g %g %g", what, r, g, b);
}

static void selectors(void) {
	NSApplication *app = [NSApplication sharedApplication];
	/* platform: 10.9's NSAppearance has no -name (10.10); a named appearance is one object */
	CHECK([app effectiveAppearance] == [NSAppearance appearanceNamed:NSAppearanceNameAqua], "effectiveAppearance is not Aqua");
	CHECK(![[NSWorkspace sharedWorkspace] accessibilityDisplayShouldReduceTransparency], "transparency is reduced");
	NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, 50, 50) styleMask:NSTitledWindowMask
	                                            backing:NSBackingStoreBuffered defer:YES];
	/* platform: 10.9 always draws the title and the expanded toolbar, and has no window tabs; nothing a program can
	 * read on 10.9 changes with these setters, so what is observable is that each getter answers the constant 10.9
	 * shows whatever was set, and that sending them raises nothing */
	[w setTitleVisibility:1];
	CHECK([w titleVisibility] == 0, "titleVisibility is %ld, not NSWindowTitleVisible", (long)[w titleVisibility]);
	[w setToolbarStyle:3];
	CHECK([w toolbarStyle] == 1, "toolbarStyle is %ld, not NSWindowToolbarStyleExpanded", (long)[w toolbarStyle]);
	NSRect before = [w frame];
	NSEvent *down = [NSEvent mouseEventWithType:NSLeftMouseDown location:NSMakePoint(10, 10) modifierFlags:0
	                                  timestamp:0 windowNumber:0 context:nil eventNumber:0 clickCount:1 pressure:1];
	/* no button is down, so the stale event starts no drag: the call returns, and the window stays put. platform: the
	 * drag itself needs the left button really held down ([NSEvent pressedMouseButtons]), which no headless test can
	 * do; posting synthetic mouse events needs the accessibility permission a test run lacks */
	[w performWindowDragWithEvent:down];
	CHECK(NSEqualRects(before, [w frame]), "a drag with no button down moved the window");
	[NSWindow setAllowsAutomaticWindowTabbing:YES];
	CHECK(![NSWindow allowsAutomaticWindowTabbing], "10.9 tabs windows automatically");
	[w release];

	CAOpenGLLayer *layer = [CAOpenGLLayer layer];
	CHECK([layer colorspace] == NULL, "a new layer's colorspace is not NULL");
	CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	[layer setColorspace:space];
	CFIndex held = CFGetRetainCount(space);
	CGColorSpaceRelease(space);
	CHECK([layer colorspace] == space, "the colorspace set is not the one read back");
	CHECK(held >= 2, "the layer does not retain its colorspace");
	[layer setColorspace:NULL];
	CHECK([layer colorspace] == NULL, "a NULL colorspace does not clear it");

	srgb_is([NSColor systemBlueColor], 0, 122, 255, "systemBlueColor");
	srgb_is([NSColor systemTealColor], 89, 173, 196, "systemTealColor");
	srgb_is([NSColor systemIndigoColor], 88, 86, 214, "systemIndigoColor");
	CHECK(fabs([[NSColor secondaryLabelColor] alphaComponent] - 0.5) < 0.01, "secondaryLabelColor is not half opaque");
	CHECK([[NSColor tertiaryLabelColor] alphaComponent] < [[NSColor secondaryLabelColor] alphaComponent] &&
	      [[NSColor quaternaryLabelColor] alphaComponent] < [[NSColor tertiaryLabelColor] alphaComponent],
	      "the label colors do not fade in order");
	CHECK([[NSColor findHighlightColor] isEqual:[NSColor yellowColor]], "findHighlightColor is not yellow");
	CHECK([[NSColor separatorColor] isEqual:[NSColor gridColor]], "separatorColor is not gridColor");
	CHECK([[NSColor controlAccentColor] isEqual:[NSColor colorForControlTint:[NSColor currentControlTint]]],
	      "controlAccentColor is not the control tint's color");
	CHECK([[NSColor alternatingContentBackgroundColors] isEqual:[NSColor controlAlternatingRowBackgroundColors]],
	      "alternatingContentBackgroundColors are not 10.9's alternating row colors");

	/* an application that is not there: the launch fails, and the handler is called once with the error */
	NSWorkspaceOpenConfiguration *config = [NSWorkspaceOpenConfiguration configuration];
	CHECK([config activates] && [config promptsUserIfNeeded] && [config addsToRecentItems] && ![config hides],
	      "a new configuration's defaults are not 10.15's");
	CHECK([config arguments] && [[config arguments] count] == 0, "a new configuration's arguments are not empty");
	config.promptsUserIfNeeded = NO;
	CHECK(![config promptsUserIfNeeded], "promptsUserIfNeeded does not keep NO");
	dispatch_semaphore_t done = dispatch_semaphore_create(0);
	__block int calls = 0;
	__block BOOL failed = NO;
	[[NSWorkspace sharedWorkspace] openApplicationAtURL:[NSURL fileURLWithPath:@"/nonexistent/Recaulk Test.app"]
	                                      configuration:config
	                                  completionHandler:^(NSRunningApplication *a, NSError *e) {
		calls++;
		failed = (a == nil && e != nil);
		dispatch_semaphore_signal(done);
	}];
	CHECK(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) == 0,
	      "openApplicationAtURL's handler was not called");
	CHECK(calls == 1 && failed, "opening a missing application did not fail through the handler once");
	dispatch_release(done);

	/* the configuration reaches 10.9's launch call as its options, off the caller's (main) thread, and never asks
	 * for an error alert, which off the main thread would be AppKit drawing on a background thread */
	RecaulkTestWorkspace *tw = [[RecaulkTestWorkspace alloc] init];
	NSWorkspaceOpenConfiguration *oc = [NSWorkspaceOpenConfiguration configuration];
	oc.activates = NO;
	oc.hides = YES;
	oc.forPrinting = YES;
	oc.addsToRecentItems = NO;
	dispatch_semaphore_t done3 = dispatch_semaphore_create(0);
	__block int calls3 = 0;
	[tw openApplicationAtURL:[NSURL fileURLWithPath:@"/nonexistent/Recaulk Test.app"] configuration:oc
	       completionHandler:^(NSRunningApplication *a, NSError *e) {
		(void)a;
		(void)e;
		calls3++;
		dispatch_semaphore_signal(done3);
	}];
	CHECK(dispatch_semaphore_wait(done3, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) == 0,
	      "the test workspace's handler was not called");
	CHECK(calls3 == 1 && tw->launches == 1, "the launch ran %d times and the handler %d", tw->launches, calls3);
	CHECK(!tw->on_main, "the launch ran on the caller's main thread: the open is synchronous");
	CHECK(!(tw->options & NSWorkspaceLaunchWithErrorPresentation), "the launch asks for an error alert");
	NSWorkspaceLaunchOptions want = NSWorkspaceLaunchAsync | NSWorkspaceLaunchWithoutActivation | NSWorkspaceLaunchAndHide |
	                                NSWorkspaceLaunchAndPrint | NSWorkspaceLaunchWithoutAddingToRecents;
	CHECK((tw->options & want) == want, "the configuration did not reach the launch options (0x%lx)",
	      (unsigned long)tw->options);
	dispatch_release(done3);
	[tw release];
}

static void symbols(void) {
	CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB), gray = CGColorSpaceCreateDeviceGray();
	CGFloat c[4] = { 1, 0.5, 0, 0.5 };
	CGColorRef red = CGColorCreate(rgb, c);
	CGColorRef same = CGColorCreateCopyByMatchingToColorSpace(rgb, kCGRenderingIntentDefault, red, NULL);
	CHECK(same && CGColorEqualToColor(same, red), "matching to the color's own space is not a copy");
	CGColorRef g = CGColorCreateCopyByMatchingToColorSpace(gray, kCGRenderingIntentDefault, red, NULL);
	CHECK(g && CFEqual(CGColorGetColorSpace(g), gray) && CGColorGetNumberOfComponents(g) == 2,
	      "matching sRGB to gray did not give a gray color");
	/* the gray of orange (1, 0.5, 0) lies strictly between black and white, and the alpha is kept */
	if (g) {
		const CGFloat *v = CGColorGetComponents(g);
		CHECK(v[0] > 0.2 && v[0] < 0.9, "orange's gray is %g", (double)v[0]);
		CHECK(fabs(v[1] - 0.5) < 0.001, "the gray kept alpha %g, not 0.5", (double)v[1]);
	}
	CGFloat gc[2] = { 0.5, 0.25 };
	CGColorRef mid = CGColorCreate(gray, gc);
	CGColorRef back = CGColorCreateCopyByMatchingToColorSpace(rgb, kCGRenderingIntentDefault, mid, NULL);
	CHECK(back && CGColorGetNumberOfComponents(back) == 4, "matching gray to sRGB did not give an RGB color");
	if (back) {
		const CGFloat *v = CGColorGetComponents(back);
		CHECK(fabs(v[0] - v[1]) < 0.02 && fabs(v[1] - v[2]) < 0.02 && v[0] > 0.2 && v[0] < 0.9,
		      "mid gray became %g %g %g in sRGB", (double)v[0], (double)v[1], (double)v[2]);
		CHECK(fabs(v[3] - 0.25) < 0.001, "the RGB color kept alpha %g, not 0.25", (double)v[3]);
		CGColorRelease(back);
	}
	CGColorRelease(mid);
	CHECK(!CGColorCreateCopyByMatchingToColorSpace(NULL, kCGRenderingIntentDefault, red, NULL) &&
	      !CGColorCreateCopyByMatchingToColorSpace(rgb, kCGRenderingIntentDefault, NULL, NULL),
	      "a NULL space or color does not give NULL");
	if (same) CGColorRelease(same);
	if (g) CGColorRelease(g);
	CGColorRelease(red);
	CGColorSpaceRelease(rgb);
	CGColorSpaceRelease(gray);

	CHECK([NSPasteboardTypeURL isEqualToString:@"public.url"], "NSPasteboardTypeURL is %s", [NSPasteboardTypeURL UTF8String]);
	CHECK([NSPasteboardTypeFileURL isEqualToString:@"public.file-url"], "NSPasteboardTypeFileURL is wrong");
	CHECK([NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification isEqualToString:@"NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification"], "unexpected display notification name");
	CHECK(MTLCreateSystemDefaultDevice() == nil, "10.9 has a Metal device");
	NSArray *devices = MTLCopyAllDevices();
	CHECK(devices && [devices count] == 0, "10.9 lists Metal devices");
	[devices release];
	for (int i = 0; i < 4; i++)
		for (int j = 0; j < 4; j++)
			CHECK(matrix_identity_float4x4.columns[i][j] == (i == j), "matrix_identity_float4x4[%d][%d]", i, j);

	void *m = nw_path_monitor_create();
	CHECK(m != NULL, "nw_path_monitor_create gave NULL");
	dispatch_queue_t q = dispatch_queue_create("recaulk.test.path", NULL);
	dispatch_semaphore_t cancelled = dispatch_semaphore_create(0);
	__block int updates = 0;
	__block void *snapshot = NULL;
	nw_path_monitor_set_queue(m, q);
	nw_path_monitor_set_update_handler(m, ^(void *path) { snapshot = nw_retain(path); updates++; });
	nw_path_monitor_set_cancel_handler(m, ^{ dispatch_semaphore_signal(cancelled); });
	nw_path_monitor_start(m);
	nw_retain(m);
	nw_release(m);
	nw_path_monitor_cancel(m);
	CHECK(dispatch_semaphore_wait(cancelled, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0,
	      "cancel did not call the cancel handler on the queue");
	nw_release(m);
	CHECK(updates == 1 && snapshot, "expected one initial path before cancellation");
	CHECK(!nw_path_is_expensive(snapshot) && !nw_path_is_constrained(snapshot), "unexpected path cost");
	nw_release(snapshot);
	dispatch_release(cancelled);
	dispatch_release(q);
	CHECK(!nw_path_is_expensive(NULL) && !nw_path_is_constrained(NULL), "a path is expensive or constrained");

	/* a handler that captures its monitor (and a tracker) is freed once the monitor is cancelled and released */
	{
		id mon = (id)nw_path_monitor_create();
		RecaulkTestTracker *tracker = [[RecaulkTestTracker alloc] init];
		dispatch_queue_t q2 = dispatch_queue_create("recaulk.test.path2", NULL);
		dispatch_semaphore_t done2 = dispatch_semaphore_create(0);
		int before = trackers_freed;
		nw_path_monitor_set_queue(mon, q2);
		nw_path_monitor_set_update_handler(mon, ^(void *path) { (void)path; [mon self]; [tracker self]; });
		nw_path_monitor_set_cancel_handler(mon, ^{ [mon self]; dispatch_semaphore_signal(done2); });
		[tracker release];
		nw_path_monitor_start(mon);
		nw_path_monitor_cancel(mon);
		CHECK(dispatch_semaphore_wait(done2, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0,
		      "the capturing monitor's cancel handler did not run");
		dispatch_sync(q2, ^{});
		nw_release(mon);
		CHECK(trackers_freed == before + 1, "a cancelled, released monitor's handlers were never freed");
		dispatch_release(done2);
		dispatch_release(q2);
	}

	/* spec: MacOSX11.3.sdk NSWorkspace.h -- NSWorkspaceOpenConfiguration's properties as the SDK declares them: each
	 * the stand-in has, with the SDK's getter and setter names and their x86_64 type encodings */
	static const struct { const char *name, *getter, *setter, *type; } props[] = {
		{ "promptsUserIfNeeded", "promptsUserIfNeeded", "setPromptsUserIfNeeded:", "c" },
		{ "addsToRecentItems", "addsToRecentItems", "setAddsToRecentItems:", "c" },
		{ "activates", "activates", "setActivates:", "c" },
		{ "hides", "hides", "setHides:", "c" },
		{ "hidesOthers", "hidesOthers", "setHidesOthers:", "c" },
		{ "forPrinting", "isForPrinting", "setForPrinting:", "c" },
		{ "createsNewApplicationInstance", "createsNewApplicationInstance", "setCreatesNewApplicationInstance:", "c" },
		{ "allowsRunningApplicationSubstitution", "allowsRunningApplicationSubstitution",
		  "setAllowsRunningApplicationSubstitution:", "c" },
		{ "arguments", "arguments", "setArguments:", "@" },
		{ "environment", "environment", "setEnvironment:", "@" },
		{ "appleEvent", "appleEvent", "setAppleEvent:", "@" },
		{ "architecture", "architecture", "setArchitecture:", "i" },
		{ "requiresUniversalLinks", "requiresUniversalLinks", "setRequiresUniversalLinks:", "c" },
	};
	Class oc = [NSWorkspaceOpenConfiguration class];
	for (unsigned i = 0; i < sizeof props / sizeof *props; i++) {
		char want_get[32], want_set[32];
		snprintf(want_get, sizeof want_get, "%s16@0:8", props[i].type);
		snprintf(want_set, sizeof want_set, "v%d@0:8%s16", *props[i].type == '@' ? 24 : 20, props[i].type);
		Method g = class_getInstanceMethod(oc, sel_registerName(props[i].getter));
		Method st = class_getInstanceMethod(oc, sel_registerName(props[i].setter));
		CHECK(g && !strcmp(method_getTypeEncoding(g), want_get), "the configuration's -%s is missing or not %s",
		      props[i].getter, want_get);
		CHECK(st && !strcmp(method_getTypeEncoding(st), want_set), "the configuration's -%s is missing or not %s",
		      props[i].setter, want_set);
		objc_property_t pr = class_getProperty(oc, props[i].name);
		CHECK(pr != NULL, "the configuration has no %s property", props[i].name);
		if (pr && strcmp(props[i].name, props[i].getter)) {
			char *attr = property_copyAttributeValue(pr, "G");
			CHECK(attr && !strcmp(attr, props[i].getter), "the %s property's getter is not %s", props[i].name,
			      props[i].getter);
			free(attr);
		}
	}
	NSWorkspaceOpenConfiguration *pc = [NSWorkspaceOpenConfiguration configuration];
	pc.forPrinting = YES;
	CHECK(pc.forPrinting, "forPrinting does not keep YES");

	CHECK([CAMetalLayer superclass] == [CALayer class], "CAMetalLayer is not a CALayer");
	CHECK([[RecaulkTestMetalLayer layer] isKindOfClass:[CALayer class]], "a CAMetalLayer subclass is not a layer");
	CHECK([[RecaulkTestElement superclass] respondsToSelector:@selector(accessibilityElementWithRole:frame:label:parent:)],
	      "NSAccessibilityElement is not the stand-in");
	Class descriptors[] = { [MTLTextureDescriptor class], [MTLDepthStencilDescriptor class],
		[MTLRenderPassDescriptor class], [MTLRenderPipelineDescriptor class], [MTLSamplerDescriptor class] };
	for (unsigned i = 0; i < 5; i++)
		CHECK(descriptors[i] && [descriptors[i] superclass] == [NSObject class], "Metal descriptor %u", i);

	id o = objc_alloc_init([NSObject class]), n = objc_opt_new([NSObject class]);
	CHECK(o && n && objc_opt_class(o) == [NSObject class] && objc_opt_isKindOfClass(o, [NSObject class]) &&
	      objc_opt_respondsToSelector(o, @selector(description)), "libobjc's later entry points");
	[o release];
	[n release];
	test_build_version ten9 = { 1, 0x000a0900 }, far = { 1, 0x00630000 };
	CHECK(_availability_version_check(1, &ten9) && !_availability_version_check(1, &far),
	      "_availability_version_check does not compare against 10.9");
	/* ___chkstk_darwin probes rax bytes below the stack pointer and keeps rax and rcx, as clang's callers expect */
	unsigned long rax = 0x3000, rcx = 0x1234, rax_out, rcx_out;
	__asm__ volatile("callq ____chkstk_darwin"
	                 : "=a"(rax_out), "=c"(rcx_out) : "a"(rax), "c"(rcx) : "memory", "cc");
	CHECK(rax_out == rax && rcx_out == rcx, "___chkstk_darwin changed rax or rcx");
}
#endif

/* spec: README.md "libRecaulkObjC.dylib" -- before 10.12 NSApp's delegate is assign: released, it stays a dangling
 * pointer (bare); with the dylib it becomes nil. The delegate is compared as a pointer, never messaged. Launching posts
 * NSApplicationWillFinishLaunchingNotification, which is when the dylib starts observing NSApp. */
static void delegate_zeroes(int zeroes) {
	if (NSAppKitVersionNumber >= 1504) return;
	[NSApplication sharedApplication];
	[[NSNotificationCenter defaultCenter] postNotificationName:NSApplicationWillFinishLaunchingNotification object:NSApp];
	NSObject *d = [[NSObject alloc] init];
	[NSApp setDelegate:(id)d];
	CHECK([NSApp delegate] == (id)d, "NSApp did not take the delegate");
	uintptr_t was = (uintptr_t)d;
	[d release];
	uintptr_t now = (uintptr_t)[NSApp delegate];
	if (zeroes) CHECK(now == 0, "NSApp's released delegate was not zeroed");
	else CHECK(now == was, "10.9's NSApp no longer names its released delegate (the bare case changed)");
	/* a second delegate, set after observing began, is zeroed too */
	if (zeroes) {
		NSObject *e = [[NSObject alloc] init];
		[NSApp setDelegate:(id)e];
		[e release];
		CHECK([NSApp delegate] == nil, "NSApp's second released delegate was not zeroed");
	} else [NSApp setDelegate:nil];
	if (!zeroes) return;
	/* a delegate released off the main thread is cleared on the main thread, soon after */
	RecaulkTestDelegateWatcher *watcher = [[RecaulkTestDelegateWatcher alloc] init];
	[NSApp addObserver:watcher forKeyPath:@"delegate" options:NSKeyValueObservingOptionNew context:NULL];
	NSObject *f = [[NSObject alloc] init];
	[NSApp setDelegate:(id)f];
	dispatch_semaphore_t released = dispatch_semaphore_create(0);
	dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
		[f release];
		dispatch_semaphore_signal(released);
	});
	dispatch_semaphore_wait(released, DISPATCH_TIME_FOREVER);
	dispatch_release(released);
	for (int i = 0; i < 100 && [NSApp delegate]; i++)
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	CHECK([NSApp delegate] == nil, "a delegate released off the main thread was not zeroed");
	CHECK(watcher->cleared >= 1 && watcher->cleared_off_main == 0, "the delegate was cleared off the main thread");
	[NSApp removeObserver:watcher forKeyPath:@"delegate"];
	[watcher release];
}

int main(int argc, char **argv) {
	@autoreleasepool {
		if (argc != 2) { puts("usage: objc_dylib bare|dylib"); return 2; }
		int have = 0;
		for (unsigned i = 0; i < NSELS; i++) {
			int r = responds(objc_getClass(sels[i].cls), sel_registerName(sels[i].sel), sels[i].meta);
			if (!strcmp(argv[1], "bare")) CHECK(!r, "10.9's %s answers %s", sels[i].cls, sels[i].sel);
			else CHECK(r, "%s does not answer %s with libRecaulkObjC.dylib", sels[i].cls, sels[i].sel);
			have += r;
		}
#ifdef WITH_DYLIB
		if (!strcmp(argv[1], "dylib")) {
			@try { symbols(); } @catch (NSException *e) { CHECK(0, "symbols raised %s", [[e reason] UTF8String]); }
			@try { selectors(); } @catch (NSException *e) { CHECK(0, "selectors raised %s", [[e reason] UTF8String]); }
		}
#endif
		delegate_zeroes(!strcmp(argv[1], "dylib"));
		(void)have;
	}
	if (!failures) puts("ok");
	return failures != 0;
}
