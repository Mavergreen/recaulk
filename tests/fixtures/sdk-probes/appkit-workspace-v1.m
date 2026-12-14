#define RECAULK_OBJC_PROVIDER_workspace_open 1
#define RECAULK_OBJC_PROVIDER_reduce_transparency 1
#import <AppKit/AppKit.h>
void probe(NSWorkspace *workspace, NSURL *url) {
    NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
    configuration.activates = !workspace.accessibilityDisplayShouldReduceTransparency;
    [workspace openURL:url configuration:configuration completionHandler:^(NSRunningApplication *app, NSError *error) {
        (void)app;
        (void)error;
    }];
    [workspace openApplicationAtURL:url configuration:configuration completionHandler:nil];
}
