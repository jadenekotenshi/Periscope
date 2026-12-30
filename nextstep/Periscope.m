/*
 * Periscope.m -- a web browser for NeXTSTEP 3.3 whose pages are drawn by WebKit on another machine.
 *
 * The window, its scrollers and menus are the Application Kit's; the page in it is a picture that
 * the server (../server) keeps up to date over a connection, and that gets the mouse and the keys.
 * The same program runs on OPENSTEP 4.2.
 */
#import <appkit/appkit.h>
#import <dpsclient/psops.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <libc.h>
#include <sys/time.h>
#include "../core/proto.h"
#include "link.h"

#define VERSION   "0.1"
#define APPNAME   "Periscope"
#define LINE      40            /* a click on a scroller's arrow, in pixels */
#define BAR       34            /* height of the row with the buttons */
#define FOOT      20            /* and of the one with the status */
#define ROWS      18            /* items of a menu shown at once */
#define ROW       18            /* height of one */
#define READ      32768

static double seconds(void)
{
    struct timeval tv;

    gettimeofday(&tv, NULL);
    return tv.tv_sec + tv.tv_usec / 1000000.0;
}

static char *text_of(const unsigned char *p, long n)    /* free() it */
{
    char *s = (char *)malloc(n + 1);

    memcpy(s, (char *)p, n);
    s[n] = '\0';
    return s;
}

/* ---- the menu of a page's pop-up button ----
 * PopUpList needs the mouse to be down when it opens; ours opens when the server says so, which can
 * be after a quick click is over.  It works both ways: press, drag and release, or two clicks. */

@interface Choices : View
{
    char **items;
    BOOL *enabled;
    int count, first, shown, lit;
    id font;
}
- setItems:(char **)texts enabled:(BOOL *)on count:(int)n lit:(int)i font:aFont;
- (int)runAt:(NXPoint *)top width:(float)width;         /* on the screen; the item, or -1 */
@end

@implementation Choices
- setItems:(char **)texts enabled:(BOOL *)on count:(int)n lit:(int)i font:aFont
{
    items = texts;
    enabled = on;
    count = n;
    lit = i;
    shown = n < ROWS ? n : ROWS;
    first = lit >= shown ? lit - shown / 2 : 0;
    if (first > n - shown) first = n - shown;
    font = aFont;
    return self;
}

- drawSelf:(const NXRect *)rects :(int)n
{
    NXRect r;
    int i;

    for (i = 0; i < shown; i++) {
        NXSetRect(&r, 0.0, bounds.size.height - 1 - (i + 1) * ROW, bounds.size.width, ROW);
        PSsetgray(first + i == lit && enabled[lit] ? NX_WHITE : NX_LTGRAY);
        NXRectFill(&r);
        PSsetgray(enabled[first + i] ? NX_BLACK : NX_DKGRAY);
        [font set];
        PSmoveto(6.0, r.origin.y + 5);
        PSshow(items[first + i]);
        if ((i == 0 && first > 0) || (i == shown - 1 && first + shown < count)) {
            PSmoveto(bounds.size.width - 16, r.origin.y + 5);
            PSshow("...");
        }
    }
    PSsetgray(NX_BLACK);
    NXFrameRect(&bounds);
    return self;
}

- (int)runAt:(NXPoint *)top width:(float)width
{
    NXRect box;
    NXSize screen;
    NXPoint p;
    NXEvent *e;
    id panel, from;
    int i, old, at = -1, clicked = 0;
    float w;
    BOOL moved = NO;

    for (i = 0; i < count; i++) {
        w = [font getWidthOf:items[i]] + 30;
        if (w > width) width = w;
    }
    [NXApp getScreenSize:&screen];
    if (width > screen.width / 2) width = screen.width / 2;
    NXSetRect(&box, top->x, top->y - shown * ROW - 2, width, shown * ROW + 2);
    if (box.origin.x + width > screen.width) box.origin.x = screen.width - width;
    if (box.origin.y < 0) box.origin.y = 0;
    panel = [[Panel alloc] initContent:&box style:NX_PLAINSTYLE backing:NX_BUFFERED buttonMask:0 defer:NO];
    [panel setFloatingPanel:YES];
    [panel addToEventMask:NX_MOUSEMOVEDMASK | NX_MOUSEDRAGGEDMASK];
    [[panel contentView] addSubview:self];
    [self sizeTo:width :box.size.height];
    [panel display];
    [panel orderFront:nil];
    NXPing();
    for (;;) {
        e = [NXApp getNextEvent:NX_LMOUSEDOWNMASK | NX_LMOUSEUPMASK | NX_MOUSEDRAGGEDMASK | NX_MOUSEMOVEDMASK |
             NX_KEYDOWNMASK waitFor:0.15 threshold:NX_MODALRESPTHRESHOLD];
        if (e && e->type == NX_KEYDOWN) {
            if (e->data.key.charCode == 27) { at = -1; break; }
            if (e->data.key.charCode == '\r' || e->data.key.charCode == 3) { at = lit; break; }
            continue;
        }
        [panel getMouseLocation:&p];
        if (e) {                                /* where it was then, not where it is now */
            p = e->location;
            from = [NXApp findWindow:e->window];
            if (from && from != panel) {
                [from convertBaseToScreen:&p];
                [panel convertScreenToBase:&p];
            }
        }
        at = -1;
        if (p.x >= 0 && p.x < width) {
            i = (int)((box.size.height - 1 - p.y) / ROW);
            if (p.y >= 0 && p.y < box.size.height && i >= 0 && i < shown) at = first + i;
            if (!e) {                           /* resting on the end of a longer list */
                old = first;
                if (at == first && first > 0) first--;
                else if (at == first + shown - 1 && first + shown < count) first++;
                if (first != old) {
                    at += first - old;
                    lit = at;
                    [self display];
                }
            }
        }
        if (!e) continue;
        if (at >= 0 && at != lit) {
            moved = YES;
            lit = at;
            [self display];
        }
        if (e->type == NX_LMOUSEDOWN) {
            if (at < 0) break;
            clicked = 1;
        }
        /* The release of the click that opened the menu does not choose. */
        if (e->type == NX_LMOUSEUP && (clicked || moved)) break;
    }
    if (at >= 0 && !enabled[at]) at = -1;
    [self removeFromSuperview];
    [panel orderOut:nil];
    [panel free];
    NXPing();
    return at;
}
@end

/* ---- the page ---- */

@interface PageView : View
{
    id owner;
    ps_picture pic;
    int cursor;
    id hand;
    NXPoint last;               /* where the mouse was last sent */
}
- setOwner:anObject;
- (ps_picture *)picture;
- setCursor:(int)which;
- part:(int)x :(int)y :(int)w :(int)h;  /* draws it; focus is on the view */
- shift:(int)rows;                      /* the same */
- blank;                                /* no connection */
@end

@interface Browser : Object
{
    id window, page, address, status, back, forward, reload, vert, horiz;
    id serverPanel, serverField;
    int fd;
    ps_stream in;
    int format;
    long width, height, x, y;           /* of the page, and of the view on it */
    long wantX, wantY;                  /* where the user has scrolled to */
    BOOL asked, wanted;                 /* the server is at it; and it is to go somewhere else after */
    double when;                        /* it was asked */
    int percent;
    char *link, *problem;               /* what the status says */
    unsigned char *menu, *question;     /* bodies of messages to be dealt with after reading */
    long nmenu, nquestion;
    BOOL button;                        /* down */
    NXPoint pressed;
}
- connect:sender;
- disconnect:(const char *)why;
- receive;
- go:sender;
- (BOOL)connected;
- (const char *)problem;
- send:(int)type :(const unsigned char *)body :(int)n;
- sendText:(int)type :(const char *)s :(int)n;
- pointer:(int)what :(NXEvent *)e :(NXPoint *)p;
- key:(NXEvent *)e;
- scrollTo:(long)nx :(long)ny;
- (BOOL)take:(int)type :(unsigned char *)b :(long)n;
- sendPointer:(int)what :(int)flags :(int)clicks :(NXPoint *)p;
- showStatus;
- showScrollers;
@end

@implementation PageView
- setOwner:anObject { owner = anObject; return self; }
- (ps_picture *)picture { return &pic; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isOpaque { return YES; }

- part:(int)x :(int)y :(int)w :(int)h
{
    static const struct { int bps, spp, bpp; NXColorSpace space; } kinds[] = {
        { 0, 0, 0, NX_OneIsWhiteColorSpace }, { 2, 1, 2, NX_OneIsWhiteColorSpace },
        { 4, 3, 16, NX_RGBColorSpace }, { 8, 3, 24, NX_RGBColorSpace }, { 8, 1, 8, NX_OneIsWhiteColorSpace } };
    const unsigned char *planes[5];
    NXRect r;
    int f = pic.format;

    if (!pic.px) return self;
    w += x & 7;
    x &= ~7;
    if (x < 0 || y < 0) return self;
    if (x + w > pic.w) w = pic.w - x;
    if (y + h > pic.h) h = pic.h - y;
    if (w <= 0 || h <= 0) return self;
    planes[0] = pic.px + y * pic.stride + ps_stride(f, x);
    planes[1] = planes[2] = planes[3] = planes[4] = NULL;
    NXSetRect(&r, x, bounds.size.height - y - h, w, h);
    NXDrawBitmap(&r, w, h, kinds[f].bps, kinds[f].spp, kinds[f].bpp, (int)pic.stride, NO, NO, kinds[f].space, planes);
    return self;
}

- shift:(int)rows
{
    NXRect from;
    NXPoint to;
    int n = pic.h - (rows < 0 ? -rows : rows);
    float bottom = bounds.size.height - pic.h;

    if (n <= 0) return self;
    ps_shift(&pic, rows);
    if (bottom < 0) {                   /* part of the picture is not in the view, nor in the window */
        [self part:0 :0 :pic.w :pic.h];
        return self;
    }
    NXSetRect(&from, 0.0, rows > 0 ? bottom : bottom - rows, pic.w, n);
    to.x = 0;
    to.y = from.origin.y + rows;
    NXCopyBits(NXNullObject, &from, &to);
    return self;
}

- drawSelf:(const NXRect *)rects :(int)n
{
    NXRect r;
    int i, top;
    const char *s;
    id font;

    PSsetgray(NX_WHITE);
    NXRectFill(&rects[0]);
    if (pic.px && [owner connected]) {
        for (i = n > 1 ? 1 : 0; i < (n > 1 ? n : 1); i++) {
            r = rects[i];
            NXIntegralRect(&r);
            top = (int)(bounds.size.height - r.origin.y - r.size.height);
            [self part:(int)r.origin.x :top :(int)r.size.width :(int)r.size.height];
        }
    } else if ((s = [owner problem])) {
        font = [Font newFont:"Helvetica" size:14.0 style:0 matrix:NX_IDENTITYMATRIX];
        [font set];
        PSsetgray(NX_DKGRAY);
        PSmoveto(floor((bounds.size.width - [font getWidthOf:s]) / 2), floor(bounds.size.height / 2));
        PSshow(s);
    }
    return self;
}

- blank { return [self display]; }

- setCursor:(int)which
{
    if (which == cursor) return self;
    cursor = which;
    [window invalidateCursorRectsForView:self];
    return self;
}

- makeHand
{
    /* x is black, o white */
    static const char *rows[16] = {
        "     xx         ", "    xoox        ", "    xoox        ", "    xoox        ",
        "    xooxxx      ", "    xooxooxxx   ", " xx xooxooxooxx ", "xooxxooxooxoxoox",
        "xoooxoooooooooox", " xoooooooooooox ", "  xooooooooooox ", "  xooooooooooox ",
        "   xoooooooox   ", "   xooooooooox  ", "    xoooooooox  ", "    xxxxxxxxxx  " };
    static unsigned char gray[64], alpha[64];
    unsigned char *planes[5];
    id rep, image;
    NXPoint spot;
    int i, j;

    for (i = 0; i < 16; i++) for (j = 0; j < 16; j++) if (rows[i][j] != ' ') {
        alpha[i * 4 + j / 4] |= 3 << (6 - j % 4 * 2);
        if (rows[i][j] == 'o') gray[i * 4 + j / 4] |= 3 << (6 - j % 4 * 2);
    }
    planes[0] = gray;
    planes[1] = alpha;
    planes[2] = planes[3] = planes[4] = NULL;
    rep = [[NXBitmapImageRep alloc] initDataPlanes:planes pixelsWide:16 pixelsHigh:16 bitsPerSample:2
        samplesPerPixel:2 hasAlpha:YES isPlanar:YES colorSpace:NX_OneIsWhiteColorSpace bytesPerRow:4 bitsPerPixel:2];
    image = [[NXImage alloc] init];
    [image useRepresentation:rep];
    hand = [[NXCursor alloc] initFromImage:image];
    spot.x = 5;
    spot.y = 0;
    [hand setHotSpot:&spot];
    return self;
}

- resetCursorRects
{
    NXRect r;

    if (!hand) [self makeHand];
    if ([self getVisibleRect:&r] && cursor)
        [self addCursorRect:&r cursor:cursor == PS_C_HAND ? hand : NXIBeam];
    return self;
}

- (NXPoint *)place:(NXEvent *)e
{
    static NXPoint p;

    p = e->location;
    [self convertPoint:&p fromView:nil];
    p.y = bounds.size.height - 1 - p.y;
    if (p.x < 0) p.x = 0;
    if (p.y < 0) p.y = 0;
    if (p.x > bounds.size.width - 1) p.x = bounds.size.width - 1;
    if (p.y > bounds.size.height - 1) p.y = bounds.size.height - 1;
    return &p;
}

/* Only the last of the moves that are waiting matters. */
- moved:(NXEvent *)e as:(int)what
{
    NXEvent next, *p;
    NXPoint at;

    while ((p = [NXApp peekNextEvent:NX_ALLEVENTS into:&next waitFor:0.0 threshold:NX_BASETHRESHOLD]) && p->type == e->type)
        e = [NXApp getNextEvent:NX_EVENTCODEMASK(p->type)];
    at = *[self place:e];
    if (at.x == last.x && at.y == last.y) return self;
    last = at;
    [owner pointer:what :e :&at];
    return self;
}

- mouseMoved:(NXEvent *)e
{
    NXPoint p = e->location;

    [self convertPoint:&p fromView:nil];
    if ([self mouse:&p inRect:&bounds]) [self moved:e as:PS_MOVE];
    return self;
}

- mouseDown:(NXEvent *)e
{
    [window makeFirstResponder:self];
    [owner pointer:PS_DOWN :e :[self place:e]];
    return self;
}

- mouseDragged:(NXEvent *)e { return [self moved:e as:PS_DRAG]; }
- mouseUp:(NXEvent *)e { [owner pointer:PS_UP :e :[self place:e]]; return self; }
- keyDown:(NXEvent *)e { [owner key:e]; return self; }

- edit:(int)what
{
    unsigned char b[1];

    b[0] = what;
    [owner send:PS_EDIT :b :1];
    return self;
}
- copy:sender { return [self edit:PS_E_COPY]; }
- cut:sender { return [self edit:PS_E_CUT]; }
- selectAll:sender { return [self edit:PS_E_ALL]; }

- paste:sender
{
    id pb = [Pasteboard new];
    const char *types[1];
    char *data = NULL;
    int n = 0;

    types[0] = NXAsciiPboardType;
    if (![pb findAvailableTypeFrom:types num:1] || ![pb readType:NXAsciiPboardType data:&data length:&n] || !data) {
        NXBeep();
        return self;
    }
    if (n > PS_MAXCLIENT / 2) NXBeep();
    else [owner sendText:PS_PASTE :data :n];
    [pb deallocatePasteboardData:data length:n];
    return self;
}
@end

/* ---- the window, and what the server says ---- */

static void readable(int fd, void *browser) { [(id)browser receive]; }

@implementation Browser

- button:(const char *)title at:(float)bx width:(float)w action:(SEL)action
{
    NXRect r;
    id b;

    NXSetRect(&r, bx, 0.0, w, 24.0);
    b = [[Button alloc] initFrame:&r title:title tag:0 target:self action:action key:0 enabled:YES];
    return b;
}

- menus
{
    id main = [[Menu alloc] initTitle:APPNAME], sub;

    sub = [[Menu alloc] initTitle:"Info"];
    [[sub addItem:"Info Panel..." action:@selector(info:) keyEquivalent:0] setTarget:self];
    [[sub addItem:"Server..." action:@selector(chooseServer:) keyEquivalent:0] setTarget:self];
    [main setSubmenu:sub forItem:[main addItem:"Info" action:0 keyEquivalent:0]];
    sub = [[Menu alloc] initTitle:"Page"];
    [[sub addItem:"Open Location" action:@selector(openLocation:) keyEquivalent:'l'] setTarget:self];
    [[sub addItem:"Back" action:@selector(goBack:) keyEquivalent:'['] setTarget:self];
    [[sub addItem:"Forward" action:@selector(goForward:) keyEquivalent:']'] setTarget:self];
    [[sub addItem:"Reload" action:@selector(goAgain:) keyEquivalent:'r'] setTarget:self];
    [[sub addItem:"Stop" action:@selector(stop:) keyEquivalent:'.'] setTarget:self];
    [main setSubmenu:sub forItem:[main addItem:"Page" action:0 keyEquivalent:0]];
    sub = [[Menu alloc] initTitle:"Edit"];
    [sub addItem:"Cut" action:@selector(cut:) keyEquivalent:'x'];
    [sub addItem:"Copy" action:@selector(copy:) keyEquivalent:'c'];
    [sub addItem:"Paste" action:@selector(paste:) keyEquivalent:'v'];
    [sub addItem:"Select All" action:@selector(selectAll:) keyEquivalent:'a'];
    [main setSubmenu:sub forItem:[main addItem:"Edit" action:0 keyEquivalent:0]];
    [main addItem:"Hide" action:@selector(hide:) keyEquivalent:'h'];
    [main addItem:"Quit" action:@selector(terminate:) keyEquivalent:'q'];
    [main sizeToFit];
    [NXApp setMainMenu:main];
    return self;
}

- window
{
    NXRect r;
    NXSize screen;
    float w, h;
    id content, view;

    [NXApp getScreenSize:&screen];
    w = screen.width * 0.75;
    h = screen.height * 0.75;
    if (w > 1000) w = 1000;
    if (h > 800) h = 800;
    w = floor(w);
    h = floor(h);
    NXSetRect(&r, floor((screen.width - w) / 2), floor((screen.height - h) / 2), w, h);
    window = [[Window alloc] initContent:&r style:NX_RESIZEBARSTYLE backing:NX_BUFFERED
        buttonMask:NX_CLOSEBUTTONMASK | NX_MINIATURIZEBUTTONMASK defer:NO];
    [window setTitle:APPNAME];
    [window setDelegate:self];
    [window addToEventMask:NX_MOUSEMOVEDMASK | NX_MOUSEDRAGGEDMASK];
    content = [window contentView];
    [window setBackgroundGray:NX_LTGRAY];
    [content setAutoresizeSubviews:YES];

    back = [self button:"Back" at:6 width:56 action:@selector(goBack:)];
    forward = [self button:"Forward" at:66 width:68 action:@selector(goForward:)];
    reload = [self button:"Reload" at:138 width:62 action:@selector(reloadOrStop:)];
    NXSetRect(&r, 208.0, 1.0, w - 214, 21.0);
    address = [[TextField alloc] initFrame:&r];
    [address setBezeled:YES];
    [address setBackgroundGray:NX_WHITE];
    [address setTarget:self];
    [address setAction:@selector(go:)];
    [[address cell] setScrollable:YES];
    [[address cell] sendActionOn:0];            /* only when Return is typed */
    view = back;
    for (;;) {
        [content addSubview:view];
        [view moveBy:0.0 :h - BAR + 5];
        [view setAutosizing:NX_MINYMARGINSIZABLE | (view == address ? NX_WIDTHSIZABLE : 0)];
        if (view == address) break;
        view = view == back ? forward : view == forward ? reload : address;
    }

    NXSetRect(&r, 1.0, FOOT, NX_SCROLLERWIDTH, h - BAR - FOOT);
    vert = [[Scroller alloc] initFrame:&r];
    [vert setAutosizing:NX_HEIGHTSIZABLE];
    NXSetRect(&r, floor(w * 0.6), 1.0, w - floor(w * 0.6), NX_SCROLLERWIDTH);
    horiz = [[Scroller alloc] initFrame:&r];
    [horiz setAutosizing:NX_WIDTHSIZABLE | NX_MINXMARGINSIZABLE];
    [vert setTarget:self];
    [horiz setTarget:self];
    [vert setAction:@selector(scroll:)];
    [horiz setAction:@selector(scroll:)];
    [content addSubview:vert];
    [content addSubview:horiz];

    NXSetRect(&r, 4.0, 1.0, floor(w * 0.6) - 8, 17.0);
    status = [[TextField alloc] initFrame:&r];
    [status setBezeled:NO];
    [status setEditable:NO];
    [status setSelectable:NO];
    [status setBackgroundGray:NX_LTGRAY];
    [status setAutosizing:NX_WIDTHSIZABLE];
    [content addSubview:status];

    NXSetRect(&r, NX_SCROLLERWIDTH + 2, FOOT, w - NX_SCROLLERWIDTH - 2, h - BAR - FOOT);
    page = [[PageView alloc] initFrame:&r];
    [page setAutosizing:NX_WIDTHSIZABLE | NX_HEIGHTSIZABLE];
    [page setOwner:self];
    [content addSubview:page];
    [back setEnabled:NO];
    [forward setEnabled:NO];
    [window display];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:page];
    return self;
}

- windowWillClose:sender { [NXApp terminate:self]; return nil; }

- windowWillResize:sender toSize:(NXSize *)size
{
    if (size->width < 420) size->width = 420;
    if (size->height < 240) size->height = 240;
    return self;
}

- pageSize:(int *)w :(int *)h
{
    NXRect r;

    [page getBounds:&r];
    *w = r.size.width > PS_MAXSIDE ? PS_MAXSIDE : (int)r.size.width;
    *h = r.size.height > PS_MAXSIDE ? PS_MAXSIDE : (int)r.size.height;
    return self;
}

- windowDidResize:sender
{
    unsigned char b[4];
    int w, h;

    [self pageSize:&w :&h];
    ps_put2(b, w);
    ps_put2(b + 2, h);
    return [self send:PS_RESIZE :b :4];
}

/* What the screen can show, so that nothing better is sent.  "dwrite Periscope Pixels 1" and so on
 * asks for one of the formats of proto.h instead. */
- (int)bestFormat
{
    NXWindowDepth d = [Window defaultDepthLimit];
    int f = atoi(NXGetDefaultValue(APPNAME, "Pixels")), bps = NXBPSFromDepth(d);

    if (f >= PS_GREY2 && f <= PS_GREY8) return f;
    if (NXNumberOfColorComponents(NXColorSpaceFromDepth(d)) < 3) return bps < 8 ? PS_GREY2 : PS_GREY8;
    return bps < 8 ? PS_RGB444 : PS_RGB888;
}

- appDidInit:sender
{
    const char *home = NXGetDefaultValue(APPNAME, "Home");

    fd = -1;
    percent = 100;
    signal(SIGPIPE, SIG_IGN);
    ps_open(&in, (long)PS_MAXBODY);
    [self menus];
    [self window];
    [NXApp activateSelf:YES];
    [self connect:nil];
    if (fd >= 0 && home && *home) {
        [address setStringValue:home];
        [self go:nil];
    } else [address selectText:nil];
    return self;
}

/* ---- the connection ---- */

- (BOOL)connected { return fd >= 0; }
- (const char *)problem { return problem; }

- setText:(char **)which to:(char *)s   /* takes s */
{
    if (*which) free(*which);
    *which = s;
    return self;
}

- connect:sender
{
    const char *where = NXGetDefaultValue(APPNAME, "Server"), *why = "";
    char all[600];
    unsigned char b[9];
    int w, h;

    if (fd >= 0) return self;
    fd = link_open(where, &why);
    if (fd < 0) {
        sprintf(all, "Cannot connect to %.200s.  %s", where, why);
        [self setText:&problem to:NXCopyStringBuffer(all)];
        [self showStatus];
        [page blank];
        return self;
    }
    [self setText:&problem to:NULL];
    format = [self bestFormat];
    [self pageSize:&w :&h];
    ps_put2(b, PS_VERSION);
    ps_put2(b + 2, format);
    ps_put2(b + 4, w);
    ps_put2(b + 6, h);
    b[8] = PS_NEXTSTEP;
    asked = wanted = NO;
    [self send:PS_HELLO :b :9];
    /* Above the threshold of modal loops, so that the page moves while the scroller is dragged. */
    if (fd >= 0) DPSAddFD(fd, readable, self, NX_MODALRESPTHRESHOLD + 1);
    return self;
}

- disconnect:(const char *)why
{
    if (fd < 0) return self;
    DPSRemoveFD(fd);
    close(fd);
    fd = -1;
    ps_close(&in);
    percent = 100;
    width = height = x = y = 0;
    [self setText:&link to:NULL];
    [self setText:&problem to:NXCopyStringBuffer(why)];
    [back setEnabled:NO];
    [forward setEnabled:NO];
    [reload setTitle:"Reload"];
    [vert setEnabled:NO];
    [horiz setEnabled:NO];
    [page setCursor:PS_C_ARROW];
    [self showStatus];
    [page blank];
    return self;
}

- sendText:(int)type :(const char *)s :(int)n
{
    unsigned char b[1];

    b[0] = PS_TO_URL;
    if (fd >= 0 && !link_text(fd, type, b, type == PS_GO, s, n)) [self disconnect:"The connection to the server is lost."];
    return self;
}

- send:(int)type :(const unsigned char *)body :(int)n
{
    if (fd >= 0 && !link_send(fd, type, body, n)) [self disconnect:"The connection to the server is lost."];
    return self;
}

- receive
{
    unsigned char *body, *room = ps_space(&in, (long)READ);
    ps_picture *pic = [page picture];
    long n;
    int type, k, px, py, pw, ph, frames = 0;
    BOOL focused = NO, bad = NO;
    unsigned char number[4];

    if (fd < 0) return self;
    k = room ? read(fd, (char *)room, READ) : 0;
    if (k <= 0) return [self disconnect:"The server has closed the connection."];
    ps_came(&in, (long)k);
    while (!bad && (type = ps_next(&in, &body, &n)) != 0) {
        if (type == PS_RECT || type == PS_SHIFT_UP) {
            if (!focused) {
                [page lockFocus];               /* its answer is not whether there is a focus to unlock */
                focused = YES;
            }
            if (type == PS_SHIFT_UP) {
                if (n < 2) bad = YES;
                else [page shift:(short)ps_get2(body)];
            } else if (!ps_rect(pic, body, n, &px, &py, &pw, &ph)) bad = YES;
            else [page part:px :py :pw :ph];
        } else if (type == PS_FRAME && n >= 4) {
            frames++;
            memcpy((char *)number, (char *)body, 4);
        } else if (type < 0 || ![self take:type :body :n]) bad = YES;
        if (!bad) ps_done(&in);
    }
    if (focused) [page unlockFocus];
    if (bad) return [self disconnect:"The server does not speak this version's language."];
    if (frames) {
        [window flushWindow];
        NXPing();                               /* until it is on the screen */
        [self send:PS_ACK :number :4];
        asked = NO;
        if (wanted) [self scrollTo:wantX :wantY];
    }
    return self;
}

- (BOOL)take:(int)type :(unsigned char *)b :(long)n
{
    static const int least[] = { 2, 4, 2, 9, 4, 0, 0, 3, 16, 1, 0, 14, 5, 0 };
    id pb;
    const char *types[1];
    char *s;

    if (type < PS_WELCOME || type > PS_COPIED) return YES;      /* from a later server; not for us */
    if (n < least[type - PS_WELCOME]) return NO;
    switch (type) {
    case PS_WELCOME:
        return ps_get2(b) == PS_VERSION;
    case PS_SIZE:
        if (!ps_size([page picture], format, ps_get2(b), ps_get2(b + 2))) return NO;
        break;
    case PS_TITLE:
        s = text_of(b, n);
        [window setTitle:*s ? s : APPNAME];
        free(s);
        break;
    case PS_URL:
        if ([[window firstResponder] isKindOf:[Text class]]) break;     /* the user is typing there */
        s = text_of(b, n);
        [address setStringValue:s];
        free(s);
        break;
    case PS_STATE:
        if (percent == 100 && b[0] < 100) [self setText:&link to:NULL];
        percent = b[0];
        [back setEnabled:b[1]];
        [forward setEnabled:b[2]];
        [reload setTitle:percent < 100 ? "Stop" : "Reload"];
        [self showStatus];
        break;
    case PS_EXTENT:
        width = ps_get4(b);
        height = ps_get4(b + 4);
        x = ps_get4(b + 8);
        y = ps_get4(b + 12);
        [self showScrollers];
        break;
    case PS_CURSOR:
        [page setCursor:b[0]];
        break;
    case PS_STATUS:
        [self setText:&link to:text_of(b, n)];
        [self showStatus];
        break;
    case PS_MENU:
        if (menu) break;
        menu = (unsigned char *)text_of(b, n);
        nmenu = n;
        [self perform:@selector(openMenu:) with:nil afterDelay:0 cancelPrevious:YES];
        break;
    case PS_ASK:
        if (question) break;
        question = (unsigned char *)text_of(b, n);
        nquestion = n;
        [self perform:@selector(openQuestion:) with:nil afterDelay:0 cancelPrevious:YES];
        break;
    case PS_COPIED:
        pb = [Pasteboard new];
        types[0] = NXAsciiPboardType;
        [pb declareTypes:types num:1 owner:nil];
        [pb writeType:NXAsciiPboardType data:(char *)b length:(int)n];
        break;
    }
    return YES;
}

- showStatus
{
    char line[40];

    if (problem) [status setStringValue:problem];
    else if (percent < 100 && !(link && *link)) {
        sprintf(line, "Loading (%d%%)", percent);
        [status setStringValue:line];
    } else [status setStringValue:link ? link : ""];
    return self;
}

/* ---- menus and questions of the page ---- */

- openMenu:sender
{
    unsigned char *b = menu, *p, *end = menu + nmenu, answer[6];
    char **items;
    BOOL *on;
    int count = 0, i, n, chosen = -1;
    NXPoint at;
    NXRect r;
    id choices;

    if (!b) return self;
    for (p = b + 14; p + 3 <= end; p += 3 + ps_get2(p + 1)) count++;
    items = (char **)malloc((count + 1) * sizeof(char *));
    on = (BOOL *)malloc((count + 1) * sizeof(BOOL));
    for (p = b + 14, i = 0; i < count; i++, p += 3 + n) {
        n = ps_get2(p + 1);
        if (n > end - p - 3) n = end - p - 3;
        on[i] = p[0] != 0;
        items[i] = text_of(p + 3, (long)n);
    }
    if (count && fd >= 0) {
        [page getBounds:&r];
        at.x = ps_get2(b + 4);
        at.y = r.size.height - ps_get2(b + 6) - ps_get2(b + 10);
        [page convertPoint:&at toView:nil];
        [window convertBaseToScreen:&at];
        i = (short)ps_get2(b + 12);
        choices = [[Choices alloc] init];
        [choices setItems:items enabled:on count:count lit:i >= 0 && i < count ? i : 0
            font:[Font newFont:"Helvetica" size:12.0 style:0 matrix:NX_IDENTITYMATRIX]];
        chosen = [choices runAt:&at width:(float)ps_get2(b + 8)];
        [choices free];
    }
    memcpy((char *)answer, (char *)b, 4);
    ps_put2(answer + 4, chosen);
    [self send:PS_CHOOSE :answer :6];
    if (button) {                               /* its release went to the menu */
        button = NO;
        [self sendPointer:PS_UP :0 :1 :&pressed];
    }
    for (i = 0; i < count; i++) free(items[i]);
    free(items);
    free(on);
    free(b);
    menu = NULL;
    return self;
}

- openQuestion:sender
{
    unsigned char answer[5];
    int yes;

    if (!question) return self;
    yes = NXRunAlertPanel([window title], "%s", "OK", question[4] ? "Cancel" : NULL, NULL, (char *)question + 5);
    memcpy((char *)answer, (char *)question, 4);
    answer[4] = yes == NX_ALERTDEFAULT;
    free(question);
    question = NULL;
    return [self send:PS_ANSWER :answer :5];
}

/* ---- from the user ---- */

- sendPointer:(int)what :(int)flags :(int)clicks :(NXPoint *)p
{
    unsigned char b[8];

    b[0] = what;
    b[1] = clicks;
    b[2] = (flags & NX_SHIFTMASK ? PS_SHIFT : 0) | (flags & NX_CONTROLMASK ? PS_CONTROL : 0) | (flags & NX_ALTERNATEMASK ? PS_ALT : 0);
    b[3] = 0;
    ps_put2(b + 4, (int)p->x);
    ps_put2(b + 6, (int)p->y);
    return [self send:PS_POINTER :b :8];
}

- pointer:(int)what :(NXEvent *)e :(NXPoint *)p
{
    if (what == PS_DOWN) button = YES, pressed = *p;
    if (what == PS_UP) {
        if (!button) return self;
        button = NO;
    }
    return [self sendPointer:what :e->flags :what == PS_MOVE || what == PS_DRAG ? 0 : e->data.mouse.click :p];
}

- key:(NXEvent *)e
{
    unsigned char b[3];
    int c = e->data.key.charCode;

    b[0] = (e->flags & NX_SHIFTMASK ? PS_SHIFT : 0) | (e->flags & NX_CONTROLMASK ? PS_CONTROL : 0) | (e->flags & NX_ALTERNATEMASK ? PS_ALT : 0);
    b[1] = 0;
    b[2] = c;
    if (*NXGetDefaultValue(APPNAME, "Verbose"))
        fprintf(stderr, "key: set %d code %d key %d\n", e->data.key.charSet, c, e->data.key.keyCode);
    if (e->data.key.charSet == NX_SYMBOLSET) {
        b[1] = 1;
        switch (c) {
        case 0xac: b[2] = PS_K_LEFT; break;
        case 0xad: b[2] = PS_K_UP; break;
        case 0xae: b[2] = PS_K_RIGHT; break;
        case 0xaf: b[2] = PS_K_DOWN; break;
        default: return self;
        }
        if (e->flags & NX_ALTERNATEMASK && (c == 0xad || c == 0xaf)) {  /* a NeXT keyboard has no Page keys */
            b[0] &= ~PS_ALT;
            b[2] = c == 0xad ? PS_K_PGUP : PS_K_PGDN;
        }
    } else if (e->data.key.charSet == 254 && c >= 45 && c <= 49) {      /* on a PC's keyboard */
        static const unsigned char pc[] = { PS_K_DELETE, PS_K_HOME, PS_K_END, PS_K_PGUP, PS_K_PGDN };

        b[1] = 1;
        b[2] = pc[c - 45];
    } else if (e->data.key.charSet != NX_ASCIISET || c > 255) {
        return self;
    } else if (b[0] & PS_ALT) b[0] &= ~PS_ALT;          /* it has already made the character */
    return [self send:PS_KEY :b :3];
}

- to:(int)where
{
    unsigned char b[1];

    b[0] = where;
    if (fd < 0) [self connect:nil];
    return [self send:PS_GO :b :1];
}
- goBack:sender { return [self to:PS_TO_BACK]; }
- goForward:sender { return [self to:PS_TO_FORWARD]; }
- goAgain:sender { return [self to:PS_TO_RELOAD]; }
- stop:sender { return [self to:PS_TO_STOP]; }
- reloadOrStop:sender { return [self to:percent < 100 ? PS_TO_STOP : PS_TO_RELOAD]; }

- go:sender
{
    const char *s = [address stringValue];

    if (!s || !*s) return self;
    if (fd < 0) [self connect:nil];
    [self sendText:PS_GO :s :strlen(s)];
    [window makeFirstResponder:page];
    return self;
}

- openLocation:sender
{
    [window makeKeyAndOrderFront:nil];
    [address selectText:nil];
    return self;
}

/* ---- scrolling ---- */

- showScrollers
{
    int w, h;

    [self pageSize:&w :&h];
    if (!wanted && !asked) wantX = x, wantY = y;
    [vert setEnabled:height > h];
    [horiz setEnabled:width > w];
    if ([vert hitPart] != NX_KNOB || !wanted)
        [vert setFloatValue:height > h ? (float)y / (height - h) : 0.0 :height > h ? (float)h / height : 1.0];
    [horiz setFloatValue:width > w ? (float)x / (width - w) : 0.0 :width > w ? (float)w / width : 1.0];
    return self;
}

/* One request at a time: the next one goes when the page has moved. */
- scrollTo:(long)nx :(long)ny
{
    unsigned char b[8];
    int w, h;

    [self pageSize:&w :&h];
    if (nx > width - w) nx = width - w;
    if (ny > height - h) ny = height - h;
    if (nx < 0) nx = 0;
    if (ny < 0) ny = 0;
    wantX = nx;
    wantY = ny;
    if (asked && seconds() - when < 0.3) {
        wanted = YES;
        return self;
    }
    wanted = NO;
    if (nx == x && ny == y) return self;
    asked = YES;
    when = seconds();
    ps_put4(b, nx);
    ps_put4(b + 4, ny);
    return [self send:PS_SCROLL :b :8];
}

- scroll:sender
{
    BOOL up = sender == vert;
    long at, all = up ? height : width;
    int w, h, side;

    [self pageSize:&w :&h];
    side = up ? h : w;
    if (!asked && !wanted) wantX = x, wantY = y;
    at = up ? wantY : wantX;
    switch ([sender hitPart]) {
    case NX_DECLINE: at -= LINE; break;
    case NX_INCLINE: at += LINE; break;
    case NX_DECPAGE: at -= side - LINE; break;
    case NX_INCPAGE: at += side - LINE; break;
    case NX_KNOB:
    case NX_JUMP:    at = (long)([sender floatValue] * (all - side)); break;
    }
    return up ? [self scrollTo:wantX :at] : [self scrollTo:at :wantY];
}

/* ---- panels ---- */

- info:sender
{
    NXRunAlertPanel("Info", "%s %s\nWeb pages drawn by WebKit on another machine.\nServer: %s%s", "OK", NULL, NULL,
                    APPNAME, VERSION, NXGetDefaultValue(APPNAME, "Server"), fd < 0 ? " (not connected)" : "");
    return self;
}

- chooseServer:sender
{
    NXRect r;
    id label, ok, cancel;

    if (!serverPanel) {
        NXSetRect(&r, 0.0, 0.0, 340.0, 110.0);
        serverPanel = [[Panel alloc] initContent:&r style:NX_TITLEDSTYLE backing:NX_BUFFERED buttonMask:0 defer:YES];
        [serverPanel setTitle:"Server"];
        NXSetRect(&r, 12.0, 76.0, 316.0, 20.0);
        label = [[TextField alloc] initFrame:&r];
        [label setBezeled:NO];
        [label setEditable:NO];
        [label setSelectable:NO];
        [label setBackgroundGray:NX_LTGRAY];
        [label setStringValue:"Address of the machine that runs periscoped:"];
        NXSetRect(&r, 12.0, 50.0, 316.0, 21.0);
        serverField = [[TextField alloc] initFrame:&r];
        [serverField setBezeled:YES];
        [serverField setBackgroundGray:NX_WHITE];
        [[serverField cell] setScrollable:YES];
        [serverField setTarget:self];
        [serverField setAction:@selector(serverChosen:)];
        [[serverField cell] sendActionOn:0];
        ok = [self button:"Connect" at:248 width:80 action:@selector(serverChosen:)];
        cancel = [self button:"Cancel" at:160 width:80 action:@selector(serverCancelled:)];
        [ok moveBy:0.0 :12.0];
        [cancel moveBy:0.0 :12.0];
        [[serverPanel contentView] addSubview:label];
        [[serverPanel contentView] addSubview:serverField];
        [[serverPanel contentView] addSubview:ok];
        [[serverPanel contentView] addSubview:cancel];
        [serverPanel center];
    }
    [serverField setStringValue:NXGetDefaultValue(APPNAME, "Server")];
    [serverPanel makeKeyAndOrderFront:nil];
    [serverField selectText:nil];
    [NXApp runModalFor:serverPanel];
    [serverPanel orderOut:nil];
    return self;
}

- serverCancelled:sender { [NXApp stopModal]; return self; }

- serverChosen:sender
{
    const char *s = [serverField stringValue];

    if (!s || !*s) return self;
    NXWriteDefault(APPNAME, "Server", s);
    [NXApp stopModal];
    [self disconnect:"Changing the server."];
    return [self connect:nil];
}
@end

int main(int argc, char **argv)
{
    static NXDefaultsVector defaults = {
        { "Server", "10.0.2.2" },       /* what an emulator with user networking calls its host */
        { "Home", "" },
        { "Pixels", "0" },
        { "Verbose", "" },              /* anything: print the keys to the console */
        { NULL, NULL } };

    [Application new];
    NXRegisterDefaults(APPNAME, defaults);
    [NXApp setDelegate:[[Browser alloc] init]];
    [NXApp run];
    [NXApp free];
    return 0;
}
