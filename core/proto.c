/* proto.c -- see proto.h */
#include <stdlib.h>
#include <string.h>
#include "proto.h"

void ps_put2(unsigned char *p, int v) { p[0] = (v >> 8) & 255; p[1] = v & 255; }

void ps_put4(unsigned char *p, long v)
{
    p[0] = (v >> 24) & 255;
    p[1] = (v >> 16) & 255;
    p[2] = (v >> 8) & 255;
    p[3] = v & 255;
}

int ps_get2(const unsigned char *p) { return p[0] << 8 | p[1]; }

long ps_get4(const unsigned char *p)
{
    long v = (long)(p[0] & 127) << 24 | (long)p[1] << 16 | (long)p[2] << 8 | (long)p[3];

    return p[0] & 128 ? v - 2147483647L - 1 : v;
}

void ps_header(unsigned char *p, int type, long length)
{
    p[0] = type;
    p[1] = p[2] = p[3] = 0;
    ps_put4(p + 4, length);
}

/* ---- messages ---- */

void ps_open(ps_stream *s, long most)
{
    s->buf = NULL;
    s->have = s->room = 0;
    s->most = most;
}

void ps_close(ps_stream *s)
{
    if (s->buf) free(s->buf);
    ps_open(s, s->most);
}

unsigned char *ps_space(ps_stream *s, long n)
{
    if (s->room - s->have < n) {
        long room = s->have + n + s->room / 2;
        unsigned char *b = (unsigned char *)(s->buf ? realloc(s->buf, room) : malloc(room));

        if (!b) return NULL;
        s->buf = b;
        s->room = room;
    }
    return s->buf + s->have;
}

void ps_came(ps_stream *s, long n) { s->have += n; }

int ps_next(ps_stream *s, unsigned char **body, long *length)
{
    long n;

    if (s->have < PS_HEADER) return 0;
    n = ps_get4(s->buf + 4);
    if (!s->buf[0] || s->buf[0] > 127 || s->buf[1] || s->buf[2] || s->buf[3] || n < 0 || n > s->most) return -1;
    if (s->have < PS_HEADER + n) return 0;
    *body = s->buf + PS_HEADER;
    *length = n;
    return s->buf[0];
}

void ps_done(ps_stream *s)
{
    long n = PS_HEADER + ps_get4(s->buf + 4);

    s->have -= n;
    /* Only what is left of a read moves, and that is less than one read. */
    if (s->have) memmove(s->buf, s->buf + n, s->have);
}

/* ---- the picture ---- */

long ps_stride(int format, int w)
{
    switch (format) {
    case PS_GREY2:  return (w + 3L) / 4;
    case PS_RGB444: return w * 2L;
    case PS_RGB888: return w * 3L;
    case PS_GREY8:  return w;
    }
    return 0;
}

int ps_size(ps_picture *p, int format, int w, int h)
{
    long stride = ps_stride(format, w);
    unsigned char *px;

    if (!stride || w < 1 || h < 1 || w > PS_MAXSIDE || h > PS_MAXSIDE) return 0;
    /* A row to spare: NXDrawBitmap takes whole rows from wherever it is told to start, also when that
     * is in the middle of one of the last, and the window server drops who sends it too little. */
    px = (unsigned char *)malloc(stride * (h + 1));
    if (!px) return 0;
    memset(px, 255, stride * (h + 1));
    if (p->px) free(p->px);
    p->px = px;
    p->format = format;
    p->w = w;
    p->h = h;
    p->stride = stride;
    return 1;
}

void ps_shift(ps_picture *p, int rows)
{
    if (!p->px || rows >= p->h || -rows >= p->h) return;
    if (rows > 0) memmove(p->px, p->px + rows * p->stride, (p->h - rows) * p->stride);
    else if (rows < 0) memmove(p->px - rows * p->stride, p->px, (p->h + rows) * p->stride);
}

int ps_rect(ps_picture *p, const unsigned char *body, long length, int *x, int *y, int *w, int *h)
{
    const unsigned char *from;
    unsigned char *room = NULL, *to;
    long stride, need;
    int i;

    if (!p->px || length < 9) return 0;
    *x = ps_get2(body);
    *y = ps_get2(body + 2);
    *w = ps_get2(body + 4);
    *h = ps_get2(body + 6);
    if (*x & 7 || !*w || !*h || *x + *w > p->w || *y + *h > p->h) return 0;
    stride = ps_stride(p->format, *w);
    need = stride * *h;
    from = body + 9;
    length -= 9;
    if (body[8] == PS_LZ4) {
        room = (unsigned char *)malloc(need);
        if (!room) return 0;
        if (ps_unlz4(from, length, room, need) != need) {
            free(room);
            return 0;
        }
        from = room;
    } else if (body[8] != PS_RAW || length != need) return 0;
    to = p->px + *y * p->stride + ps_stride(p->format, *x);
    for (i = 0; i < *h; i++, to += p->stride, from += stride) memcpy(to, from, stride);
    if (room) free(room);
    return 1;
}

long ps_unlz4(const unsigned char *in, long n, unsigned char *out, long room)
{
    const unsigned char *end = in + n;
    unsigned char *o = out, *last = out + room;
    const unsigned char *m;
    long len, back;
    int token, c;

    while (in < end) {
        token = *in++;
        len = token >> 4;
        if (len == 15) do {
            if (in >= end) return -1;
            c = *in++;
            len += c;
        } while (c == 255);
        if (len > end - in || len > last - o) return -1;
        memcpy(o, in, len);
        o += len;
        in += len;
        if (in == end) return o - out;          /* the last sequence has no match */
        if (end - in < 2) return -1;
        back = in[0] | in[1] << 8;
        in += 2;
        if (!back || back > o - out) return -1;
        len = token & 15;
        if (len == 15) do {
            if (in >= end) return -1;
            c = *in++;
            len += c;
        } while (c == 255);
        len += 4;
        if (len > last - o) return -1;
        m = o - back;
        if (back == 1) memset(o, *m, len), o += len;
        else if (back >= len) memcpy(o, m, len), o += len;
        else while (len--) *o++ = *m++;
    }
    return -1;
}
