#ifndef MANGAR_IMAGE_PRIMITIVES_H
#define MANGAR_IMAGE_PRIMITIVES_H
#include <stddef.h>
#include <stdint.h>
uint64_t mangar_pixel_checksum(const uint8_t *bytes, size_t count);
int mangar_validate_rgba(const uint8_t *source, size_t pixels);
/* -1: invalid premultiplied input; 0: empty output; 1: occupied output. */
int mangar_copy_rgba_row(const uint8_t *source, const uint8_t *coverage,
                        uint8_t *destination, size_t pixels);
/* Bounds are x0,y0,x1,y1. Empty input returns 0. */
int mangar_rgba_bounds(const uint8_t *pixels, size_t width, size_t height,
                      size_t row_bytes, int32_t bounds[4]);
#endif
