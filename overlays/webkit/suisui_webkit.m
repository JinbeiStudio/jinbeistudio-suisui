/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Suisui WebKit overlay plug-in (libsuisui-webkit.dylib): the app's own player as an overlay, as Kodi hands CB1 its
 * interface. Under the cover, takes the page's window as macOS draws it (animations and glass included; an app needs no
 * permission for its own window); a window in view, or a macOS without that call, gets WebKit's snapshots. Only when the
 * page's layers show it drew something new; fitted into the 3840x2160 tunnel raster as premultiplied BGRA.
 * Keeps the page live while the cover hides its window. The pointer is the session's (drawn by the engine). Needs the
 * process's main thread to run its run loop. Interface: include/suisui_overlay.h. */
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <objc/message.h>
#include <pthread.h>
#include <stdarg.h>
#include "suisui_overlay.h"

enum { TW = SUISUI_TUNNEL_W, TH = SUISUI_TUNNEL_H, HISTORY = 16 };

// At most 24 snapshots a second; one every few seconds regardless, in case a change got past the layer check.
static const double MIN_GAP = 1.0 / 24, CHECK_EVERY = 3.0;
// macOS draws a change a few refreshes after the layers show it: pictures go on this long after the last one.
static const double SETTLE = 0.12;

// Out of the SDK since macOS 15, still in the system.
typedef CGImageRef (*window_image_fn)(CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption);

// The page's panes of glass, in the tunnel raster.
struct panes { int count; struct suisui_glass at[SUISUI_MAX_GLASS]; };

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
    struct panes glass;             // of the front image
    uint64_t gen;
    // The last window picture before its colour conversion, and what own[] still misses of it (capture queue only).
    CFDataRef raw;
    CFTypeRef raw_space;
    int behind[2][4];
    int dirty[HISTORY][4];          // per generation: x0, y0, x1, y1 of what changed from the one before
    dispatch_queue_t queue;         // conversion, off the main thread
    dispatch_queue_t capture;       // window pictures, taken while the one before is still being converted
    // Main thread only.
    void *webview;                  // retained WKWebView
    bool occlusion_was;
    dispatch_source_t timer;
    bool in_flight, stopping;
    int converting;                 // pictures taken and not yet published
    uint64_t layers;                // signature of the page's layers at the last snapshot
    double last_shot, last_change;
    int shots;
    window_image_fn window_image;   // NULL: snapshots only
    void *cleared;                  // retained NSWindow whose backdrop is out of the way, with what to put back
    void *was_color, *was_layers, *was_opacity;
    bool was_opaque;
    _Atomic int failures;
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
// something new, so watching them costs nothing, where a snapshot repaints the whole page. A running animation is
// reported apart: a window's picture shows its steps, a snapshot only its end state.
static uint64_t mix(uint64_t h, uint64_t v) { return (h ^ v) * 1099511628211ull; }
static uint64_t layer_signature(CALayer *l, bool *animated)
{
    if (l.animationKeys.count) *animated = true;
    uint64_t h = 1469598103934665603ull;
    h = mix(h, (uint64_t)(uintptr_t)(__bridge void *)l.contents);
    h = mix(h, (uint64_t)(uintptr_t)(__bridge void *)l);
    CGRect f = l.frame;
    double geo[6] = {f.origin.x, f.origin.y, f.size.width, f.size.height, l.opacity, l.hidden};
    for (int i = 0; i < 6; i++) { uint64_t b; memcpy(&b, &geo[i], 8); h = mix(h, b); }
    CATransform3D t = l.transform;
    const uint64_t *tw = (const uint64_t *)&t;
    for (size_t i = 0; i < sizeof(t) / 8; i++) h = mix(h, tw[i]);
    for (CALayer *s in l.sublayers) h = mix(h, layer_signature(s, animated));
    return h;
}

static CALayer *shown(CALayer *l) { return l.presentationLayer ?: l; }

// A layer's corner radius. WebKit cuts some shapes (a round button of uneven size) with a mask instead: the radius is
// then where the straight part of its top or bottom edge starts.
static float corner_radius(CALayer *l)
{
    CALayer *mask = l.mask;
    if (l.cornerRadius > 0 || ![mask isKindOfClass:CAShapeLayer.class]) return l.cornerRadius;
    CGPathRef path = ((CAShapeLayer *)mask).path;
    if (!path) return 0;
    CGRect box = CGPathGetBoundingBox(path);
    __block CGFloat top = box.size.width / 2, bottom = top;
    CGPathApplyWithBlock(path, ^(const CGPathElement *e) {
        static const int last[] = {0, 0, 1, 2};
        if (e->type > kCGPathElementAddCurveToPoint) return;
        CGPoint p = e->points[last[e->type]];
        if (fabs(p.y - CGRectGetMinY(box)) < 0.01) top = MIN(top, p.x - box.origin.x);
        if (fabs(p.y - CGRectGetMaxY(box)) < 0.01) bottom = MIN(bottom, p.x - box.origin.x);
    });
    return MIN(MAX(top, bottom), box.size.height / 2);
}

// Panes of glass (CSS backdrop-filter) as they stand now, mid-animation included: WebKit makes each a layer whose
// filters say how it blurs. It can't blur the film, which isn't in the page, so the engine does.
static void find_glass(CALayer *l, CALayer *page, CGRect clip, float opacity, double k, double fx, double fy,
                       struct panes *out)
{
    CALayer *now = shown(l);
    opacity *= now.opacity;
    if (l.hidden || opacity < 0.004f) return;
    CGRect box = [now convertRect:now.bounds toLayer:page];
    if (l.masksToBounds) clip = CGRectIntersection(clip, box);
    float blur = 0, saturation = 1;
    if ([NSStringFromClass(l.class) containsString:@"Backdrop"])
        for (id f in l.filters) {
            @try {
                NSString *type = [f valueForKey:@"type"];
                if ([type isEqual:@"gaussianBlur"]) blur = [[f valueForKey:@"inputRadius"] floatValue];
                if ([type isEqual:@"colorSaturate"]) saturation = [[f valueForKey:@"inputAmount"] floatValue];
            } @catch (NSException *e) {}   // a filter without that key
        }
    CGRect r = CGRectIntersection(clip, box);
    if (blur > 0 && !CGRectIsEmpty(r) && out->count < SUISUI_MAX_GLASS)
        out->at[out->count++] = (struct suisui_glass){
            .x = fx + r.origin.x * k, .y = fy + r.origin.y * k, .w = r.size.width * k, .h = r.size.height * k,
            .radius = corner_radius(l) * k, .blur = blur * k, .saturation = saturation, .opacity = opacity};
    for (CALayer *s in l.sublayers) find_glass(s, page, clip, opacity, k, fx, fy, out);
}

static struct panes page_glass(WKWebView *v)
{
    struct panes p = {0};
    CGSize size = v.bounds.size;
    if (size.width <= 0 || size.height <= 0) return p;
    double k = MIN(TW / size.width, TH / size.height);
    CALayer *page = shown(v.layer);
    find_glass(v.layer, page, page.bounds, 1, k, (TW - size.width * k) / 2, (TH - size.height * k) / 2, &p);
    return p;
}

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
    enum { BANDS = 16, ROWS = TH / BANDS };
    const size_t row = (size_t)TW * 4;
    int parts[BANDS][4] = {{0}};
    int (*found)[4] = parts;
    dispatch_apply(BANDS, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t band) {
        int y0 = (int)band * ROWS, end = y0 + ROWS, y1 = end;
        while (y0 < end && !memcmp(a + y0 * row, b + y0 * row, row)) y0++;
        if (y0 == end) return;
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
        found[band][0] = x0 & ~1; found[band][1] = y0; found[band][2] = MIN(TW, (x1 + 1) & ~1); found[band][3] = y1;
    });
    memset(r, 0, 4 * sizeof(int));
    for (int i = 0; i < BANDS; i++) suisui_rect_union(r, parts[i]);
}

// Draws part of the tunnel raster from page, fitted into it with its aspect ratio kept, as sRGB; on several cores, as
// the colour conversion of a whole 4K picture takes longer than a film frame.
static void draw_part(uint8_t *to, CGImageRef page, const int part[4])
{
    double s = MIN((double)TW / CGImageGetWidth(page), (double)TH / CGImageGetHeight(page));
    int fw = (int)(CGImageGetWidth(page) * s) & ~1, fh = (int)(CGImageGetHeight(page) * s) & ~1;
    int fx = ((TW - fw) / 2) & ~1, fy = ((TH - fh) / 2) & ~1;
    int x0 = part[0], y0 = part[1], w = part[2] - x0, h = part[3] - y0;
    if (w <= 0 || h <= 0) return;
    enum { BANDS = 8 };
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    dispatch_apply(BANDS, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t b) {
        int top = y0 + h * (int)b / BANDS, rows = y0 + h * ((int)b + 1) / BANDS - top;
        if (!rows) return;
        uint8_t *px = to + ((size_t)top * TW + x0) * 4;
        for (int y = 0; y < rows; y++) memset(px + (size_t)y * TW * 4, 0, (size_t)w * 4);
        CGContextRef ctx = CGBitmapContextCreate(px, w, rows, 8, (size_t)TW * 4, cs,
                                                 kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        CGContextDrawImage(ctx, CGRectMake(fx - x0, top + rows - fy - fh, fw, fh), page);
        CGContextRelease(ctx);
    });
    CGColorSpaceRelease(cs);
}

// What changed in a window picture of the tunnel's size since the last one, before any conversion. False, and all of
// it, when it can't tell. Keeps the picture for the next time.
static bool raw_change(struct suisui_overlay *c, CGImageRef page, int r[4])
{
    r[0] = r[1] = 0; r[2] = TW; r[3] = TH;
    bool fits = CGImageGetWidth(page) == TW && CGImageGetHeight(page) == TH &&
                CGImageGetBitsPerPixel(page) == 32 && CGImageGetBytesPerRow(page) == (size_t)TW * 4;
    CFDataRef raw = fits ? CGDataProviderCopyData(CGImageGetDataProvider(page)) : NULL;
    if (raw && CFDataGetLength(raw) != (CFIndex)TW * TH * 4) { CFRelease(raw); raw = NULL; }
    CGColorSpaceRef space = CGImageGetColorSpace(page);
    bool known = raw && c->raw && space && c->raw_space && CFEqual(space, c->raw_space);
    if (known)
        difference(CFDataGetBytePtr(c->raw), CFDataGetBytePtr(raw), r);
    if (c->raw) CFRelease(c->raw);
    if (c->raw_space) CFRelease(c->raw_space);
    c->raw = raw;
    c->raw_space = raw && space ? CFRetain(space) : NULL;
    return known;
}

// The page as the tunnel's overlay, published if it differs from what callers have.
static void convert(struct suisui_overlay *c, CGImageRef page, bool window, struct panes glass)
{
    bool moved = memcmp(&glass, &c->glass, sizeof(glass)) != 0;
    CFDataRef data = window ? NULL : as_is(page);
    const uint8_t *px;
    bool known = false;
    int spare = c->own[0] == c->front ? 1 : 0, r[4] = {0, 0, TW, TH};
    if (data) {
        px = CFDataGetBytePtr(data);
    } else {
        if (window) known = raw_change(c, page, r);
        if (r[2] <= r[0] && !moved) return;
        // The spare image also misses what changed while the other one was being drawn.
        int part[4] = {r[0], r[1], r[2], r[3]};
        suisui_rect_union(part, c->behind[spare]);
        draw_part(c->own[spare], page, part);
        memset(c->behind[spare], 0, sizeof(c->behind[spare]));
        suisui_rect_union(c->behind[!spare], r);
        px = c->own[spare];
    }
    if (!window) {
        // Snapshots don't go through behind[]: the next window picture is drawn whole.
        if (c->raw) { CFRelease(c->raw); c->raw = NULL; }
        c->behind[0][0] = c->behind[0][1] = c->behind[1][0] = c->behind[1][1] = 0;
        c->behind[0][2] = c->behind[1][2] = TW;
        c->behind[0][3] = c->behind[1][3] = TH;
    }
    if (!known) difference(c->front, px, r);
    if (r[2] <= r[0]) {
        if (!moved) {
            if (data) CFRelease(data);
            return;
        }
        r[0] = r[1] = 0; r[2] = r[3] = 2;   // same pixels, but an empty change would mean all of them
    }
    __block bool any = glass.count > 0;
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
    c->glass = glass;
    c->gen++;
    memcpy(c->dirty[c->gen % HISTORY], r, sizeof(r));
    pthread_mutex_unlock(&c->lock);
    if (old) CFRelease(old);
}

// Converts page (retained by the caller, released here) off the main thread, then lets the next tick run.
static void publish(struct suisui_overlay *c, CGImageRef page, struct panes glass)
{
    dispatch_async(c->queue, ^{
        convert(c, page, false, glass);
        CGImageRelease(page);
        dispatch_async(dispatch_get_main_queue(), ^{ c->in_flight = false; });
    });
}

// Puts back what clear_backdrop took out of the way.
static void restore_backdrop(struct suisui_overlay *c)
{
    if (!c->cleared) return;
    NSWindow *w = CFBridgingRelease(c->cleared);
    NSArray<CALayer *> *layers = CFBridgingRelease(c->was_layers);
    NSArray<NSNumber *> *opacity = CFBridgingRelease(c->was_opacity);
    w.backgroundColor = CFBridgingRelease(c->was_color);
    w.opaque = c->was_opaque;
    for (NSUInteger i = 0; i < layers.count; i++) layers[i].opacity = opacity[i].floatValue;
    c->cleared = c->was_layers = c->was_opacity = c->was_color = NULL;
}

// An app's window is black behind its page, and has buttons of its own: only the page goes over the film.
static void clear_backdrop(struct suisui_overlay *c, WKWebView *v)
{
    NSWindow *w = v.window;
    if (c->cleared == (__bridge void *)w) return;
    restore_backdrop(c);
    NSMutableArray *layers = [NSMutableArray new], *opacity = [NSMutableArray new];
    for (NSView *inner = v; inner.superview; inner = inner.superview)
        for (NSView *s in inner.superview.subviews)
            if (s != inner && s.layer) {
                [layers addObject:s.layer];
                [opacity addObject:@(s.layer.opacity)];
                s.layer.opacity = 0;
            }
    c->was_color = (void *)CFBridgingRetain(w.backgroundColor);
    c->was_opaque = w.opaque;
    c->was_layers = (void *)CFBridgingRetain(layers);
    c->was_opacity = (void *)CFBridgingRetain(opacity);
    c->cleared = (void *)CFBridgingRetain(w);
    w.opaque = NO;
    w.backgroundColor = NSColor.clearColor;
}

static void first_shot(struct suisui_overlay *c, CGImageRef page, const char *kind, double since)
{
    if (c->shots++ == 0)
        say(c, SUISUI_LOG_INFO, "showing the app's player over the film (%zux%zu %s, %.0f ms)",
            CGImageGetWidth(page), CGImageGetHeight(page), kind, (now() - since) * 1000);
}

static void tick(struct suisui_overlay *c);

// The page's part of its window, as macOS draws it. Off the main thread, which the page's own work needs.
static void take_window(struct suisui_overlay *c, WKWebView *v, double t)
{
    NSWindow *w = v.window;
    CGWindowID number = (CGWindowID)w.windowNumber;
    NSRect page = [v convertRect:v.bounds toView:nil];
    NSSize size = w.frame.size;
    struct panes glass = page_glass(v);
    dispatch_async(c->capture, ^{
        CGImageRef whole = c->window_image(CGRectNull, kCGWindowListOptionIncludingWindow, number,
                                           kCGWindowImageBoundsIgnoreFraming | kCGWindowImageBestResolution);
        CGImageRef image = NULL;
        if (whole) {
            double k = CGImageGetWidth(whole) / size.width;
            CGRect part = CGRectMake(page.origin.x * k, (size.height - NSMaxY(page)) * k,
                                     page.size.width * k, page.size.height * k);
            CGRect all = CGRectMake(0, 0, CGImageGetWidth(whole), CGImageGetHeight(whole));
            // A page filling its window keeps the picture as it is, whose bytes can then be compared.
            image = CGRectContainsRect(CGRectIntegral(part), all) ? CGImageRetain(whole)
                                                                  : CGImageCreateWithImageInRect(whole, CGRectIntegral(part));
            CGImageRelease(whole);
        }
        c->failures = image ? 0 : c->failures + 1;
        dispatch_async(dispatch_get_main_queue(), ^{
            c->in_flight = false;
            if (image) {
                first_shot(c, image, "window", t);
                c->converting++;
                dispatch_async(c->queue, ^{
                    convert(c, image, true, glass);
                    CGImageRelease(image);
                    dispatch_async(dispatch_get_main_queue(), ^{ c->converting--; tick(c); });
                });
            }
            tick(c);   // macOS answers at its next refresh: waiting for the timer as well would miss every other one
        });
    });
}

static void tick(struct suisui_overlay *c)
{
    double t = now();
    WKWebView *v = (__bridge WKWebView *)c->webview;
    if (c->in_flight || c->converting > 1 || c->stopping) return;
    // Clearing the backdrop would show in a window the user can see.
    bool window = c->window_image && c->failures < 3 && v.window && v.window.windowNumber > 0 &&
                  !(v.window.occlusionState & NSWindowOcclusionStateVisible);
    if (window) clear_backdrop(c, v); else restore_backdrop(c);
    // A tick per frame: the timer's jitter must not make every other one look too early.
    double gap = window ? 1.0 / MIN(60, MAX(24, v.window.screen.maximumFramesPerSecond)) : MIN_GAP;
    if (t - c->last_shot < gap * 0.8) return;
    bool animated = false;
    uint64_t layers = layer_signature(v.layer, &animated);
    if (layers != c->layers || (window && animated)) c->last_change = t;
    bool settling = window && t - c->last_change < SETTLE;
    if (layers == c->layers && !settling && t - c->last_shot <= CHECK_EVERY && c->shots) return;
    c->in_flight = true;
    c->last_shot = t;
    c->layers = layers;
    if (window) { take_window(c, v, t); return; }
    WKSnapshotConfiguration *cfg = [WKSnapshotConfiguration new];
    cfg.afterScreenUpdates = NO;   // what the page shows now; waiting for its next paint doubles the time
    [v takeSnapshotWithConfiguration:cfg completionHandler:^(NSImage *img, NSError *error) {
        CGImageRef page = img ? [img CGImageForProposedRect:NULL context:nil hints:nil] : NULL;
        if (!page || c->stopping) {
            c->in_flight = false;
            if (error) say(c, SUISUI_LOG_WARN, "page snapshot failed: %s", error.localizedDescription.UTF8String);
            return;
        }
        first_shot(c, page, "snapshots", t);
        publish(c, CGImageRetain(page), page_glass(v));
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
    c->queue = dispatch_queue_create("suisui.convert", DISPATCH_QUEUE_SERIAL);
    c->capture = dispatch_queue_create("suisui.capture", DISPATCH_QUEUE_SERIAL);
    if (!getenv("SUISUI_SNAPSHOTS"))   // tests: WebKit's snapshots, as where macOS lacks the call
        c->window_image = (window_image_fn)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    dispatch_async(dispatch_get_main_queue(), ^{
        if (c->stopping) return;
        WKWebView *v = app_webview();
        if (!v) { say(c, SUISUI_LOG_WARN, "player controls: this app shows no web page"); return; }
        c->webview = (void *)CFBridgingRetain(v);
        if (!set_occlusion_detection(v, false, &c->occlusion_was))
            say(c, SUISUI_LOG_WARN, "player controls: this WebKit can't keep a covered page live");
        c->timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(c->timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 60, NSEC_PER_MSEC);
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

int suisui_overlay_glass(struct suisui_overlay *c, struct suisui_glass out[SUISUI_MAX_GLASS])
{
    memcpy(out, c->glass.at, sizeof(c->glass.at));
    return c->glass.count;
}

void suisui_overlay_unlock(struct suisui_overlay *c)
{
    pthread_mutex_unlock(&c->lock);
}

void suisui_overlay_stop(struct suisui_overlay *c)
{
    if (c) __atomic_store_n(&c->log, NULL, __ATOMIC_RELEASE);
    if (!c) return;
    // The main thread owns the timer and the web view, and frees c once no snapshot is pending. Never
    // waited for: the app's main thread may be the one tearing mpv down.
    __block void (^reap)(void);
    reap = ^{
        c->stopping = true;
        if (c->timer) { dispatch_source_cancel(c->timer); c->timer = NULL; }
        restore_backdrop(c);
        if (c->webview) {
            set_occlusion_detection((__bridge WKWebView *)c->webview, c->occlusion_was, NULL);
            CFRelease(c->webview);
            c->webview = NULL;
        }
        if (c->in_flight || c->converting) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC),
                                           dispatch_get_main_queue(), reap); return; }
        dispatch_sync(c->queue, ^{});
        if (c->front_data) CFRelease(c->front_data);
        if (c->raw) CFRelease(c->raw);
        if (c->raw_space) CFRelease(c->raw_space);
        free(c->own[0]);
        free(c->own[1]);
        pthread_mutex_destroy(&c->lock);
        free(c);
        reap = nil;
    };
    dispatch_async(dispatch_get_main_queue(), reap);
}
