/*
 * proto.h -- what the client and the server say to each other, and the client's copy of the page.
 *
 * Plain C that NeXT's cc of 1994 takes; no alignment or byte order is assumed.
 *
 * Every message is an 8-byte header and a body:  type (1), three zero bytes, length of the body (4).
 * All numbers are big-endian.  Text is in the character set the client asked for in PS_HELLO and runs
 * to the end of the message, or is preceded by its length (2) where said so.
 */
#ifndef PROTO_H
#define PROTO_H

#define PS_VERSION   1
#define PS_PORT      7333
#define PS_HEADER    8
#define PS_MAXBODY   (17 * 1024 * 1024)     /* anything longer is an error, not a message */
#define PS_MAXCLIENT (256 * 1024)           /* the same, for what a client sends */
#define PS_MAXSIDE   2048                   /* largest width and height of the page's view */

/* ---- from the client ---- */
#define PS_HELLO     1  /* version (2), pixels (2), width (2), height (2), character set (1) */
#define PS_RESIZE    2  /* width (2), height (2) */
#define PS_GO        3  /* one of PS_TO_... (1), the address if it is PS_TO_URL */
#define PS_POINTER   4  /* PS_MOVE... (1), clicks (1), modifiers (1), 0 (1), x (2), y (2) */
#define PS_KEY       5  /* modifiers (1), 0 = character, 1 = PS_K_... (1), which (1) */
#define PS_SCROLL    6  /* x (4), y (4): where the top left corner of the view goes on the page */
#define PS_ACK       7  /* number of the frame that is now on the screen (4) */
#define PS_CHOOSE    8  /* which menu (4), item (2), 0xffff for none: answers PS_MENU */
#define PS_ANSWER    9  /* which question (4), 1 for OK (1): answers PS_ASK */
#define PS_EDIT      10 /* one of PS_E_... (1) */
#define PS_PASTE     11 /* text */

#define PS_TO_URL     0
#define PS_TO_BACK    1
#define PS_TO_FORWARD 2
#define PS_TO_RELOAD  3
#define PS_TO_STOP    4

#define PS_MOVE 0
#define PS_DOWN 1
#define PS_UP   2
#define PS_DRAG 3

#define PS_SHIFT   1
#define PS_CONTROL 2
#define PS_ALT     4

#define PS_K_LEFT   1
#define PS_K_RIGHT  2
#define PS_K_UP     3
#define PS_K_DOWN   4
#define PS_K_PGUP   5
#define PS_K_PGDN   6
#define PS_K_HOME   7
#define PS_K_END    8
#define PS_K_DELETE 9   /* forward; the ordinary one is character 0x7f */

#define PS_E_COPY 0     /* answered with PS_COPIED */
#define PS_E_CUT  1     /* the same */
#define PS_E_ALL  2

/* ---- from the server ---- */
#define PS_WELCOME   65 /* version (2) */
#define PS_SIZE      66 /* width (2), height (2): the picture starts again, white */
#define PS_SHIFT_UP  67 /* rows (2), signed: row y becomes what row y + rows was; others stay */
#define PS_RECT      68 /* x, y, w, h (2 each), PS_RAW or PS_LZ4 (1), the pixels; x is a multiple of 8 */
#define PS_FRAME     69 /* number (4): the picture is complete; show it and answer PS_ACK */
#define PS_TITLE     70 /* text */
#define PS_URL       71 /* text */
#define PS_STATE     72 /* percent loaded, 100 when idle (1), can go back (1), can go forward (1) */
#define PS_EXTENT    73 /* width and height of the page, x and y of the view on it (4 each) */
#define PS_CURSOR    74 /* PS_C_... (1) */
#define PS_STATUS    75 /* text: the link under the pointer, or what went wrong */
#define PS_MENU      76 /* which (4), x, y, w, h (2 each), selected (2), then for each item enabled (1),
                           length (2), text */
#define PS_ASK       77 /* which (4), 1 if it can be cancelled (1), text */
#define PS_COPIED    78 /* text */

#define PS_C_ARROW 0
#define PS_C_HAND  1
#define PS_C_TEXT  2

#define PS_RAW 0
#define PS_LZ4 1        /* one LZ4 block, without a frame around it */

/* pixels, rows starting on a byte */
#define PS_GREY2  1     /* 2 bits, leftmost in the highest bits, 3 is white */
#define PS_RGB444 2     /* 2 bytes: red and green, blue and 15 */
#define PS_RGB888 3     /* 3 bytes: red, green, blue */
#define PS_GREY8  4     /* 1 byte, 255 is white */

#define PS_UTF8     0
#define PS_NEXTSTEP 1

/* ---- numbers ---- */
void ps_put2(unsigned char *p, int v);
void ps_put4(unsigned char *p, long v);
int  ps_get2(const unsigned char *p);           /* 0 to 65535 */
long ps_get4(const unsigned char *p);           /* signed */
void ps_header(unsigned char *p, int type, long length);

/* ---- messages out of a stream ---- */
typedef struct {
    unsigned char *buf;
    long have, room, most;      /* most: longest body accepted */
} ps_stream;

void ps_open(ps_stream *s, long most);
void ps_close(ps_stream *s);
/* Room for at least n more bytes, to be read into; then say how many came with ps_came. */
unsigned char *ps_space(ps_stream *s, long n);
void ps_came(ps_stream *s, long n);
/* The next whole message: its type, 0 if it is not all there yet, -1 if this is not our protocol.
 * The body stays valid until ps_done, which must follow before the next one. */
int  ps_next(ps_stream *s, unsigned char **body, long *length);
void ps_done(ps_stream *s);

/* ---- the picture ---- */
typedef struct {
    int format, w, h;
    long stride;
    unsigned char *px;
} ps_picture;

long ps_stride(int format, int w);              /* bytes in a row, 0 for an unknown format */
int  ps_size(ps_picture *p, int format, int w, int h);  /* 0 if refused; white */
void ps_shift(ps_picture *p, int rows);
/* Body of a PS_RECT into the picture; 0, with the picture unharmed outside the rectangle, if bad. */
int  ps_rect(ps_picture *p, const unsigned char *body, long length, int *x, int *y, int *w, int *h);

/* Returns the number of bytes written, or -1 if the input is bad or needs more than room. */
long ps_unlz4(const unsigned char *in, long n, unsigned char *out, long room);

#endif
