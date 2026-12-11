/* SPDX-License-Identifier: MIT */
/* Functional tests for the WebKit overlay plug-in: a transparent web page under an opaque cover window, as in an app
 * during a TV-led film. Checks transparency, that the covered page stays live, that it is snapshotted only when it
 * changes, the changed part, and that stopping gives the page back to macOS. Exit 77 without a window server.
 * Usage: webkit_test <libsuisui-webkit.dylib>. MIT licence. */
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

int main(int argc, char **argv) { @autoreleasepool {
    assert(argc == 2);
    if (!CGSessionCopyCurrentDictionary()) { puts("no window server"); return 77; }
    void *lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    assert(lib);
    suisui_overlay_start_fn start = (suisui_overlay_start_fn)dlsym(lib, "suisui_overlay_start");
    lock_ = (suisui_overlay_lock_fn)dlsym(lib, "suisui_overlay_lock");
    changed_ = (suisui_overlay_changed_fn)dlsym(lib, "suisui_overlay_changed");
    unlock_ = (suisui_overlay_unlock_fn)dlsym(lib, "suisui_overlay_unlock");
    stop_ = (suisui_overlay_stop_fn)dlsym(lib, "suisui_overlay_stop");
    assert(start && lock_ && changed_ && unlock_ && stop_);
    Method m = class_getInstanceMethod([WKWebView class], @selector(takeSnapshotWithConfiguration:completionHandler:));
    real_snapshot = method_setImplementation(m, (IMP)counted_snapshot);

    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 240, 135)
                                              styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    w.opaque = NO;
    w.backgroundColor = NSColor.clearColor;
    WKWebView *v = [[WKWebView alloc] initWithFrame:w.contentView.bounds configuration:[WKWebViewConfiguration new]];
    [v setValue:@NO forKey:@"drawsBackground"];
    w.contentView = v;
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

    stop_(o);
    spin(0.5);
    // The cover still hides the page: detection is back, so it goes hidden again.
    [cover orderOut:nil];
    [cover orderFrontRegardless];
    spin(1);
    assert([eval(v, @"document.visibilityState") isEqual:@"hidden"]);
    puts("webkit overlay: all tests passed");
    return 0;
}}
