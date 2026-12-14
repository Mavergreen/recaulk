#import <AppKit/AppKit.h>
int probePen(NSEvent *e) {
    NSPointingDeviceType t = e.pointingDeviceType;
    return t == NSPointingDeviceTypePen || t == NSPointingDeviceTypeEraser;
}
int probeButtons(NSEvent *e) {
    NSEventButtonMask m = (NSEventButtonMask)[e buttonMask];
    return (m & NSEventButtonMaskPenTip) && !(m & (NSEventButtonMaskPenLowerSide | NSEventButtonMaskPenUpperSide));
}
int probeSubtype(NSEvent *e) {
    NSEventSubtype s = [e subtype];
    return s == NSEventSubtypeMouseEvent || s == NSEventSubtypeTabletPoint || s == NSEventSubtypeTabletProximity;
}
