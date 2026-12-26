// spec: pixels.c -- what one capture of the test window's probe column shows; plain C, so test_pixels.py can check it
//       on any host with pictures it makes itself
#ifndef PANE_PIXELS_H
#define PANE_PIXELS_H
#include <stddef.h>
#include <stdint.h>

// The column is 48 points wide and starts at x = 100 of the embedder's page (pages/embedder.html draws it):
//   y 0..8     eight 6-point blocks: white, then the page's frame number modulo 64 (white = 1, high bit first), black
//   y 10..20   x 0..20: black while the page has an overlay open, white otherwise (drawn in the overlay's own frame)
//   y 40..     x 0..20: the element's marker, red, as tall as the element; x 24..48: the element itself
enum { PANE_COLUMN_WIDTH = 48, PANE_MARKER_X = 10, PANE_BODY_X = 36, PANE_TOP = 40, PANE_MIDDLE_Y = 300 };

// 'G' the guest's page, 'C' its clip view's background, 'B' the element with no guest over it, 'M' an overlay,
// 'R' the marker, 'K' black, 'W' white, '?' anything else
typedef struct {
    int frame;               // 0 to 63, or -1 when the strip is not readable
    int open;                // 1, 0, or -1 when neither black nor white
    int marker_top, marker_bottom;  // first and one past the last red row; -1 when there is none
    int pane_top, pane_bottom;      // the same for guest or clip rows ('G' or 'C')
    char middle;             // the class at PANE_BODY_X, PANE_MIDDLE_Y
} pane_sample;

typedef struct {
    int red, green, blue;    // byte offsets in a 4-byte pixel
} pane_order;

char pane_class(int red, int green, int blue);
// 0 when the picture is too small or too odd to read, otherwise 1. SCALE is pixels per point.
int pane_decode(const uint8_t *pixels, size_t width, size_t height, size_t stride, pane_order order, int scale,
                pane_sample *sample);
#endif
