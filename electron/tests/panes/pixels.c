// spec: pixels.h
#include "pixels.h"

// The window's colour space may shift every value, so each class is wide: a channel is high, low or neither.
char pane_class(int red, int green, int blue) {
    int r = red >= 150 ? 1 : red <= 105 ? 0 : -1;
    int g = green >= 150 ? 1 : green <= 105 ? 0 : -1;
    int b = blue >= 150 ? 1 : blue <= 105 ? 0 : -1;
    if (r < 0 || g < 0 || b < 0) return '?';
    static const char names[8] = {'K', 'B', 'G', 'C', 'R', 'M', '?', 'W'};
    return names[r * 4 + g * 2 + b];
}

static char at(const uint8_t *pixels, size_t stride, pane_order order, int scale, int x, int y) {
    const uint8_t *p = pixels + (size_t)(y * scale + scale / 2) * stride + (size_t)(x * scale + scale / 2) * 4;
    return pane_class(p[order.red], p[order.green], p[order.blue]);
}

int pane_decode(const uint8_t *pixels, size_t width, size_t height, size_t stride, pane_order order, int scale,
                pane_sample *sample) {
    if (scale < 1 || width < (size_t)(PANE_COLUMN_WIDTH * scale) || stride < width * 4) return 0;
    int rows = (int)(height / (size_t)scale);
    if (rows <= PANE_MIDDLE_Y) return 0;
    sample->frame = 0;
    for (int block = 0; block < 8; block++) {
        char seen = at(pixels, stride, order, scale, block * 6 + 3, 4);
        int bit = seen == 'W' ? 1 : seen == 'K' ? 0 : -1;
        if (bit < 0 || (block == 0 && !bit) || (block == 7 && bit)) {
            sample->frame = -1;
            break;
        }
        if (block > 0 && block < 7) sample->frame = sample->frame * 2 + bit;
    }
    char open = at(pixels, stride, order, scale, PANE_MARKER_X, 15);
    sample->open = open == 'K' ? 1 : open == 'W' ? 0 : -1;
    sample->marker_top = sample->marker_bottom = sample->pane_top = sample->pane_bottom = -1;
    for (int y = PANE_TOP; y < rows; y++) {
        if (at(pixels, stride, order, scale, PANE_MARKER_X, y) == 'R') {
            if (sample->marker_top < 0) sample->marker_top = y;
            sample->marker_bottom = y + 1;
        }
        char body = at(pixels, stride, order, scale, PANE_BODY_X, y);
        if (body == 'G' || body == 'C') {
            if (sample->pane_top < 0) sample->pane_top = y;
            sample->pane_bottom = y + 1;
        }
    }
    sample->middle = at(pixels, stride, order, scale, PANE_BODY_X, PANE_MIDDLE_Y);
    return 1;
}
