/* pixels.c -- see pixels.h */
#include <compression.h>
#include <stdlib.h>
#include <string.h>
#include "pixels.h"

#define TW 64           /* a tile; a multiple of 8, so that it starts on a byte in every format */
#define TH 16

static const uint8_t bayer[4][4] = { { 0, 8, 2, 10 }, { 12, 4, 14, 6 }, { 3, 11, 1, 9 }, { 15, 7, 13, 5 } };

/* v (0..255) as one of 0..top, dithered; the exact levels stay flat */
static inline int level(int v, int top, int threshold)
{
    int n = v * top;
    int q = n / 255, r = n % 255;
    return q + (r * 16 > 255 * threshold + 127);
}

void px_convert(const uint8_t *in, size_t rowBytes, int w, int h, long oy, int format, uint8_t *out)
{
    long stride = ps_stride(format, w);

    for (int y = 0; y < h; y++, in += rowBytes, out += stride) {
        const uint8_t *p = in, *t = bayer[(oy + y) & 3];
        uint8_t *o = out;
        switch (format) {
        case PS_RGB888:
            for (int x = 0; x < w; x++, p += 4) *o++ = p[2], *o++ = p[1], *o++ = p[0];
            break;
        case PS_RGB444:
            for (int x = 0; x < w; x++, p += 4) {
                int d = t[x & 3];
                *o++ = level(p[2], 15, d) << 4 | level(p[1], 15, d);
                *o++ = level(p[0], 15, d) << 4 | 15;
            }
            break;
        case PS_GREY8:
            for (int x = 0; x < w; x++, p += 4) *o++ = (p[2] * 77 + p[1] * 151 + p[0] * 28 + 128) >> 8;
            break;
        case PS_GREY2:
            memset(out, 255, stride);           /* the bits after the last pixel */
            for (int x = 0; x < w; x++, p += 4) {
                int g = level((p[2] * 77 + p[1] * 151 + p[0] * 28 + 128) >> 8, 3, t[x & 3]);
                int s = 6 - (x & 3) * 2;
                out[x >> 2] = (out[x >> 2] & ~(3 << s)) | g << s;
            }
            break;
        }
    }
}

static int same(const uint8_t *a, const uint8_t *b, long stride, long n, int rows)
{
    for (; rows--; a += stride, b += stride) if (memcmp(a, b, n)) return 0;
    return 1;
}

int px_same(const ps_picture *was, const uint8_t *now, int rows)
{
    int count = 0;

    for (int y = 0; y < was->h; y += TH) {
        int h = was->h - y < TH ? was->h - y : TH;
        if (y + rows < 0 || y + rows + h > was->h) continue;
        for (int x = 0; x < was->w; x += TW) {
            long at = ps_stride(was->format, x);
            long n = ps_stride(was->format, was->w - x < TW ? was->w - x : TW);
            count += same(was->px + (y + rows) * was->stride + at, now + y * was->stride + at, was->stride, n, h);
        }
    }
    return count;
}

int px_update(ps_picture *was, const uint8_t *now, px_send send)
{
    int sent = 0;

    for (int y = 0; y < was->h; y += TH) {
        int h = was->h - y < TH ? was->h - y : TH, start = -1;
        for (int x = 0; ; x += TW) {
            int differs = 0;
            if (x < was->w) {
                long at = y * was->stride + ps_stride(was->format, x);
                differs = !same(was->px + at, now + at, was->stride,
                                ps_stride(was->format, was->w - x < TW ? was->w - x : TW), h);
            }
            if (differs && start < 0) start = x;
            if (!differs && start >= 0) {
                int end = x < was->w ? x : was->w, top = y, bottom = y + h;
                long at = ps_stride(was->format, start), n = ps_stride(was->format, end - start);
                /* leave out the rows above and below that are the same */
                while (!memcmp(was->px + top * was->stride + at, now + top * was->stride + at, n)) top++;
                while (!memcmp(was->px + (bottom - 1) * was->stride + at, now + (bottom - 1) * was->stride + at, n)) bottom--;
                for (int r = top; r < bottom; r++) memcpy(was->px + r * was->stride + at, now + r * was->stride + at, n);
                send(start, top, end - start, bottom - top);
                sent++;
                start = -1;
            }
            if (x >= was->w) break;
        }
    }
    return sent;
}

uint8_t *px_encode(const ps_picture *p, int x, int y, int w, int h, long *length)
{
    long stride = ps_stride(p->format, w), n = stride * h;
    uint8_t *raw = malloc(n), *body = malloc(9 + n);

    for (int r = 0; r < h; r++) memcpy(raw + r * stride, p->px + (y + r) * p->stride + ps_stride(p->format, x), stride);
    ps_put2(body, x);
    ps_put2(body + 2, y);
    ps_put2(body + 4, w);
    ps_put2(body + 6, h);
    size_t packed = compression_encode_buffer(body + 9, n, raw, n, NULL, COMPRESSION_LZ4_RAW);
    if (packed && packed < (size_t)n) {
        body[8] = PS_LZ4;
        *length = 9 + (long)packed;
    } else {
        body[8] = PS_RAW;
        memcpy(body + 9, raw, n);
        *length = 9 + n;
    }
    free(raw);
    return body;
}
