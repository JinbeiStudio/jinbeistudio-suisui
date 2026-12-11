/* SPDX-License-Identifier: GPL-2.0-or-later */
// TV test for TV-led Dolby Vision without WindowServer: shows a tunnel frame (3840x2160 BGRA, metadata embedded by
// embedmd.py) by swapping it straight to the external display chip, one full-screen layer, every ~16 ms.
// Logs every IOMFB return code, and the link CRC (IOAV) before and during the swap.
// Usage: dvswap <frames.bgra> [seconds] [flags]   (Mac in DolbyVision mode first; run blackcover alongside so
// WindowServer stays idle). Proven on the built-in screen Dec 9: passthrough accepted, DCP logs dithering off.
// Risk: a refused or malformed swap may blank the screen until WindowServer redraws; worst case a DCP panic.
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOSurface/IOSurface.h>
#include <mach/mach_time.h>
typedef void *IOMFBRef; typedef void *IOAVRef;
extern IOReturn IOMobileFramebufferOpenByName(CFStringRef, IOMFBRef *);
extern IOReturn IOMobileFramebufferOpen(io_service_t, task_port_t, uint32_t, IOMFBRef *);
extern IOReturn IOMobileFramebufferGetDisplaySize(IOMFBRef, CGSize *);
extern IOReturn IOMobileFramebufferEnableDisableDithering(IOMFBRef, bool);
extern IOReturn IOMobileFramebufferSwapBegin(IOMFBRef, int *);
extern IOReturn IOMobileFramebufferSwapSetLayer(IOMFBRef, uint32_t, IOSurfaceRef, CGRect, CGRect, uint32_t);
extern IOReturn IOMobileFramebufferSwapEnd(IOMFBRef);
extern IOReturn IOMobileFramebufferSwapWait(IOMFBRef, int, int);
extern IOReturn IOMobileFramebufferSwapSetEventWait(IOMFBRef, uint32_t, void *, uint64_t);
// Swap timestamps: kinds 1-7 fill seven 64-bit fields of the swap request (mach ticks, converted by the library).
extern IOReturn IOMobileFramebufferAnnounceNextSwapTimestamp(IOMFBRef, uint64_t);
extern IOReturn IOMobileFramebufferSwapSetTimestamps(IOMFBRef, const uint32_t *kinds, const uint64_t *values, uint32_t count);
extern IOAVRef IOAVControllerCreateWithService(CFAllocatorRef, io_service_t);
extern IOReturn IOAVControllerGetCRCData(IOAVRef, uint32_t, void *);

static void crc(const char *when) {
  io_iterator_t it; IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVControllerProxy"), &it);
  io_service_t s; while ((s = IOIteratorNext(it))) {
    IOAVRef c = IOAVControllerCreateWithService(kCFAllocatorDefault, s); uint8_t b[16] = {0};
    IOReturn r = c ? IOAVControllerGetCRCData(c, 0, b) : -1;
    printf("crc %s: 0x%x ", when, r); for (int i = 0; i < 16; i++) printf("%02x", b[i]); puts("");
  }
}

// The external framebuffer: the AppleCLCD2 whose "external" property is Yes.
static IOMFBRef openExternal(void) {
  io_iterator_t it; IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleCLCD2"), &it);
  io_service_t s; IOMFBRef fb = NULL;
  while ((s = IOIteratorNext(it))) {
    CFTypeRef ext = IORegistryEntryCreateCFProperty(s, CFSTR("external"), kCFAllocatorDefault, 0);
    if (ext == kCFBooleanTrue) { IOReturn r = IOMobileFramebufferOpen(s, mach_task_self(), 0, &fb); printf("open external 0x%x\n", r); }
    if (ext) CFRelease(ext);
  }
  return fb;
}

extern IOReturn IOMobileFramebufferGetMainDisplay(IOMFBRef *);

static IOSurfaceRef makeSurface(void) {
  const char *pf = getenv("PF");
  return IOSurfaceCreate((__bridge CFDictionaryRef)@{
    (id)kIOSurfaceWidth: @3840, (id)kIOSurfaceHeight: @2160, (id)kIOSurfaceBytesPerElement: @4,
    (id)kIOSurfaceBytesPerRow: @(3840 * 4),
    // '===1' = DCP passthrough (8-bit RGB tunnel, no colour stage, dithering off); PF=ARGB for a processed control.
    (id)kIOSurfacePixelFormat: @(pf ? (uint32_t)pf[0] << 24 | pf[1] << 16 | pf[2] << 8 | pf[3] : '===1'),
    // The kernel maps only real-time-cache surfaces for display fetch (else kIOReturnBadMedia).
    (id)kIOSurfaceCacheMode: @(0x700),
    // PREALLOC=1 (experiment): ask IOSurface to allocate and prefetch every page up front.
    @"IOSurfacePreallocPages": @(getenv("PREALLOC") != NULL), @"IOSurfacePrefetchPages": @(getenv("PREALLOC") != NULL)});
}

// A file of one or more 3840x2160 BGRA frames (cb1-tunnel output) is played in a loop at FPS (default 24).
// INTERNAL=1 plays on the built-in screen instead, scaled, for a timing dry run (needs PF=ARGB: passthrough can't scale).
int main(int argc, char **argv) { @autoreleasepool { setvbuf(stdout, NULL, _IONBF, 0);
  if (argc < 2) { puts("usage: dvswap <frames.bgra> [seconds] [flags]"); return 1; }
  double secs = argc > 2 ? atof(argv[2]) : 20; uint32_t flags = argc > 3 ? (uint32_t)strtoul(argv[3], NULL, 0) : 0;
  double fps = getenv("FPS") ? atof(getenv("FPS")) : 24;
  const size_t FB = 3840 * 2160 * 4;
  NSData *file = [NSData dataWithContentsOfFile:@(argv[1]) options:NSDataReadingMappedAlways error:nil];
  if (!file || file.length < FB || file.length % FB) { puts("expected 3840x2160 BGRA frame(s)"); return 1; }
  size_t frames = file.length / FB;
  // Every frame preloaded into its own display surface: copying 33 MB per frame during playback can't hold 24 fps.
  IOSurfaceRef *surf = calloc(frames, sizeof(*surf));
  for (size_t i = 0; i < frames; i++) {
    surf[i] = makeSurface(); if (!surf[i]) { printf("surface %zu failed\n", i); return 1; }
    IOSurfaceLock(surf[i], 0, NULL); memcpy(IOSurfaceGetBaseAddress(surf[i]), (const uint8_t *)file.bytes + i * FB, FB);
    IOSurfaceUnlock(surf[i], 0, NULL);
  }
  // USECOUNT=1 (experiment): mark every surface in use, as Apple's compositor does for surfaces it keeps.
  if (getenv("USECOUNT")) for (size_t i = 0; i < frames; i++) IOSurfaceIncrementUseCount(surf[i]);
  printf("%zu frame(s) loaded\n", frames);

  BOOL internal = getenv("INTERNAL") != NULL;
  IOMFBRef fb = NULL;
  if (internal) printf("open built-in 0x%x\n", IOMobileFramebufferGetMainDisplay(&fb)); else fb = openExternal();
  if (!fb) { puts("no framebuffer"); return 1; }
  CGSize sz = {0}; printf("size 0x%x %.0fx%.0f, %zu frame(s) at %.3f fps\n", IOMobileFramebufferGetDisplaySize(fb, &sz),
                          sz.width, sz.height, frames, fps);
  printf("dither off 0x%x\n", IOMobileFramebufferEnableDisableDithering(fb, false));
  crc("before");
  // FENCE=1 (experiment): each swap waits on a shared event (already signalled), the way Apple's compositor submits
  // swaps behind a GPU fence; the kernel then maps the surface on its asynchronous path.
  id fence = nil;
  if (getenv("FENCE")) {
    fence = [[NSClassFromString(@"IOSurfaceSharedEvent") alloc] init];
    printf("fence event %s\n", fence ? "created" : "unavailable");
  }
  uint64_t fence_value = 0;
  uint64_t *shown_mark = NULL;
  // Same metric as the player: a separate queue records when each swap is shown; gaps over 55 ms = held frames.
  dispatch_queue_t meter = dispatch_queue_create("meter", DISPATCH_QUEUE_SERIAL);
  __block double shown_last = 0; __block int shown = 0, held = 0; __block double held_max = 0;
  CGRect src = CGRectMake(0, 0, 3840, 2160), dst = internal ? CGRectMake(0, 0, sz.width, sz.height) : src;
  mach_timebase_info_data_t tb; mach_timebase_info(&tb);
  uint64_t period = (uint64_t)(1e9 / fps * tb.denom / tb.numer), t0 = mach_absolute_time();
  uint64_t total = (uint64_t)(secs * fps); int late = 0; double worst = 0;
  for (uint64_t n = 0; n < total; n++) {
    IOSurfaceRef s = surf[n % frames];
    uint64_t due = t0 + n * period, now = mach_absolute_time();
    if (now < due) mach_wait_until(due);
    else { double ms = (now - due) * tb.numer / tb.denom / 1e6; if (ms > 2) late++; if (ms > worst) worst = ms; }
    // ANNOUNCE=next: tell the chip when the next swap will come (one period from now), as macOS's compositor does.
    if (getenv("ANNOUNCE")) {
      IOReturn a = IOMobileFramebufferAnnounceNextSwapTimestamp(fb, mach_absolute_time() + period);
      if (n < 2) printf("announce 0x%x\n", a);
    }
    if (getenv("LOGT")) printf("SUBMIT %llu %llu\n", n, mach_absolute_time());
    int token = -1; IOReturn b = IOMobileFramebufferSwapBegin(fb, &token);
    IOReturn l = IOMobileFramebufferSwapSetLayer(fb, 0, s, src, dst, flags);
    if (fence && !l) {
      fence_value++;
      [fence setValue:@(fence_value) forKey:@"signaledValue"];
      l = IOMobileFramebufferSwapSetEventWait(fb, 0, (__bridge void *)fence, fence_value);
      if (n < 2) printf("event wait 0x%x\n", l);
    }
    // A passthrough layer must be the only one enabled.
    for (uint32_t k = 1; k < 4 && !l; k++) l = IOMobileFramebufferSwapSetLayer(fb, k, NULL, CGRectZero, CGRectZero, 0);
    // TS=ca: like QuartzCore's IOMFBDisplay::finish_update, kind 1 alone = the target presentation time (the refresh after
    // the previous shown swap) minus 1/8 period.
    if (getenv("TS") && !strcmp(getenv("TS"), "ca") && !l) {
      static uint64_t last_shown_mach = 0;
      if (last_shown_mach) {
        uint64_t target = last_shown_mach + period - period / 8;
        uint32_t kind = 1;
        l = IOMobileFramebufferSwapSetTimestamps(fb, &kind, &target, 1);
        if (n < 3) printf("ca timestamp 0x%x\n", l);
      }
      shown_mark = &last_shown_mach;
    } else
    // TS=now: kinds 1-7 all = now (Asahi: equal values unlocked proper pacing); TS=target: kind 1 = now, others = the
    // refresh after this frame's slot.
    if (getenv("TS") && !l) {
      uint64_t tnow = mach_absolute_time(), target = due + period;
      uint32_t kinds[7] = {1, 2, 3, 4, 5, 6, 7};
      uint64_t vals[7];
      for (int k = 0; k < 7; k++) vals[k] = (!strcmp(getenv("TS"), "now") || k == 0) ? tnow : target;
      l = IOMobileFramebufferSwapSetTimestamps(fb, kinds, vals, 7);
      if (n < 2) printf("timestamps 0x%x\n", l);
    }
    IOReturn e = IOMobileFramebufferSwapEnd(fb);
    // WAIT=<timeout>: wait for the chip to take this swap and report how long that took (pacing experiment).
    if (getenv("WAIT") && !b && !l && !e) {
      uint64_t w0 = mach_absolute_time();
      IOReturn w = IOMobileFramebufferSwapWait(fb, token, atoi(getenv("WAIT")));
      if (shown_mark) *shown_mark = mach_absolute_time();
      double wms = (mach_absolute_time() - w0) * tb.numer / tb.denom / 1e6;
      if (getenv("LOGT")) printf("WAITED %llu %llu\n", n, mach_absolute_time());
      if (n < 12 || wms > 55) printf("swap %llu wait 0x%x took %.2f ms%s\n", n, w, wms, wms > 55 ? " HELD" : "");
    }
    if (!b && !l && !e) {
      int tok = token;
      dispatch_async(meter, ^{
        if (IOMobileFramebufferSwapWait(fb, tok, 1)) return;
        double at = mach_absolute_time() * tb.numer / (double)tb.denom / 1e6;
        if (shown_last) { double d = at - shown_last; if (d > 55) { held++; if (d > held_max) held_max = d; } }
        shown_last = at; shown++;
      });
    }
    if (n < 2 || b || l || e) printf("swap %llu: begin 0x%x id %d, layer 0x%x, end 0x%x\n", n, b, token, l, e);
    if (b || l || e) break;
    if (n == 48) crc("during");
  }
  double took = (mach_absolute_time() - t0) * tb.numer / tb.denom / 1e9;
  printf("dither on 0x%x\n", IOMobileFramebufferEnableDisableDithering(fb, true));
  dispatch_sync(meter, ^{});
  printf("shown %d, held for 2+ refreshes %d (max gap %.1f ms)\n", shown, held, held_max);
  printf("%llu frames in %.2f s (%.2f fps), %d late by >2 ms, worst %.1f ms\n", total, took, total / took, late, worst);
}}
