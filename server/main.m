/*
 * main.m -- periscoped: lets WebKit on this Mac show pages to clients on machines that have no
 * browser of their own.  Every connection gets its own web view in a window that is never on the
 * screen.  What is said over the connection is in ../core/proto.h.
 */
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include "pixels.h"

#define FAST   0.033        /* seconds between looks at the page while things happen */
#define SLOW   0.2          /* and when nothing has for a while */
#define TIRED  30           /* looks without a change before that */
#define CLIENTS 8
#define QUEUED (64 * 1024 * 1024)   /* bytes a client may be behind before it is dropped */

static BOOL verbose;
static NSString *script;
static NSMutableArray *sessions;

/* Not public, and done without if they are gone.  A hidden page would otherwise be slowed down. */
@interface WKWebView (Private)
- (void)_setWindowOcclusionDetectionEnabled:(BOOL)enabled;
- (void)_simulateMouseMove:(NSEvent *)event;    /* the public -mouseMoved: does not get to the page */
- (void)_doAfterProcessingAllPendingMouseEvents:(dispatch_block_t)action;
@end

/* A window that is off the screen, and says it is the one being used. */
@interface HiddenWindow : NSWindow
@end
@implementation HiddenWindow
- (BOOL)isKeyWindow { return YES; }
- (BOOL)isMainWindow { return YES; }
- (BOOL)canBecomeKeyWindow { return YES; }
- (CGFloat)backingScaleFactor { return 1; }
- (NSRect)constrainFrameRect:(NSRect)r toScreen:(NSScreen *)s { return r; }
- (void)noResponderFor:(SEL)what { }        /* would beep */
@end

@interface Session : NSObject <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler>
- (instancetype)initWithSocket:(int)fd from:(NSString *)who;
@end

@implementation Session {
    int fd;
    NSString *who;
    dispatch_source_t reader;
    dispatch_queue_t writer;
    _Atomic long queued;
    ps_stream in;
    BOOL closed, greeted;

    HiddenWindow *window;
    WKWebView *web;
    WKContentWorld *world;
    CGColorSpaceRef rgb;
    NSStringEncoding charset;

    ps_picture shown;           /* what the client has */
    long shownY;                /* the page's row at its top, for the dither */
    int32_t frame, acked;
    BOOL looking;               /* a picture is being taken */
    int idle;                   /* looks since something changed */
    double nextLook;
    int extent[4];

    NSPoint down;               /* the last click */
    NSInteger eventNumber;
    int32_t question;
    void (^answer)(BOOL);
    double crashed;
    WKFrameInfo *menuFrame;     /* where the open menu is */
}

/* ---- the connection ---- */

- (instancetype)initWithSocket:(int)s from:(NSString *)name
{
    self = [super init];
    fd = s;
    who = name;
    ps_open(&in, PS_MAXCLIENT);
    writer = dispatch_queue_create("write", DISPATCH_QUEUE_SERIAL);
    reader = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, dispatch_get_main_queue());
    int one = 1;
    struct timeval patience = { 30, 0 };
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
    setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &one, sizeof one);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &patience, sizeof patience);
    __weak Session *me = self;
    dispatch_source_set_event_handler(reader, ^{ [me receive]; });
    dispatch_source_set_cancel_handler(reader, ^{ close(s); });
    dispatch_resume(reader);
    NSLog(@"%@: connected", who);
    return self;
}

- (void)end:(NSString *)why
{
    if (closed) return;
    closed = YES;
    NSLog(@"%@: %@", who, why);
    if (answer) answer(NO), answer = nil;
    shutdown(fd, SHUT_RDWR);
    /* The descriptor's number may be used again once closed, so not before the writer is done. */
    dispatch_source_t r = reader;
    dispatch_async(writer, ^{ dispatch_source_cancel(r); });
    [web stopLoading];
    [web.configuration.userContentController removeAllScriptMessageHandlers];
    web.navigationDelegate = nil;
    web.UIDelegate = nil;
    for (NSString *key in @[ @"title", @"URL", @"estimatedProgress", @"loading", @"canGoBack", @"canGoForward" ])
        if (web) [web removeObserver:self forKeyPath:key];
    window.contentView = nil;
    [window orderOut:nil];
    web = nil;
    window = nil;
    [sessions removeObject:self];
}

- (void)dealloc
{
    ps_close(&in);
    free(shown.px);
    CGColorSpaceRelease(rgb);
}

- (void)send:(int)type data:(NSData *)body
{
    if (closed) return;
    NSMutableData *d = [NSMutableData dataWithLength:PS_HEADER];
    ps_header(d.mutableBytes, type, (long)body.length);
    [d appendData:body];
    if ((queued += d.length) > QUEUED) {
        [self end:@"does not read what it is sent"];
        return;
    }
    int s = fd;
    dispatch_async(writer, ^{
        const char *p = d.bytes;
        size_t n = d.length;
        while (n) {
            ssize_t k = send(s, p, n, 0);
            if (k < 0 && errno == EINTR) continue;
            if (k <= 0) {
                shutdown(s, SHUT_RDWR);     /* the reader sees the end, and closes */
                break;
            }
            p += k, n -= (size_t)k;
        }
        self->queued -= d.length;
    });
}

- (void)send:(int)type bytes:(const void *)p length:(size_t)n { [self send:type data:[NSData dataWithBytes:p length:n]]; }

- (NSData *)encode:(NSString *)s
{
    return [s ?: @"" dataUsingEncoding:charset allowLossyConversion:YES] ?: [NSData data];
}

- (void)send:(int)type text:(NSString *)s
{
    if (s.length > 100000) s = [s substringToIndex:100000];
    [self send:type data:[self encode:s]];
}

- (void)receive
{
    unsigned char *body, *room = ps_space(&in, 65536);
    long n;
    ssize_t k = recv(fd, room, 65536, 0);

    if (k < 0 && (errno == EAGAIN || errno == EINTR)) return;
    if (k <= 0) {
        [self end:@"gone"];
        return;
    }
    ps_came(&in, k);
    for (;;) {
        int type = ps_next(&in, &body, &n);
        if (!type) return;
        if (type < 0 || ![self take:type body:body length:n]) {
            [self end:@"does not speak our protocol"];
            return;
        }
        if (closed) return;
        ps_done(&in);
    }
}

- (NSString *)text:(const unsigned char *)p length:(long)n
{
    return [[NSString alloc] initWithBytes:p length:n encoding:charset] ?: @"";
}

- (BOOL)take:(int)type body:(const unsigned char *)b length:(long)n
{
    static const int least[] = { 0, 9, 4, 1, 8, 3, 8, 4, 6, 5, 1, 0 };

    if (type > PS_PASTE || n < least[type] || greeted == (type == PS_HELLO)) return NO;
    if (type != PS_ACK) [self wake];
    switch (type) {
    case PS_HELLO: {
        int w = ps_get2(b + 4), h = ps_get2(b + 6);
        unsigned char v[2];
        if (ps_get2(b) != PS_VERSION || b[8] > PS_NEXTSTEP) return NO;
        charset = b[8] == PS_NEXTSTEP ? NSNEXTSTEPStringEncoding : NSUTF8StringEncoding;
        if (!ps_size(&shown, ps_get2(b + 2), w, h)) return NO;
        greeted = YES;
        ps_put2(v, PS_VERSION);
        [self send:PS_WELCOME bytes:v length:2];
        [self sendSize];
        [self openWidth:w height:h];
        break;
    }
    case PS_RESIZE: {
        int w = ps_get2(b), h = ps_get2(b + 2);
        if (w == shown.w && h == shown.h) break;
        if (!ps_size(&shown, shown.format, w, h)) return NO;
        [window setContentSize:NSMakeSize(w, h)];
        web.frame = NSMakeRect(0, 0, w, h);
        [self sendSize];
        break;
    }
    case PS_GO:
        switch (b[0]) {
        case PS_TO_URL:     [self open:[self text:b + 1 length:n - 1]]; break;
        case PS_TO_BACK:    [web goBack]; break;
        case PS_TO_FORWARD: [web goForward]; break;
        case PS_TO_RELOAD:  [web reload]; break;
        case PS_TO_STOP:    [web stopLoading]; [self state]; break;
        }
        break;
    case PS_POINTER: [self pointer:b]; break;
    case PS_KEY: {
        NSData *d = [NSData dataWithBytes:b length:3];
        [self afterPointer:^{ [self key:d.bytes]; }];
        break;
    }
    case PS_SCROLL:
        [self run:[NSString stringWithFormat:@"scrollTo({left:%ld,top:%ld,behavior:'instant'})", ps_get4(b), ps_get4(b + 4)]];
        break;
    case PS_ACK:     acked = (int32_t)ps_get4(b); break;
    case PS_CHOOSE:
        [self runInMenuFrame:[NSString stringWithFormat:@"periscope.choose(%ld,%d)", ps_get4(b), ps_get2(b + 4)]];
        break;
    case PS_ANSWER:
        if (answer && ps_get4(b) == question) {
            void (^a)(BOOL) = answer;
            answer = nil;
            a(b[4] != 0);
        }
        break;
    case PS_EDIT: {
        int what = b[0];
        [self afterPointer:^{ [self edit:what]; }];
        break;
    }
    case PS_PASTE: {
        NSString *t = [self text:b length:n];
        [self afterPointer:^{ [self insert:t]; }];
        break;
    }
    }
    return YES;
}

/* ---- the page ---- */

- (void)openWidth:(int)w height:(int)h
{
    WKWebViewConfiguration *c = [WKWebViewConfiguration new];

    rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    world = [WKContentWorld worldWithName:@"periscope"];
    c.applicationNameForUserAgent = @"Version/26.0 Safari/605.1.15";
    c.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeAll;
    c.preferences.javaScriptCanOpenWindowsAutomatically = NO;
    [c.userContentController addUserScript:[[WKUserScript alloc] initWithSource:script
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO inContentWorld:world]];
    [c.userContentController addScriptMessageHandler:self contentWorld:world name:@"periscope"];

    window = [[HiddenWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, w, h)
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO;
    window.excludedFromWindowsMenu = YES;
    window.ignoresMouseEvents = YES;
    window.collectionBehavior = NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
    web = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, w, h) configuration:c];
    if ([web respondsToSelector:@selector(_setWindowOcclusionDetectionEnabled:)]) [web _setWindowOcclusionDetectionEnabled:NO];
    web.navigationDelegate = self;
    web.UIDelegate = self;
    for (NSString *key in @[ @"title", @"URL", @"estimatedProgress", @"loading", @"canGoBack", @"canGoForward" ])
        [web addObserver:self forKeyPath:key options:0 context:NULL];
    window.contentView = web;
    [window orderBack:nil];
    [window makeFirstResponder:web];
    [web loadHTMLString:@"" baseURL:nil];
    [self look];
}

- (void)open:(NSString *)s
{
    s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!s.length) return;
    NSRange colon = [s rangeOfString:@"://"];
    if (colon.location == NSNotFound && ![s hasPrefix:@"about:"] && ![s hasPrefix:@"data:"])
        s = [([s hasPrefix:@"localhost"] || [s hasPrefix:@"127."] ? @"http://" : @"https://") stringByAppendingString:s];
    NSURL *u = [NSURL URLWithString:s];
    if (!u || ![self allowed:u]) {
        [self send:PS_STATUS text:[NSString stringWithFormat:@"Cannot open %@", s]];
        return;
    }
    [web loadRequest:[NSURLRequest requestWithURL:u]];
}

/* The files of this Mac are not the client's. */
- (BOOL)allowed:(NSURL *)u
{
    return [@[ @"http", @"https", @"about", @"data", @"blob" ] containsObject:u.scheme.lowercaseString ?: @""];
}

- (void)run:(NSString *)js { [web evaluateJavaScript:js inFrame:nil inContentWorld:world completionHandler:nil]; }

- (void)runInMenuFrame:(NSString *)js
{
    if (menuFrame) [web evaluateJavaScript:js inFrame:menuFrame inContentWorld:world completionHandler:nil];
    menuFrame = nil;
}

- (void)observeValueForKeyPath:(NSString *)key ofObject:(id)o change:(NSDictionary *)c context:(void *)x
{
    if ([key isEqual:@"title"]) [self send:PS_TITLE text:web.title];
    else if ([key isEqual:@"URL"]) [self send:PS_URL text:[web.URL.absoluteString isEqual:@"about:blank"] ? @"" : web.URL.absoluteString];
    else [self state];
    [self wake];
}

- (void)state
{
    unsigned char b[3] = { web.loading ? MIN(99, (int)(web.estimatedProgress * 100)) : 100, web.canGoBack, web.canGoForward };
    [self send:PS_STATE bytes:b length:3];
}

- (void)userContentController:(WKUserContentController *)u didReceiveScriptMessage:(WKScriptMessage *)m
{
    NSDictionary *d = m.body;
    if (closed || ![d isKindOfClass:NSDictionary.class]) return;
    if (d[@"cursor"]) {
        unsigned char c = [d[@"cursor"] intValue];
        [self send:PS_CURSOR bytes:&c length:1];
    } else if (d[@"link"]) [self send:PS_STATUS text:d[@"link"]];
    else if (d[@"menu"]) {
        unsigned char b[14];
        menuFrame = m.frameInfo;
        ps_put4(b, [d[@"menu"] longValue]);
        ps_put2(b + 4, (int)MAX(0, down.x + [d[@"dx"] doubleValue]));
        ps_put2(b + 6, (int)MAX(0, down.y + [d[@"dy"] doubleValue]));
        ps_put2(b + 8, [d[@"w"] intValue]);
        ps_put2(b + 10, [d[@"h"] intValue]);
        ps_put2(b + 12, [d[@"selected"] intValue]);
        NSMutableData *all = [NSMutableData dataWithBytes:b length:14];
        for (NSDictionary *i in d[@"items"]) {
            NSData *t = [self encode:i[@"text"]];
            b[0] = [i[@"on"] boolValue];
            ps_put2(b + 1, (int)t.length);
            [all appendBytes:b length:3];
            [all appendData:t];
        }
        [self send:PS_MENU data:all];
    }
}

/* ---- pictures ---- */

- (void)sendSize
{
    unsigned char b[4];
    ps_put2(b, shown.w);
    ps_put2(b + 2, shown.h);
    [self send:PS_SIZE bytes:b length:4];
}

- (void)wake { idle = 0; if (nextLook > CACurrentMediaTime() + FAST) [self lookAfter:0]; }

- (void)lookAfter:(double)s
{
    double when = CACurrentMediaTime() + s;
    nextLook = when;
    __weak Session *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(s * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        Session *m = me;
        if (m && m->nextLook == when) [m look];
    });
}

- (void)look
{
    if (closed) return;
    [self lookAfter:idle > TIRED ? SLOW : FAST];
    if (looking || frame - acked > 1) return;              /* the client is not done with the last ones */
    looking = YES;
    idle++;
    [web evaluateJavaScript:@"periscope.where()" inFrame:nil inContentWorld:world completionHandler:^(id r, NSError *e) {
        if (self->closed) return;
        WKSnapshotConfiguration *c = [WKSnapshotConfiguration new];
        c.afterScreenUpdates = NO;
        c.rect = NSMakeRect(0, 0, self->shown.w, self->shown.h);
        [self->web takeSnapshotWithConfiguration:c completionHandler:^(NSImage *image, NSError *e2) {
            self->looking = NO;
            if (!self->closed && image) [self show:image at:[r isKindOfClass:NSArray.class] && [r count] == 4 ? r : nil];
        }];
    }];
}

- (void)show:(NSImage *)image at:(NSArray *)where
{
    int w = shown.w, h = shown.h;
    CGImageRef cg = [image CGImageForProposedRect:NULL context:nil hints:nil];
    /* Taken before the size changed: the next one will be right. */
    if (!cg || (int)image.size.width != w || (int)image.size.height != h) return;
    uint8_t *px = malloc((size_t)w * h * 4), *now = malloc(shown.stride * h);
    CGContextRef c = CGBitmapContextCreate(px, w, h, 8, w * 4, rgb, kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGContextSetRGBFillColor(c, 1, 1, 1, 1);
    CGContextFillRect(c, CGRectMake(0, 0, w, h));
    CGContextDrawImage(c, CGRectMake(0, 0, w, h), cg);
    CGContextRelease(c);

    long y = where ? [where[1] longValue] : shownY, moved = y - shownY;
    __block BOOL changed = NO;
    if (moved && labs(moved) < h) {
        /* The picture can be from just before the page scrolled, or most of it may not scroll:
         * so look which it is.  A wrong guess only costs time, as the rest is sent anyway. */
        uint8_t *still = malloc(shown.stride * h);
        px_convert(px, w * 4, w, h, y, shown.format, now);
        px_convert(px, w * 4, w, h, shownY, shown.format, still);
        if (px_same(&shown, now, (int)moved) > px_same(&shown, still, 0)) {
            unsigned char b[2];
            ps_put2(b, (int)moved);
            [self send:PS_SHIFT_UP bytes:b length:2];
            ps_shift(&shown, (int)moved);
            shownY = y;
            changed = YES;
            free(still);
        } else {
            free(now);
            now = still;
        }
    } else {
        shownY = y;
        px_convert(px, w * 4, w, h, y, shown.format, now);
    }
    __block long bytes = 0;
    int rects = px_update(&shown, now, ^(int rx, int ry, int rw, int rh) {
        long n;
        uint8_t *body = px_encode(&self->shown, rx, ry, rw, rh, &n);
        [self send:PS_RECT data:[NSData dataWithBytesNoCopy:body length:n freeWhenDone:YES]];
        bytes += n;
        changed = YES;
    });
    free(px);
    free(now);
    if (where) {
        int e[4] = { [where[2] intValue], [where[3] intValue], [where[0] intValue], [where[1] intValue] };
        if (memcmp(e, extent, sizeof e)) {
            unsigned char b[16];
            for (int i = 0; i < 4; i++) ps_put4(b + i * 4, e[i]);
            memcpy(extent, e, sizeof e);
            [self send:PS_EXTENT bytes:b length:16];
        }
    }
    if (changed) {
        unsigned char b[4];
        ps_put4(b, ++frame);
        [self send:PS_FRAME bytes:b length:4];
        idle = 0;
        if (verbose) NSLog(@"%@: frame %d, %d rectangles, %ld bytes", who, frame, rects, bytes);
    }
}

/* ---- the pointer and the keys ---- */

static NSEventModifierFlags modifiers(int m)
{
    return (m & PS_SHIFT ? NSEventModifierFlagShift : 0) | (m & PS_CONTROL ? NSEventModifierFlagControl : 0) |
           (m & PS_ALT ? NSEventModifierFlagOption : 0);
}

- (void)pointer:(const unsigned char *)b
{
    static const NSEventType types[] = { NSEventTypeMouseMoved, NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp, NSEventTypeLeftMouseDragged };
    int what = b[0], x = ps_get2(b + 4), y = ps_get2(b + 6);

    if (what > PS_DRAG) return;
    if (what == PS_DOWN) {
        down = NSMakePoint(x, y);
        eventNumber++;
    }
    /* Control-click would open a menu on the Mac's screen. */
    NSEvent *e = [NSEvent mouseEventWithType:types[what] location:NSMakePoint(x, shown.h - y)
        modifierFlags:modifiers(b[2] & ~PS_CONTROL) timestamp:NSProcessInfo.processInfo.systemUptime
        windowNumber:window.windowNumber context:nil eventNumber:eventNumber
        clickCount:what == PS_MOVE ? 0 : MAX(1, (int)b[1]) pressure:what == PS_DOWN || what == PS_DRAG];
    switch (what) {
    case PS_MOVE:
        if ([web respondsToSelector:@selector(_simulateMouseMove:)]) [web _simulateMouseMove:e];
        else [web mouseMoved:e];
        break;
    case PS_DOWN: [web mouseDown:e]; break;
    case PS_UP:   [web mouseUp:e]; break;
    case PS_DRAG: [web mouseDragged:e]; break;
    }
}

/* WebKit has a queue for the pointer, which keys would overtake: into the field before the click. */
- (void)afterPointer:(dispatch_block_t)action
{
    if ([web respondsToSelector:@selector(_doAfterProcessingAllPendingMouseEvents:)])
        [web _doAfterProcessingAllPendingMouseEvents:action];
    else action();
}

- (void)key:(const unsigned char *)b
{
    /* where the characters are on a US keyboard, which pages may ask */
    static const char *plain = "asdfhgzxcv\001bqweryt123465=97-80]ou[ip\rlj'k;\\,/nm.\t `\177\001\033";
    static const char *shifted = "ASDFHGZXCV\001BQWERYT!@#$^%+(&_*)}OU{IP\rLJ\"K:|<?NM>\t ~\177\001\033";
    static const struct { unichar c; unsigned short code; } special[] = { { 0, 0 },
        { NSLeftArrowFunctionKey, 123 }, { NSRightArrowFunctionKey, 124 }, { NSUpArrowFunctionKey, 126 },
        { NSDownArrowFunctionKey, 125 }, { NSPageUpFunctionKey, 116 }, { NSPageDownFunctionKey, 121 },
        { NSHomeFunctionKey, 115 }, { NSEndFunctionKey, 119 }, { NSDeleteFunctionKey, 117 } };
    NSEventModifierFlags m = modifiers(b[0]);
    unsigned short code = 0;
    NSString *s, *bare;

    if (b[1]) {
        if (!b[2] || b[2] > PS_K_DELETE) return;
        s = bare = [NSString stringWithCharacters:&special[b[2]].c length:1];
        code = special[b[2]].code;
        m |= NSEventModifierFlagFunction;
    } else {
        unsigned char c = b[2], base = c;
        const char *at;
        if (c == '\n' || c == 3) c = base = '\r';
        if (c < 32 && b[0] & PS_CONTROL && c != '\r' && c != '\t' && c != 27) base = c + 96;
        if (!base) return;
        if (base < 128 && base > 1 && (at = strchr(plain, base))) code = (unsigned short)(at - plain);
        else if (base < 128 && base > 1 && (at = strchr(shifted, base))) code = (unsigned short)(at - shifted);
        s = [self text:&c length:1];
        bare = [self text:&base length:1];
        if (!s.length) return;
    }
    for (int up = 0; up < 2; up++) {
        NSEvent *e = [NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown location:NSZeroPoint modifierFlags:m
            timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil
            characters:s charactersIgnoringModifiers:bare isARepeat:NO keyCode:code];
        if (up) [web keyUp:e]; else [web keyDown:e];
    }
}

- (void)insert:(NSString *)s
{
    if ([web respondsToSelector:@selector(insertText:replacementRange:)])
        [(id<NSTextInputClient>)web insertText:s replacementRange:NSMakeRange(NSNotFound, 0)];
}

/* This Mac's own pasteboard is left alone. */
- (void)edit:(int)what
{
    if (what == PS_E_ALL) {
        [web selectAll:nil];
        return;
    }
    [web evaluateJavaScript:@"periscope.selection()" inFrame:nil inContentWorld:world completionHandler:^(id r, NSError *e) {
        if (self->closed || ![r isKindOfClass:NSString.class] || ![r length]) return;
        [self send:PS_COPIED text:r];
        if (what == PS_E_CUT) [self run:@"document.execCommand('delete')"];
    }];
}

/* ---- what WebKit asks ---- */

- (void)webView:(WKWebView *)v decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))decide
{
    BOOL ok = [self allowed:a.request.URL] && !a.shouldPerformDownload;
    if (!ok) [self send:PS_STATUS text:[NSString stringWithFormat:@"Cannot open %@", a.request.URL.absoluteString]];
    decide(ok ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)v decidePolicyForNavigationResponse:(WKNavigationResponse *)r decisionHandler:(void (^)(WKNavigationResponsePolicy))decide
{
    if (!r.canShowMIMEType && r.forMainFrame) [self send:PS_STATUS text:[NSString stringWithFormat:@"Cannot show files of type %@ (there are no downloads yet)", r.response.MIMEType]];
    decide(r.canShowMIMEType ? WKNavigationResponsePolicyAllow : WKNavigationResponsePolicyCancel);
}

- (void)webView:(WKWebView *)v didCommitNavigation:(WKNavigation *)n
{
    unsigned char arrow = PS_C_ARROW;           /* the new page only tells what differs from this */
    [self send:PS_CURSOR bytes:&arrow length:1];
    [self send:PS_STATUS text:@""];
}

- (void)failed:(NSError *)e
{
    if ([e.domain isEqual:NSURLErrorDomain] && e.code == NSURLErrorCancelled) return;
    if ([e.domain isEqual:@"WebKitErrorDomain"] && e.code == 102) return;      /* refused above */
    [self send:PS_STATUS text:e.localizedDescription];
}
- (void)webView:(WKWebView *)v didFailNavigation:(WKNavigation *)n withError:(NSError *)e { [self failed:e]; }
- (void)webView:(WKWebView *)v didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e { [self failed:e]; }

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)v
{
    double t = CACurrentMediaTime();
    looking = NO;
    [self send:PS_STATUS text:@"The page crashed"];
    if (t - crashed > 10) [web reload];
    crashed = t;
}

/* One window for each connection, so a new one opens in it. */
- (WKWebView *)webView:(WKWebView *)v createWebViewWithConfiguration:(WKWebViewConfiguration *)c
    forNavigationAction:(WKNavigationAction *)a windowFeatures:(WKWindowFeatures *)f
{
    if (!a.targetFrame && [self allowed:a.request.URL]) [web loadRequest:a.request];
    return nil;
}

- (void)ask:(NSString *)text cancel:(BOOL)cancel then:(void (^)(BOOL))then
{
    if (closed || answer) {
        then(NO);
        return;
    }
    unsigned char b[5];
    answer = then;
    ps_put4(b, ++question);
    b[4] = cancel;
    if (text.length > 1000) text = [[text substringToIndex:1000] stringByAppendingString:@"..."];
    NSMutableData *d = [NSMutableData dataWithBytes:b length:5];
    [d appendData:[self encode:text]];
    [self send:PS_ASK data:d];
}

- (void)webView:(WKWebView *)v runJavaScriptAlertPanelWithMessage:(NSString *)s initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(void))done
{
    [self ask:s cancel:NO then:^(BOOL yes) { done(); }];
}
- (void)webView:(WKWebView *)v runJavaScriptConfirmPanelWithMessage:(NSString *)s initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(BOOL))done
{
    [self ask:s cancel:YES then:done];
}
- (void)webView:(WKWebView *)v requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)o initiatedByFrame:(WKFrameInfo *)f
    type:(WKMediaCaptureType)t decisionHandler:(void (^)(WKPermissionDecision))decide
{
    decide(WKPermissionDecisionDeny);
}
@end

/* ---- waiting for clients ---- */

static NSMutableSet *allowed;

static int wait_at(NSString *address, int port)
{
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(port) };
    int s = socket(AF_INET, SOCK_STREAM, 0), one = 1;

    if (inet_pton(AF_INET, address.UTF8String, &a.sin_addr) != 1) return -1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 8)) return -1;
    return s;
}

static void usage(void)
{
    fprintf(stderr,
        "usage: periscoped [--port N] [--listen ADDRESS --allow ADDRESS ...] [--verbose]\n"
        "  Without --listen, only this Mac and the emulators on it can connect.\n"
        "  --listen 0.0.0.0 waits on every network; then every client must be named with --allow.\n"
        "  Nothing on the connection is encrypted.\n");
    exit(2);
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSString *address = @"127.0.0.1";
        int port = PS_PORT;

        allowed = [NSMutableSet setWithObject:@"127.0.0.1"];
        sessions = [NSMutableArray new];
        for (int i = 1; i < argc; i++) {
            NSString *a = @(argv[i]);
            if ([a isEqual:@"--verbose"]) verbose = YES;
            else if (i + 1 < argc && [a isEqual:@"--port"]) port = atoi(argv[++i]);
            else if (i + 1 < argc && [a isEqual:@"--listen"]) address = @(argv[++i]);
            else if (i + 1 < argc && [a isEqual:@"--allow"]) [allowed addObject:@(argv[++i])];
            else usage();
        }
        if (![address hasPrefix:@"127."] && allowed.count < 2) {
            fprintf(stderr, "periscoped: --listen %s needs at least one --allow\n", address.UTF8String);
            return 2;
        }
        script = @PAGE_JS;
        /* Checking and correcting would put its own windows on this Mac's screen. */
        [NSUserDefaults.standardUserDefaults registerDefaults:@{
            @"WebContinuousSpellCheckingEnabled": @NO, @"WebAutomaticSpellingCorrectionEnabled": @NO,
            @"WebAutomaticQuoteSubstitutionEnabled": @NO, @"WebAutomaticDashSubstitutionEnabled": @NO,
            @"WebAutomaticTextReplacementEnabled": @NO, @"NSAutomaticTextCompletionEnabled": @NO,
            @"ApplePressAndHoldEnabled": @NO }];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];

        int s = wait_at(address, port);
        if (s < 0) {
            fprintf(stderr, "periscoped: cannot wait at %s port %d: %s\n", address.UTF8String, port, strerror(errno));
            return 1;
        }
        dispatch_source_t door = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, s, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(door, ^{
            struct sockaddr_in from;
            socklen_t n = sizeof from;
            int c = accept(s, (struct sockaddr *)&from, &n);
            if (c < 0) return;
            NSString *name = @(inet_ntoa(from.sin_addr));
            if (![allowed containsObject:name] || sessions.count >= CLIENTS) {
                NSLog(@"%@: refused", name);
                close(c);
                return;
            }
            [sessions addObject:[[Session alloc] initWithSocket:c from:[NSString stringWithFormat:@"%@:%d", name, ntohs(from.sin_port)]]];
        });
        dispatch_resume(door);
        NSLog(@"waiting at %@ port %d", address, port);
        [NSApp run];
    }
    return 0;
}
