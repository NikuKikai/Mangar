#include "MangarImagePrimitives.h"
#include <string.h>

int mangar_validate_rgba(const uint8_t *source, size_t pixels) {
    for (size_t i = 0; i < pixels; ++i) {
        const uint8_t *s = source + i * 4;
        if (s[0] > s[3] || s[1] > s[3] || s[2] > s[3]) return 0;
    }
    return 1;
}

uint64_t mangar_pixel_checksum(const uint8_t *bytes, size_t count) {
    uint64_t value = UINT64_C(0xcbf29ce484222325);
    for (size_t i = 0; i < count; ++i)
        value = (value ^ bytes[i]) * UINT64_C(0x100000001b3);
    return value;
}

int mangar_copy_rgba_row(const uint8_t *source, const uint8_t *coverage,
                        uint8_t *destination, size_t pixels) {
    int occupied = 0;
    if (!coverage) {
        for (size_t i = 0; i < pixels; ++i) {
            const uint8_t *s = source + i * 4;
            if (s[0] > s[3] || s[1] > s[3] || s[2] > s[3]) return -1;
            occupied |= s[3] != 0;
        }
        memcpy(destination, source, pixels * 4);
    } else {
        for (size_t i = 0; i < pixels; ++i) {
            const uint8_t *s = source + i * 4;
            uint8_t *d = destination + i * 4;
            if (s[0] > s[3] || s[1] > s[3] || s[2] > s[3]) return -1;
            const unsigned m = coverage[i];
            for (size_t c = 0; c < 4; ++c) d[c] = (uint8_t)((s[c] * m + 127) / 255);
            occupied |= d[3] != 0;
        }
    }
    return occupied;
}

int mangar_rgba_bounds(const uint8_t *pixels, size_t width, size_t height,
                      size_t row_bytes, int32_t bounds[4]) {
    int32_t x0 = (int32_t)width, y0 = (int32_t)height, x1 = 0, y1 = 0;
    for (size_t y = 0; y < height; ++y) {
        const uint8_t *row = pixels + y * row_bytes;
        for (size_t x = 0; x < width; ++x) {
            if (row[x * 4 + 3]) {
                if ((int32_t)x < x0) x0 = (int32_t)x;
                if ((int32_t)y < y0) y0 = (int32_t)y;
                if ((int32_t)x + 1 > x1) x1 = (int32_t)x + 1;
                if ((int32_t)y + 1 > y1) y1 = (int32_t)y + 1;
            }
        }
    }
    bounds[0] = x0; bounds[1] = y0; bounds[2] = x1; bounds[3] = y1;
    return x0 < x1 && y0 < y1;
}
