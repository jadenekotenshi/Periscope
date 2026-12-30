/* test_pixels.c -- the server's pictures, sent through the client's code. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../server/pixels.h"

static int bad = 0, done = 0;
#define OK(c) (done++, (c) ? (void)0 : (void)(bad++, printf("line %d: %s\n", __LINE__, #c)))
#define W 203
#define H 101
#define TALL 400

int main(void)
{
    static uint8_t page[TALL][W][4];
    for (int f = PS_GREY2; f <= PS_GREY8; f++) {
        ps_picture server = {0}, client = {0};
        __block ps_picture *c = &client, *s = &server;
        uint8_t *now = malloc(ps_stride(f, W) * H);
        long scroll = 0;
        srandom(1);
        for (int y = 0; y < TALL; y++) for (int x = 0; x < W; x++) for (int k = 0; k < 3; k++)
            page[y][x][k] = y / 7 % 3 ? 255 : (x * 3 + y * k) & 255;
        ps_size(&server, f, W, H); ps_size(&client, f, W, H);
        for (int step = 0; step < 60; step++) {
            long to = random() % (TALL - H);
            if (step % 3) to = scroll + random() % 31 - 15;
            if (to < 0) to = 0;
            if (to > TALL - H) to = TALL - H;
            for (int i = 0; i < 5; i++) page[random() % TALL][random() % W][1] ^= 128;
            px_convert(page[to][0], W * 4, W, H, to, f, now);
            int d = (int)(to - scroll), moved = d && px_same(&server, now, d) > px_same(&server, now, 0);
            if (step % 3 && d) OK(moved);
            if (moved) ps_shift(&server, d), ps_shift(&client, d);
            __block int fine = 1;
            px_update(&server, now, ^(int x, int y, int w, int h) {
                long n; int a, b, e, g;
                uint8_t *body = px_encode(s, x, y, w, h, &n);
                fine &= ps_rect(c, body, n, &a, &b, &e, &g);
                free(body);
            });
            OK(fine);
            OK(!memcmp(client.px, now, client.stride * H) && !memcmp(server.px, now, server.stride * H));
            OK(px_update(&server, now, ^(int x, int y, int w, int h) { (void)x, (void)y, (void)w, (void)h; }) == 0);
            scroll = to;
        }
        free(now); free(server.px); free(client.px);
    }
    /* black, white and the greys of the display stay flat; the middle is about the middle */
    uint8_t in[16 * 16 * 4], out[64];
    for (int v = 0; v < 4; v++) {
        memset(in, v * 85, sizeof in);
        px_convert(in, 64, 16, 16, 0, PS_GREY2, out);
        int flat = 1;
        for (int i = 0; i < 64; i++) flat &= out[i] == v * 85;
        OK(flat);
    }
    memset(in, 128, sizeof in);
    px_convert(in, 64, 16, 16, 0, PS_GREY2, out);
    int sum = 0;
    for (int i = 0; i < 256; i++) sum += (out[i / 4] >> (6 - i % 4 * 2)) & 3;
    OK(sum > 256 * 1.4 && sum < 256 * 1.6);
    printf("%d checks, %d failed\n", done, bad);
    return bad != 0;
}
