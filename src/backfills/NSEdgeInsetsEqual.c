#include <CoreGraphics/CGBase.h>
#include <objc/objc.h>

/* spec: MacOSX11.3.sdk NSGeometry.h and 10.9 NSLayoutConstraint.h share this layout. */
typedef struct { CGFloat top, left, bottom, right; } NSEdgeInsets;

BOOL NSEdgeInsetsEqual(NSEdgeInsets a, NSEdgeInsets b) {
    return a.top == b.top && a.left == b.left && a.bottom == b.bottom && a.right == b.right;
}
