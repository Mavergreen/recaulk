#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <string.h>

@interface NSControl (RecaulkLineBreakTest)
- (NSLineBreakMode)lineBreakMode;
- (void)setLineBreakMode:(NSLineBreakMode)mode;
@end

/* spec: the plan's Review Focus -- a cell class that answers its own lineBreakMode is what the control reports */
@interface RecaulkCharWrapCell : NSTextFieldCell
@end
@implementation RecaulkCharWrapCell
- (NSLineBreakMode)lineBreakMode { return NSLineBreakByCharWrapping; }
@end

static int failures;
#define CHECK(cond, ...) do { if (!(cond)) { printf("FAIL: " __VA_ARGS__); printf("\n"); failures++; } } while (0)

static void encoding(SEL sel, const char *want) {
	const char *types = method_getTypeEncoding(class_getInstanceMethod([NSControl class], sel));
	CHECK(types && strcmp(types, want) == 0, "%s's encoding is %s, not %s", sel_getName(sel), types ? types : "(none)", want);
}

int main(int argc, char **argv) {
	NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
	BOOL rooted = argc > 1 && strcmp(argv[1], "rooted") == 0;
	NSTextField *field = [[[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 100, 20)] autorelease];
	BOOL getter = [field respondsToSelector:@selector(lineBreakMode)];
	BOOL setter = [field respondsToSelector:@selector(setLineBreakMode:)];
	if (!rooted) {
		/* platform: 10.9's NSControl has no lineBreakMode (10.10); its NSCell has (10.0) */
		CHECK(!getter && !setter, "an unrooted program's NSControl has lineBreakMode");
	} else {
		CHECK(getter && setter, "a rooted program's NSControl lacks lineBreakMode or its setter");
		if (getter && setter) {
			[field setLineBreakMode:NSLineBreakByTruncatingTail];
			CHECK([field lineBreakMode] == NSLineBreakByTruncatingTail, "the control does not read its truncating tail back");
			CHECK([[field cell] lineBreakMode] == NSLineBreakByTruncatingTail, "setting the control's did not set its cell's");

			NSControl *bare = [[[NSControl alloc] initWithFrame:NSZeroRect] autorelease];
			[bare setCell:nil];
			[bare setLineBreakMode:NSLineBreakByClipping];
			CHECK([bare lineBreakMode] == NSLineBreakByWordWrapping, "a control with no cell does not read word wrapping");

			/* cell_replaced */
			NSTextFieldCell *clip = [[[NSTextFieldCell alloc] initTextCell:@""] autorelease];
			[clip setLineBreakMode:NSLineBreakByClipping];
			[field setCell:clip];
			CHECK([field lineBreakMode] == NSLineBreakByClipping, "the control does not read a replaced cell's clipping");

			/* cell_override */
			[field setCell:[[[RecaulkCharWrapCell alloc] initTextCell:@""] autorelease]];
			CHECK([field lineBreakMode] == NSLineBreakByCharWrapping, "the control does not answer its cell's override");

			encoding(@selector(lineBreakMode), "Q16@0:8");
			encoding(@selector(setLineBreakMode:), "v24@0:8Q16");
		}
	}
	[pool drain];
	if (failures) return 1;
	printf("objc_control_line_break %s: ok\n", rooted ? "rooted" : "unrooted");
	return 0;
}
