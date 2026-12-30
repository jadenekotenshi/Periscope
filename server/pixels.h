/* pixels.h -- from the page's pixels to a client's, and what differs from what the client has. */
#ifndef PIXELS_H
#define PIXELS_H
#include <stdint.h>
#include <stddef.h>
#include "../core/proto.h"

/* w x h pixels, 4 bytes each (blue, green, red, unused), into out, rows of ps_stride bytes.  oy is
 * the page's row that the first one is: the dither pattern belongs to the page, so that it scrolls. */
void px_convert(const uint8_t *bgrx, size_t rowBytes, int w, int h, long oy, int format, uint8_t *out);

/* How many tiles of now are the same as in was, after was has moved up by rows. */
int px_same(const ps_picture *was, const uint8_t *now, int rows);

/* Copies what differs from now into was, and calls send once for every rectangle of it. */
typedef void (^px_send)(int x, int y, int w, int h);
int px_update(ps_picture *was, const uint8_t *now, px_send send);

/* The body of a PS_RECT for a part of the picture; free() it. */
uint8_t *px_encode(const ps_picture *p, int x, int y, int w, int h, long *length);
#endif
