/* -[NSControl usesSingleLineMode] and -setUsesSingleLineMode: (10.10): the control's cell's, which 10.9's NSCell has
   (10.6). -[NSControl lineBreakMode] and -setLineBreakMode: (10.10) likewise, from NSCell's (10.0). self is typed
   NSControl * and the cell NSCell *, so a consumer's strict guard can close each send. A control with no cell reads NO
   and NSLineBreakByWordWrapping, NSCell's own default, and ignores each setter. */
#import "workspace-private.h"
BOOL __recaulk_objc_control_uses_single_line_mode(NSControl *self, SEL _cmd) {
    (void)_cmd;
    NSCell *cell = [self cell];
    return [cell usesSingleLineMode];
}
void __recaulk_objc_control_set_uses_single_line_mode(NSControl *self, SEL _cmd, BOOL flag) {
    (void)_cmd;
    NSCell *cell = [self cell];
    [cell setUsesSingleLineMode:flag];
}
NSLineBreakMode __recaulk_objc_control_line_break_mode(NSControl *self, SEL _cmd) {
    (void)_cmd;
    NSCell *cell = [self cell];
    return cell ? [cell lineBreakMode] : NSLineBreakByWordWrapping;
}
void __recaulk_objc_control_set_line_break_mode(NSControl *self, SEL _cmd, NSLineBreakMode mode) {
    (void)_cmd;
    NSCell *cell = [self cell];
    [cell setLineBreakMode:mode];
}
