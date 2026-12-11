/* SPDX-License-Identifier: MIT */
/* Suisui WebKit overlay plug-in (libsuisui-webkit.dylib): the app's own player as an overlay, as Kodi hands CB1 its
 * interface. Snapshots the calling process's web page (WebKit, no permission needed) with its own transparency, only
 * when its layers show it drew something new, adds the pointer while it moves, and fits it into the 3840x2160 tunnel
 * raster as premultiplied BGRA. Keeps the page live while the cover hides its window. Needs the process's main
 * thread to run its run loop. Interface: include/suisui_overlay.h. MIT licence. */
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <QuartzCore/QuartzCore.h>
#include <objc/message.h>
#include <pthread.h>
#include <stdarg.h>
#include "suisui_overlay.h"

enum { TW = SUISUI_TUNNEL_W, TH = SUISUI_TUNNEL_H, HISTORY = 16 };

// At most 24 snapshots a second; one every few seconds regardless, in case a change got past the layer check.
static const double MIN_GAP = 1.0 / 24, CHECK_EVERY = 3.0, POINTER_FOR = 3.0;

struct suisui_overlay {
    void (*log)(void *, int, const char *);
    void *log_ctx;
    pthread_mutex_t lock;
    // What callers read: premultiplied BGRA, TW x TH. Either one of own[] or, when the snapshot is already the
    // tunnel's size and format, WebKit's own pixels (held by front_data).
    const uint8_t *front;
    CFDataRef front_data;
    uint8_t *own[2];
    bool visible;
    uint64_t gen;
    int dirty[HISTORY][4];          // per generation: x0, y0, x1, y1 of what changed from the one before
    dispatch_queue_t queue;         // conversion, off the main thread
    // Main thread only.
    void *webview;                  // retained WKWebView
    bool occlusion_was;
    dispatch_source_t timer;
    id monitor;
    bool in_flight, stopping;
    uint64_t layers;                // signature of the page's layers at the last snapshot
    double last_shot, pointer_until;
    uint64_t pointer_key;           // where and which pointer was last drawn (0 = none)
    CGImageRef page;                // the last snapshot, to redraw the pointer without another
    int shots;
};

// The log goes to the player, which may be gone once stop() returned: stop clears it, readers load it atomically.
#define say(c, level, ...) suisui_log(__atomic_load_n(&(c)->log, __ATOMIC_ACQUIRE), (c)->log_ctx, level, __VA_ARGS__)

static double now(void) { return CFAbsoluteTimeGetCurrent(); }

static WKWebView *find_webview(NSView *v)
{
    if ([v isKindOfClass:[WKWebView class]]) return (WKWebView *)v;
    for (NSView *s in v.subviews) {
        WKWebView *w = find_webview(s);
        if (w) return w;
    }
    return nil;
}

// The app's page: the web view in its largest visible window.
static WKWebView *app_webview(void)
{
    WKWebView *best = nil;
    double area = 0;
    for (NSWindow *w in NSApp.windows) {
        if (!w.visible) continue;
        WKWebView *v = find_webview(w.contentView);
        double a = w.frame.size.width * w.frame.size.height;
        if (v && a > area) { best = v; area = a; }
    }
    return best;
}

// The page goes "hidden" and freezes (timers once a second, no animation) under the cover; WebKit's own switch
// keeps it live.
static bool set_occlusion_detection(WKWebView *v, bool on, bool *was)
{
    SEL get = NSSelectorFromString(@"_windowOcclusionDetectionEnabled");
    SEL set = NSSelectorFromString(@"_setWindowOcclusionDetectionEnabled:");
    if (![v respondsToSelector:get] || ![v respondsToSelector:set]) return false;
    if (was) *was = ((BOOL (*)(id, SEL))objc_msgSend)(v, get);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(v, set, on);
    // The switch alone leaves an already covered page hidden until its window changes: tell WebKit it did.
    if (v.window)
        [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidChangeOcclusionStateNotification
                                                          object:v.window];
    return true;
}

// WebKit builds the page's layers in this process: their contents and geometry change exactly when the page draws
// something new, so watching them costs nothing, where a snapshot repaints the whole page. Animations are left out:
// a snapshot paints their end state, which shows in the layers' values as they start.
static uint64_t mix(uint64_t h, uint64_t v) { return (h ^ v) * 1099511628211ull; }
static uint64_t layer_signature(CALayer *l)
{
    uint64_t h = 1469598103934665603ull;
    h = mix(h, (uint64_t)(uintptr_t)(__bridge void *)l.contents);
    h = mix(h, (uint64_t)(uintptr_t)(__bridge void *)l);
    CGRect f = l.frame;
    double geo[6] = {f.origin.x, f.origin.y, f.size.width, f.size.height, l.opacity, l.hidden};
    for (int i = 0; i < 6; i++) { uint64_t b; memcpy(&b, &geo[i], 8); h = mix(h, b); }
    CATransform3D t = l.transform;
    const uint64_t *tw = (const uint64_t *)&t;
    for (size_t i = 0; i < sizeof(t) / 8; i++) h = mix(h, tw[i]);
    for (CALayer *s in l.sublayers) h = mix(h, layer_signature(s));
    return h;
}

struct pointer { CGImageRef image; CGRect rect; };   // rect in tunnel pixels, top-left origin

// The pixels of a snapshot already in the tunnel's size and format, without copying them; NULL otherwise.
static CFDataRef as_is(CGImageRef page)
{
    if (CGImageGetWidth(page) != TW || CGImageGetHeight(page) != TH || CGImageGetBitsPerPixel(page) != 32 ||
        CGImageGetBytesPerRow(page) != (size_t)TW * 4 || CGImageGetAlphaInfo(page) != kCGImageAlphaPremultipliedFirst ||
        (CGImageGetBitmapInfo(page) & kCGBitmapByteOrderMask) != kCGBitmapByteOrder32Little)
        return NULL;
    CFStringRef space = CGColorSpaceCopyName(CGImageGetColorSpace(page));
    bool srgb = space && CFEqual(space, kCGColorSpaceSRGB);
    if (space) CFRelease(space);
    if (!srgb) return NULL;
    CFDataRef d = CGDataProviderCopyData(CGImageGetDataProvider(page));
    if (d && CFDataGetLength(d) < (CFIndex)TW * TH * 4) { CFRelease(d); d = NULL; }
    return d;
}

// Where two images differ, as x0, y0, x1, y1 (empty when they don't).
static void difference(const uint8_t *a, const uint8_t *b, int r[4])
{
    const size_t row = (size_t)TW * 4;
    int y0 = 0, y1 = TH;
    while (y0 < TH && !memcmp(a + y0 * row, b + y0 * row, row)) y0++;
    if (y0 == TH) { r[0] = r[1] = r[2] = r[3] = 0; return; }
    while (y1 > y0 && !memcmp(a + (y1 - 1) * row, b + (y1 - 1) * row, row)) y1--;
    int x0 = TW, x1 = 0;
    for (int y = y0; y < y1; y++) {
        const uint32_t *p = (const uint32_t *)(a + y * row), *q = (const uint32_t *)(b + y * row);
        int l = 0, h = TW;
        while (l < x0 && p[l] == q[l]) l++;
        while (h > x1 && h > l && p[h - 1] == q[h - 1]) h--;
        if (l < x0) x0 = l;
        if (h > x1) x1 = h;
    }
    r[0] = x0 & ~1; r[1] = y0; r[2] = MIN(TW, (x1 + 1) & ~1); r[3] = y1;
}

// The page (and the pointer) as the tunnel's overlay, published if it differs from what callers have.
static void convert(struct suisui_overlay *c, CGImageRef page, struct pointer ptr)
{
    CFDataRef data = ptr.image ? NULL : as_is(page);
    const uint8_t *px;
    uint8_t *mine = c->own[c->own[0] == c->front ? 1 : 0];
    if (data) {
        px = CFDataGetBytePtr(data);
    } else {
        // The page keeps its own aspect ratio, centred in the tunnel raster.
        double s = MIN((double)TW / CGImageGetWidth(page), (double)TH / CGImageGetHeight(page));
        int fw = (int)(CGImageGetWidth(page) * s) & ~1, fh = (int)(CGImageGetHeight(page) * s) & ~1;
        int fx = ((TW - fw) / 2) & ~1, fy = ((TH - fh) / 2) & ~1;
        memset(mine, 0, (size_t)TW * TH * 4);
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef ctx = CGBitmapContextCreate(mine, TW, TH, 8, (size_t)TW * 4, cs,
                                                 kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
        CGColorSpaceRelease(cs);
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        CGContextDrawImage(ctx, CGRectMake(fx, TH - fy - fh, fw, fh), page);
        if (ptr.image) {
            CGRect r = ptr.rect;
            r.origin.x = fx + r.origin.x * fw / TW;
            r.origin.y = TH - (fy + r.origin.y * fh / TH) - r.size.height;
            CGContextDrawImage(ctx, r, ptr.image);
        }
        CGContextRelease(ctx);
        px = mine;
    }
    int r[4];
    difference(c->front, px, r);
    if (r[2] <= r[0]) {
        if (data) CFRelease(data);
        return;
    }
    __block bool any = false;
    dispatch_apply(TH / 60, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^(size_t band) {
        const uint32_t *p = (const uint32_t *)(px + band * 60 * TW * 4);
        for (size_t i = 0; i < (size_t)TW * 60 && !any; i++)
            if (p[i] & 0xff000000u) { any = true; break; }
    });
    pthread_mutex_lock(&c->lock);
    CFDataRef old = c->front_data;
    c->front = px;
    c->front_data = data;
    c->visible = any;
    c->gen++;
    memcpy(c->dirty[c->gen % HISTORY], r, sizeof(r));
    pthread_mutex_unlock(&c->lock);
    if (old) CFRelease(old);
}

// The pointer while the user moves it, over the page: its rect in the page's own pixels scaled to the tunnel.
static struct pointer pointer_over(struct suisui_overlay *c, WKWebView *v, double t)
{
    struct pointer ptr = {0};
    if (t > c->pointer_until || !v.window) return ptr;
    NSPoint at = [v convertPoint:[v.window convertPointFromScreen:NSEvent.mouseLocation] fromView:nil];
    NSSize size = v.bounds.size;
    if (!v.isFlipped) at.y = size.height - at.y;
    if (at.x < 0 || at.y < 0 || at.x >= size.width || at.y >= size.height) return ptr;
    NSCursor *cursor = NSCursor.currentSystemCursor ?: NSCursor.arrowCursor;
    NSImage *img = cursor.image;
    NSPoint hot = cursor.hotSpot;
    // Tunnel pixels per page point, before convert() fits the page.
    double k = MIN(TW / size.width, TH / size.height);
    NSRect r = NSMakeRect(0, 0, img.size.width * k, img.size.height * k);
    ptr.image = [img CGImageForProposedRect:&r context:nil hints:nil];
    if (!ptr.image) return ptr;
    CGImageRetain(ptr.image);
    ptr.rect = CGRectMake((at.x - hot.x) * TW / size.width, (at.y - hot.y) * TH / size.height,
                          img.size.width * k, img.size.height * k);
    return ptr;
}

// Where the pointer would be drawn now, and with which image (0 = not drawn): a still pointer needs no new overlay.
static uint64_t pointer_key(struct suisui_overlay *c, WKWebView *v, double t)
{
    if (t > c->pointer_until || !v.window) return 0;
    NSPoint at = [v.window convertPointFromScreen:NSEvent.mouseLocation];
    uint64_t key = ((uint64_t)(uint32_t)lround(at.x) << 32) ^ (uint32_t)lround(at.y);
    return (key ^ (uint64_t)(uintptr_t)(__bridge void *)NSCursor.currentSystemCursor) | 1;
}

// Converts page (retained by the caller, released here) off the main thread, then lets the next tick run.
static void publish(struct suisui_overlay *c, WKWebView *v, CGImageRef page, double t)
{
    struct pointer ptr = pointer_over(c, v, t);
    c->pointer_key = pointer_key(c, v, t);
    if (c->page != page) {
        if (c->page) CGImageRelease(c->page);
        c->page = CGImageRetain(page);
    }
    dispatch_async(c->queue, ^{
        convert(c, page, ptr);
        CGImageRelease(page);
        if (ptr.image) CGImageRelease(ptr.image);
        dispatch_async(dispatch_get_main_queue(), ^{ c->in_flight = false; });
    });
}

static void tick(struct suisui_overlay *c)
{
    double t = now();
    WKWebView *v = (__bridge WKWebView *)c->webview;
    // A tick per frame: the timer's jitter must not make every other one look too early.
    if (c->in_flight || c->stopping || t - c->last_shot < MIN_GAP * 0.8) return;
    uint64_t layers = layer_signature(v.layer);
    bool page_changed = layers != c->layers || t - c->last_shot > CHECK_EVERY || !c->page;
    // The pointer alone: drawn again over the last snapshot, only when it moved, changed or must go.
    if (!page_changed) {
        if (c->page && pointer_key(c, v, t) != c->pointer_key) {
            c->in_flight = true;
            publish(c, v, CGImageRetain(c->page), t);
        }
        return;
    }
    c->in_flight = true;
    c->last_shot = t;
    c->layers = layers;
    WKSnapshotConfiguration *cfg = [WKSnapshotConfiguration new];
    cfg.afterScreenUpdates = NO;   // what the page shows now; waiting for its next paint doubles the time
    [v takeSnapshotWithConfiguration:cfg completionHandler:^(NSImage *img, NSError *error) {
        double done = now();
        CGImageRef page = img ? [img CGImageForProposedRect:NULL context:nil hints:nil] : NULL;
        if (!page || c->stopping) {
            c->in_flight = false;
            if (error) say(c, SUISUI_LOG_WARN, "page snapshot failed: %s", error.localizedDescription.UTF8String);
            return;
        }
        if (c->shots++ == 0)
            say(c, SUISUI_LOG_INFO, "showing the app's player over the film (%zux%zu snapshots, %.0f ms)",
                CGImageGetWidth(page), CGImageGetHeight(page), (done - t) * 1000);
        publish(c, v, CGImageRetain(page), done);
    }];
}

struct suisui_overlay *suisui_overlay_start(void (*log)(void *, int, const char *), void *log_ctx)
{
    struct suisui_overlay *c = calloc(1, sizeof(*c));
    c->log = log; c->log_ctx = log_ctx;
    pthread_mutex_init(&c->lock, NULL);
    c->own[0] = calloc((size_t)TW * TH, 4);
    c->own[1] = calloc((size_t)TW * TH, 4);
    c->front = c->own[0];
    c->queue = dispatch_queue_create("suisui.capture", DISPATCH_QUEUE_SERIAL);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (c->stopping) return;
        WKWebView *v = app_webview();
        if (!v) { say(c, SUISUI_LOG_WARN, "player controls: this app shows no web page"); return; }
        c->webview = (void *)CFBridgingRetain(v);
        if (!set_occlusion_detection(v, false, &c->occlusion_was))
            say(c, SUISUI_LOG_WARN, "player controls: this WebKit can't keep a covered page live");
        c->monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged
                                                           handler:^NSEvent *(NSEvent *e) {
            c->pointer_until = now() + POINTER_FOR;
            return e;
        }];
        c->timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(c->timer, DISPATCH_TIME_NOW, (uint64_t)(MIN_GAP * NSEC_PER_SEC), NSEC_PER_MSEC);
        dispatch_source_set_event_handler(c->timer, ^{ tick(c); });
        dispatch_resume(c->timer);
    });
    return c;
}

const uint8_t *suisui_overlay_lock(struct suisui_overlay *c, size_t *stride, uint64_t *gen)
{
    pthread_mutex_lock(&c->lock);
    if (stride) *stride = (size_t)TW * 4;
    if (gen) *gen = c->gen;
    return c->visible ? c->front : NULL;
}

void suisui_overlay_changed(struct suisui_overlay *c, uint64_t since, int rect[4])
{
    rect[0] = rect[1] = 0; rect[2] = TW; rect[3] = TH;
    if (!since || since > c->gen || c->gen - since >= HISTORY) return;
    int r[4] = {0};
    for (uint64_t g = since + 1; g <= c->gen; g++)
        suisui_rect_union(r, c->dirty[g % HISTORY]);
    memcpy(rect, r, sizeof(r));
}

void suisui_overlay_unlock(struct suisui_overlay *c)
{
    pthread_mutex_unlock(&c->lock);
}

void suisui_overlay_stop(struct suisui_overlay *c)
{
    if (c) __atomic_store_n(&c->log, NULL, __ATOMIC_RELEASE);
    if (!c) return;
    // The main thread owns the timer, the monitor and the web view, and frees c once no snapshot is pending. Never
    // waited for: the app's main thread may be the one tearing mpv down.
    __block void (^reap)(void);
    reap = ^{
        c->stopping = true;
        if (c->timer) { dispatch_source_cancel(c->timer); c->timer = NULL; }
        if (c->monitor) { [NSEvent removeMonitor:c->monitor]; c->monitor = nil; }
        if (c->webview) {
            set_occlusion_detection((__bridge WKWebView *)c->webview, c->occlusion_was, NULL);
            CFRelease(c->webview);
            c->webview = NULL;
        }
        if (c->in_flight) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC),
                                           dispatch_get_main_queue(), reap); return; }
        dispatch_sync(c->queue, ^{});
        if (c->page) CGImageRelease(c->page);
        if (c->front_data) CFRelease(c->front_data);
        free(c->own[0]);
        free(c->own[1]);
        pthread_mutex_destroy(&c->lock);
        free(c);
        reap = nil;
    };
    dispatch_async(dispatch_get_main_queue(), reap);
}
