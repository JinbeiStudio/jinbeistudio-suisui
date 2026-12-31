/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Functional tests for the WebKit overlay plug-in: a transparent web page under an opaque cover window, as in an app
 * during a TV-led film. Checks transparency, that the covered page stays live, that it is snapshotted only when it
 * changes, the changed part, that animations and glass reach the film, where the page's glass is, and that stopping gives the page and its window
 * back. SUISUI_SNAPSHOTS=1 tests the fallback, which has neither. Exit 77 without a window server, or behind a locked screen.
 * Usage: webkit_test <libsuisui-webkit.dylib>. */
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#include <assert.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include "suisui_overlay.h"

static suisui_overlay_lock_fn lock_;
static suisui_overlay_changed_fn changed_;
static suisui_overlay_unlock_fn unlock_;
static suisui_overlay_stop_fn stop_;
static suisui_overlay_glass_fn glass_;

static int snapshots;
static IMP real_snapshot;
static void counted_snapshot(id self, SEL cmd, id cfg, id handler)
{
    snapshots++;
    ((void (*)(id, SEL, id, id))real_snapshot)(self, cmd, cfg, handler);
}

static void spin(double seconds)
{
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static NSString *eval(WKWebView *v, NSString *js)
{
    __block NSString *result = nil;
    [v evaluateJavaScript:js completionHandler:^(id r, NSError *e) { result = r ? [r description] : @"error"; }];
    for (int i = 0; i < 100 && !result; i++) spin(0.02);
    return result;
}

// The overlay's pixel at a point of the page, given in page fractions (the page is fitted into 3840x2160).
static void pixel(struct suisui_overlay *o, double fx, double fy, uint8_t bgra[4])
{
    size_t stride;
    uint64_t gen;
    const uint8_t *px = lock_(o, &stride, &gen);
    assert(px);
    memcpy(bgra, px + (size_t)(fy * SUISUI_TUNNEL_H) * stride + (size_t)(fx * SUISUI_TUNNEL_W) * 4, 4);
    unlock_(o);
}

static uint64_t generation(struct suisui_overlay *o)
{
    size_t stride;
    uint64_t gen;
    lock_(o, &stride, &gen);
    unlock_(o);
    return gen;
}

// Waits for the overlay to report this many panes of glass: a slow Mac takes its time to draw the page.
static int panes(struct suisui_overlay *o, int want, struct suisui_glass g[SUISUI_MAX_GLASS])
{
    int n = 0;
    for (int i = 0; i < 100; i++) {
        size_t stride;
        uint64_t gen;
        n = lock_(o, &stride, &gen) ? glass_(o, g) : 0;
        unlock_(o);
        if (n == want) break;
        spin(0.1);
    }
    return n;
}

int main(int argc, char **argv) { @autoreleasepool {
    assert(argc == 2);
    NSDictionary *session = CFBridgingRelease(CGSessionCopyCurrentDictionary());
    if (!session) { puts("no window server"); return 77; }
    if ([session[@"CGSSessionScreenIsLocked"] boolValue]) { puts("the screen is locked: macOS draws no window"); return 77; }
    void *lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    assert(lib);
    suisui_overlay_start_fn start = (suisui_overlay_start_fn)dlsym(lib, "suisui_overlay_start");
    lock_ = (suisui_overlay_lock_fn)dlsym(lib, "suisui_overlay_lock");
    changed_ = (suisui_overlay_changed_fn)dlsym(lib, "suisui_overlay_changed");
    unlock_ = (suisui_overlay_unlock_fn)dlsym(lib, "suisui_overlay_unlock");
    stop_ = (suisui_overlay_stop_fn)dlsym(lib, "suisui_overlay_stop");
    glass_ = (suisui_overlay_glass_fn)dlsym(lib, "suisui_overlay_glass");
    assert(glass_ && start && lock_ && changed_ && unlock_ && stop_);
    Method m = class_getInstanceMethod([WKWebView class], @selector(takeSnapshotWithConfiguration:completionHandler:));
    real_snapshot = method_setImplementation(m, (IMP)counted_snapshot);

    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 240, 135)
                                              styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    // As an app's window: opaque, with a black video view behind the page.
    w.backgroundColor = NSColor.blackColor;
    NSView *video = [[NSView alloc] initWithFrame:w.contentView.bounds];
    video.wantsLayer = YES;
    video.layer.backgroundColor = NSColor.blackColor.CGColor;
    [w.contentView addSubview:video];
    WKWebView *v = [[WKWebView alloc] initWithFrame:w.contentView.bounds configuration:[WKWebViewConfiguration new]];
    [v setValue:@NO forKey:@"drawsBackground"];
    [w.contentView addSubview:v];
    bool window = !getenv("SUISUI_SNAPSHOTS");
    [w orderFrontRegardless];   // small, in the bottom-left corner: the test shows briefly on the screen
    NSWindow *cover = [[NSWindow alloc] initWithContentRect:NSMakeRect(-10, -10, 260, 155)
                                                  styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    cover.backgroundColor = NSColor.blackColor;
    cover.level = NSStatusWindowLevel;
    cover.ignoresMouseEvents = YES;
    [cover orderFrontRegardless];
    // Half-transparent white in the middle, a counter at the bottom left that ticks every second.
    [v loadHTMLString:@"<body style='margin:0;background:transparent;color:white;font:bold 12px sans-serif'>"
                      @"<div style='position:absolute;left:40%;top:40%;width:20%;height:20%;background:rgba(255,255,255,.5)'></div>"
                      @"<div id=t style='position:absolute;left:5%;bottom:10%'>0</div>"
                      @"<script>let n=0;setInterval(()=>t.textContent=++n,1000)</script></body>" baseURL:nil];
    spin(1.5);
    assert([eval(v, @"document.visibilityState") isEqual:@"hidden"]);   // what the cover does to an app's page

    struct suisui_overlay *o = start(NULL, NULL);
    assert(o);
    spin(1.5);
    // The covered page is live again, and its transparency survives: 50 % white stays 50 % white.
    assert([eval(v, @"document.visibilityState") isEqual:@"visible"]);
    uint8_t px[4];
    pixel(o, 0.5, 0.5, px);
    for (int k = 0; k < 4; k++) assert(px[k] >= 126 && px[k] <= 129);
    pixel(o, 0.02, 0.02, px);
    assert(!px[0] && !px[1] && !px[2] && !px[3]);

    // One snapshot per change of the page, not a stream of them: counted against the page's own ticks, since slow
    // virtual Macs tick far less than once a second.
    snapshots = 0;
    uint64_t g0 = generation(o);
    int t0 = eval(v, @"t.textContent").intValue;
    spin(4);
    uint64_t g1 = generation(o);
    int ticks = eval(v, @"t.textContent").intValue - t0;
    printf("in 4 s: %d ticks, %d snapshots, %llu new pictures\n", ticks, snapshots, (unsigned long long)(g1 - g0));
    assert(ticks >= 1 && g1 - g0 >= 1);               // the page is live and its changes reach the overlay
    assert(snapshots <= ticks + 2);                   // a periodic check may add one or two, never a stream
    // The changed part is the counter, near the bottom left, not the whole picture.
    size_t stride;
    uint64_t gen;
    int r[4];
    lock_(o, &stride, &gen);
    changed_(o, gen - 1, r);
    unlock_(o);
    assert(r[2] > r[0] && r[3] > r[1] && r[2] < SUISUI_TUNNEL_W / 2 && r[1] > SUISUI_TUNNEL_H / 2);
    // A page that stops changing stops costing snapshots (but for the occasional safety check).
    eval(v, @"for (let i = 1; i < 99999; i++) clearInterval(i)");
    spin(1);
    snapshots = 0;
    spin(2.5);
    assert(snapshots <= 1);
    assert(!window || !snapshots);

    // GitHub's virtual Macs hardly refresh their screen: animations and glass can't be seen there.
    bool drawn = !getenv("SUISUI_VIRTUAL_MAC") || g1 - g0 >= (uint64_t)ticks;
    if (!drawn) goto stop;

    // A fade shows its steps, and glass blurs the stripes behind it.
    eval(v, @"document.body.insertAdjacentHTML('beforeend', `<style>@keyframes f{from{opacity:0}to{opacity:1}}</style>"
            @"<div style='position:absolute;left:70%;top:40%;width:20%;height:20%;background:#fff;animation:f 1s linear infinite alternate'></div>"
            @"<div style='position:absolute;left:5%;top:5%;width:30%;height:30%;background:repeating-linear-gradient(90deg,#fff 0 4px,#000 4px 8px)'></div>"
            @"<div style='position:absolute;left:5%;top:5%;width:30%;height:30%;backdrop-filter:blur(20px)'></div>`)");
    spin(0.5);
    bool seen[256] = {false};
    int steps = 0;
    for (int i = 0; i < 100; i++) {
        spin(0.02);
        pixel(o, 0.8, 0.5, px);
        if (!seen[px[3]]) { seen[px[3]] = true; steps++; }
    }
    int low = 255, high = 0;
    for (int i = 0; i < 40; i++) {
        pixel(o, 0.17 + i * 0.001, 0.2, px);
        low = MIN(low, px[1]); high = MAX(high, px[1]);
    }
    printf("%s: %d steps of a fade, stripes under glass differ by %d\n", window ? "window" : "snapshots", steps, high - low);
    if (window) assert(steps >= 8 && high - low < 60);
    // The film can't be blurred by the page: the overlay says where the glass is, cut by what clips it, as it moves.
    eval(v, @"document.body.innerHTML = `<style>@keyframes m{from{transform:translateX(0)}to{transform:translateX(96px)}}</style>"
            @"<div style='position:absolute;left:24px;top:27px;width:48px;height:27px;overflow:hidden'>"
            @"<div style='width:96px;height:27px;background:#fff8;backdrop-filter:blur(6px) saturate(1.5)'></div></div>"
            @"<div style='position:absolute;left:24px;top:81px;width:24px;height:24px;border-radius:12px;opacity:.5;"
            @"background:#fff;backdrop-filter:blur(6px);animation:m 2s linear infinite alternate'></div>`");
    struct suisui_glass g[SUISUI_MAX_GLASS];
    assert(panes(o, 2, g) == 2);
    spin(0.5);
    float moved_from = 0, moved_to = 0, off = 0;
    for (int i = 0; i < 40; i++) {
        spin(0.02);
        const uint8_t *shot = lock_(o, &stride, &gen);
        assert(shot && glass_(o, g) == 2);
        assert(fabsf(g[0].x - 384) < 2 && fabsf(g[0].y - 432) < 2 && fabsf(g[0].w - 768) < 2 && fabsf(g[0].h - 432) < 2);
        assert(fabsf(g[0].blur - 96) < 1 && fabsf(g[0].saturation - 1.5f) < 0.01f && g[0].opacity == 1);
        assert(fabsf(g[1].radius - 192) < 2 && fabsf(g[1].opacity - 0.5f) < 0.01f);
        // Where the moving pane's own pixels start, against where it is said to be.
        const uint8_t *row = shot + (size_t)(g[1].y + g[1].h / 2) * stride;
        int left = 0;
        while (left < SUISUI_TUNNEL_W && row[left * 4 + 3] < 64) left++;
        off = MAX(off, fabsf(left - g[1].x));
        if (!i || g[1].x < moved_from) moved_from = g[1].x;
        moved_to = MAX(moved_to, g[1].x);
        unlock_(o);
    }
    // More round buttons than a player shows, uneven ones and pills included: each keeps its glass and its shape.
    eval(v, @"document.body.innerHTML = Array.from({length: 24}, (_, i) => `<div style='position:absolute;"
            @"left:${2 + i % 12 * 19}px;top:${20 + (i / 12 | 0) * 40}px;width:16px;height:${i % 2 ? 15.5 : 16}px;"
            @"border-radius:${i % 3 ? '50%' : '999px'};background:#fff4;backdrop-filter:blur(3px)'></div>`).join('')");
    int round = 0, buttons = panes(o, 24, g);
    for (int i = 0; i < buttons; i++) round += fabsf(g[i].radius - fminf(g[i].w, g[i].h) / 2) < 12;
    printf("%d of 24 buttons under glass, %d round\n", buttons, round);
    assert(buttons == 24 && round == 24);
    printf("glass followed over %.0f pixels, at most %.0f off\n", moved_to - moved_from, off);
    assert(!window || moved_to - moved_from > 100);
    assert(!window || (!w.opaque && video.layer.opacity == 0));

stop:
    stop_(o);
    spin(0.5);
    assert(w.opaque && [w.backgroundColor isEqual:NSColor.blackColor] && video.layer.opacity == 1);
    // The cover still hides the page: detection is back, so it goes hidden again.
    [cover orderOut:nil];
    [cover orderFrontRegardless];
    for (int i = 0; i < 100 && ![eval(v, @"document.visibilityState") isEqual:@"hidden"]; i++) spin(0.1);
    assert([eval(v, @"document.visibilityState") isEqual:@"hidden"]);
    if (!drawn) {
        printf("all but animations and glass passed: this virtual Mac showed %llu of %d changes\n", (unsigned long long)(g1 - g0), ticks);
        return 77;
    }
    puts("webkit overlay: all tests passed");
    return 0;
}}
