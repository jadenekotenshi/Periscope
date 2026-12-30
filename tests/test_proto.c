/* test_proto.c -- tests of core/proto.c; they also run on the NeXT. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../core/proto.h"

static int bad = 0, done = 0;
#define OK(c) (done++, (c) ? 0 : (bad++, printf("line %d: %s\n", __LINE__, #c)))

int main()
{
    unsigned char b[64], out[64], *body, *p;
    long n;
    int i, x, y, w, h;
    ps_stream s;
    ps_picture pic;
    /* "abcd" "abcdabcdabcd" by overlap, then "xyz12" */
    static unsigned char lz[] = { 0x48, 'a', 'b', 'c', 'd', 4, 0, 0x50, 'x', 'y', 'z', '1', '2' };
    static unsigned char run[] = { 0x1f, 7, 1, 0, 10, 0x50, 1, 2, 3, 4, 5 };

    ps_put4(b, -2L); OK(ps_get4(b) == -2);
    ps_put4(b, -2147483647L - 1); OK(ps_get4(b) == -2147483647L - 1);
    ps_put4(b, 0x12345678L); OK(ps_get4(b) == 0x12345678L && b[0] == 0x12 && b[3] == 0x78);
    ps_put2(b, 0xfffe); OK(ps_get2(b) == 0xfffe);

    ps_open(&s, 100);
    ps_header(b, PS_TITLE, 3L); memcpy(b + 8, "abc", 3);
    ps_header(b + 11, PS_FRAME, 0L);
    for (i = 0; i < 19; i++) {                  /* a byte at a time */
        p = ps_space(&s, 1L); *p = b[i]; ps_came(&s, 1L);
        if (i < 10) OK(ps_next(&s, &body, &n) == 0);
        if (i == 10) { OK(ps_next(&s, &body, &n) == PS_TITLE && n == 3 && !memcmp(body, "abc", 3)); ps_done(&s); }
    }
    OK(ps_next(&s, &body, &n) == PS_FRAME && n == 0); ps_done(&s);
    OK(s.have == 0);
    ps_header(b, PS_TITLE, 101L); memcpy(ps_space(&s, 8L), b, 8); ps_came(&s, 8L);
    OK(ps_next(&s, &body, &n) == -1);
    ps_close(&s);
    memcpy(ps_space(&s, 8L), "GET / HT", 8); ps_came(&s, 8L);
    OK(ps_next(&s, &body, &n) == -1);
    ps_close(&s);

    OK(ps_unlz4(lz, (long)sizeof lz, out, 64L) == 21 && !memcmp(out, "abcdabcdabcdabcdxyz12", 21));
    OK(ps_unlz4(lz, (long)sizeof lz, out, 21L) == 21);
    OK(ps_unlz4(lz, (long)sizeof lz, out, 20L) == -1);
    for (i = 0; i < (int)sizeof lz; i++) if (i != 5) ps_unlz4(lz, (long)i, out, 64L);
    OK(ps_unlz4(run, (long)sizeof run, out, 64L) == 35 && out[29] == 7 && out[30] == 1);
    lz[5] = 5; OK(ps_unlz4(lz, (long)sizeof lz, out, 64L) == -1);   /* before the start */
    lz[5] = 0; OK(ps_unlz4(lz, (long)sizeof lz, out, 64L) == -1);

    memset(&pic, 0, sizeof pic);
    OK(!ps_size(&pic, 9, 10, 10) && !ps_size(&pic, PS_GREY2, 0, 10) && !ps_size(&pic, PS_GREY2, 10, 4000));
    OK(ps_size(&pic, PS_GREY2, 18, 4) && pic.stride == 5 && pic.px[19] == 255);
    ps_put2(b, 8); ps_put2(b + 2, 1); ps_put2(b + 4, 10); ps_put2(b + 6, 2); b[8] = PS_RAW;
    for (i = 0; i < 6; i++) b[9 + i] = i;
    OK(ps_rect(&pic, b, 15L, &x, &y, &w, &h) && x == 8 && y == 1 && w == 10 && h == 2);
    OK(pic.px[6] == 255 && pic.px[7] == 0 && pic.px[9] == 2 && pic.px[12] == 3 && pic.px[14] == 5 && pic.px[15] == 255);
    OK(!ps_rect(&pic, b, 14L, &x, &y, &w, &h));
    ps_put2(b + 4, 11); OK(!ps_rect(&pic, b, 15L, &x, &y, &w, &h));
    ps_put2(b + 4, 10); ps_put2(b, 4); OK(!ps_rect(&pic, b, 15L, &x, &y, &w, &h));
    ps_shift(&pic, 1); OK(pic.px[2] == 0 && pic.px[9] == 5 && pic.px[15] == 255);
    ps_shift(&pic, -2); OK(pic.px[12] == 0 && pic.px[19] == 5);
    ps_shift(&pic, 4); ps_shift(&pic, -4); OK(pic.px[19] == 5);
    free(pic.px);
    printf("%d checks, %d failed\n", done, bad);
    return bad != 0;
}
