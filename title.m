#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <stdio.h>
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 101000
@interface NSWindow (TitleProbe)
@property NSInteger titleVisibility;
@property BOOL titlebarAppearsTransparent;
@end
#endif
static void report(NSWindow *w, const char *step) {
    printf("TITLE %s hidden=%ld transparent=%d title=%s\n",step,(long)w.titleVisibility,
        w.titlebarAppearsTransparent,w.title.UTF8String);
}
int main(int argc,char **argv) { @autoreleasepool {
    setbuf(stdout,NULL);
    [NSApplication sharedApplication];
    for(int i=1;i<argc;i++) if(!dlopen(argv[i],RTLD_NOW|RTLD_LOCAL)){puts(dlerror());return 2;}
    for (NSString *key in @[@"titleVisibility",@"setTitleVisibility:",@"titlebarAppearsTransparent",@"setTitlebarAppearsTransparent:"]) {
        Method m=class_getInstanceMethod([NSWindow class],NSSelectorFromString(key));
        Dl_info info={0};
        if(m)dladdr((void *)method_getImplementation(m),&info);
        printf("TITLE %s %s %s\n",key.UTF8String,m?method_getTypeEncoding(m):"-",info.dli_fname?strrchr(info.dli_fname,'/')+1:"-");
    }
    NSWindow *w=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,200,100) styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:YES];
    if(![w respondsToSelector:@selector(titleVisibility)]||![w respondsToSelector:@selector(titlebarAppearsTransparent)])return 0;
    w.title=@"First";report(w,"initial");
    w.titleVisibility=1;w.titlebarAppearsTransparent=YES;report(w,"hide");
    w.titleVisibility=0;w.titlebarAppearsTransparent=NO;report(w,"show");
    w.titleVisibility=1;w.title=@"Next";report(w,"rename");
    w.titleVisibility=0;report(w,"restore");
} }
