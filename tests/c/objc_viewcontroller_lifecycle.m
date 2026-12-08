#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <string.h>

/* spec: the design's item 3 -- the lifecycle methods 10.10 adds to NSViewController (the six it names, and
   viewDidLoad, the same class of gap), declared here as the swift-appkit view declares them */
@interface NSViewController (RecaulkLifecycleTest)
- (void)viewDidLoad;
- (void)viewWillAppear;
- (void)viewDidAppear;
- (void)viewWillDisappear;
- (void)viewDidDisappear;
- (void)viewWillLayout;
- (void)viewDidLayout;
@end

#ifdef RECAULK_OWN_VIEW_DID_LAYOUT
/* A program's own -viewDidLayout: the group finds a member already there, so it adds none of its members. */
static int ownCalls;
@implementation NSViewController (RecaulkOwnViewDidLayout)
- (void)viewDidLayout { ownCalls++; }
@end
#endif

static int childCalls, grandchildCalls, noSuperCalls;
@interface RecaulkChild : NSViewController
@end
@implementation RecaulkChild
- (void)viewDidLayout { childCalls++; [super viewDidLayout]; }
@end
@interface RecaulkGrandchild : RecaulkChild
@end
@implementation RecaulkGrandchild
- (void)viewDidLayout { grandchildCalls++; [super viewDidLayout]; }
@end
@interface RecaulkNoSuper : NSViewController
@end
@implementation RecaulkNoSuper
- (void)viewDidLayout { noSuperCalls++; }
@end

static int failures;
#define CHECK(cond, ...) do { if (!(cond)) { printf("FAIL: " __VA_ARGS__); printf("\n"); failures++; } } while (0)

static const char *names[] = { "viewDidLoad", "viewWillAppear", "viewDidAppear", "viewWillDisappear", "viewDidDisappear",
	"viewWillLayout", "viewDidLayout" };

static int count(void) {
	int n = 0;
	for (size_t i = 0; i < sizeof names / sizeof *names; i++)
		if (class_getInstanceMethod([NSViewController class], sel_getUid(names[i]))) n++;
	return n;
}

int main(int argc, char **argv) {
	NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
	const char *how = argc > 1 ? argv[1] : "";
	if (strcmp(how, "unrooted") == 0) {
		/* platform: 10.9's NSViewController has none of the seven (10.10) */
		CHECK(count() == 0, "an unrooted program's NSViewController has %d of the seven", count());
		CHECK(![[[[NSViewController alloc] init] autorelease] respondsToSelector:@selector(viewDidLayout)],
		      "an unrooted NSViewController responds to viewDidLayout");
	} else if (strcmp(how, "own") == 0) {
#ifdef RECAULK_OWN_VIEW_DID_LAYOUT
		CHECK(count() == 1, "the group added members although the program has its own viewDidLayout (%d of seven)", count());
		[[[[NSViewController alloc] init] autorelease] viewDidLayout];
		CHECK(ownCalls == 1, "the program's own viewDidLayout was replaced");
#endif
	} else {
		CHECK(count() == 7, "a rooted program's NSViewController has %d of the seven", count());
		NSViewController *plain = [[[NSViewController alloc] init] autorelease];
		[plain viewDidLoad];
		[plain viewWillAppear];
		[plain viewDidAppear];
		[plain viewWillDisappear];
		[plain viewDidDisappear];
		[plain viewWillLayout];
		[plain viewDidLayout];
		for (size_t i = 0; i < sizeof names / sizeof *names; i++) {
			const char *types = method_getTypeEncoding(class_getInstanceMethod([NSViewController class], sel_getUid(names[i])));
			CHECK(types && strcmp(types, "v16@0:8") == 0, "%s's encoding is %s", names[i], types ? types : "(none)");
		}
		/* override_super and chain */
		[[[[RecaulkGrandchild alloc] init] autorelease] viewDidLayout];
		CHECK(grandchildCalls == 1 && childCalls == 1, "the super chain ran grandchild %d, child %d times",
		      grandchildCalls, childCalls);
		[[[[RecaulkChild alloc] init] autorelease] viewDidLayout];
		CHECK(childCalls == 2, "a child calling super ran %d times", childCalls);
		/* override_no_super */
		[[[[RecaulkNoSuper alloc] init] autorelease] viewDidLayout];
		CHECK(noSuperCalls == 1, "a subclass not calling super ran %d times", noSuperCalls);
	}
	[pool drain];
	if (failures) return 1;
	printf("objc_viewcontroller_lifecycle %s: ok\n", how);
	return 0;
}
