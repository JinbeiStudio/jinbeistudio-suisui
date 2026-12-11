/* SPDX-License-Identifier: GPL-2.0-or-later */
// Subscribes to the display chip's per-frame info (as QuartzCore's IOMFBServer does) on the external display while a
// background thread swaps one passthrough frame at 24 fps; prints the first dictionaries and the timing they give.
// Usage: frameinfo <frame.bgra> [seconds]
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOSurface/IOSurface.h>
#include <mach/mach_time.h>
typedef void *IOMFBRef;
extern IOReturn IOMobileFramebufferOpen(io_service_t, task_port_t, uint32_t, IOMFBRef *);
// Variadic: a NULL-terminated list of frame-info key names follows (QuartzCore passes an empty list).
extern IOReturn IOMobileFramebufferFrameInfo(IOMFBRef, void *callback, void *ctx, uint32_t enable, ...);
extern CFRunLoopSourceRef IOMobileFramebufferGetRunLoopSource(IOMFBRef, uint32_t);
extern const char **IOMobileFramebufferSupportedFrameInfo(IOMFBRef);
extern IOReturn IOMobileFramebufferSwapBegin(IOMFBRef, int *);
extern IOReturn IOMobileFramebufferSwapSetLayer(IOMFBRef, uint32_t, IOSurfaceRef, CGRect, CGRect, uint32_t);
extern IOReturn IOMobileFramebufferSwapEnd(IOMFBRef);
extern IOReturn IOMobileFramebufferSwapSetTimestamps(IOMFBRef, const uint32_t *, const uint64_t *, uint32_t);
// Latest real refresh seen (Presentation_time, host ticks) and the measured period; written by the frame-info callback.
static _Atomic uint64_t last_pres, period_ticks;
static int held, shown, repeats, skips; static uint64_t last_issued;
static int calls;
static void cb(IOMFBRef fb, uint32_t type, CFDictionaryRef info, void *ctx) {
  calls++;
  NSDictionary *d = (__bridge NSDictionary *)info;
  uint64_t pt = [d[@"Presentation_time"] unsignedLongLongValue], dl = [d[@"Presentation_delta"] unsignedLongLongValue];
  if (dl > 900000 && dl < 1100000) period_ticks = dl;           // one refresh (24 MHz ticks)
  if (last_pres && dl > 1500000 && dl < 10000000) {             // more than 1.5 refreshes since the previous one
    held++;
    if (getenv("LISTEN")) printf("GAP %.1f ms at presentation #%d\n", dl / 24000.0, shown);
  }
  // Same Issued_time twice = the chip showed the previous swap again; a jump over 1.5 swap intervals = a swap never shown.
  uint64_t is = [d[@"Issued_time"] unsignedLongLongValue];
  if (getenv("RAW")) printf("RAW %u %llu %llu %llu %llu %llu %llu\n", type, mach_absolute_time(), pt, dl, is, [d[@"Layer_0_CRC"] unsignedLongLongValue],
                            [d[@"Requested_presentation"] unsignedLongLongValue]);
  if (last_issued && last_pres) {
    if (is == last_issued) { repeats++; if (getenv("LISTEN")) printf("REPEAT at presentation #%d\n", shown); }
    else if (is - last_issued > 1500000 && is - last_issued < 10000000) {
      skips++; if (getenv("LISTEN")) printf("SKIP %.1f ms between issued swaps at presentation #%d\n", (is - last_issued) / 24000.0, shown); }
  }
  last_issued = is;
  if (last_pres) shown++;
  last_pres = pt;
  if (getenv("QUIET")) return;
  if (calls <= 4 || calls % 48 == 0) printf("frame info #%d type %u at %llu: %s\n", calls, type, mach_absolute_time(),
                                          [[(__bridge NSDictionary *)info description] UTF8String]);
}
int main(int argc, char **argv) { @autoreleasepool { setvbuf(stdout, NULL, _IONBF, 0);
  NSData *px = [NSData dataWithContentsOfFile:@(argv[1]) options:NSDataReadingMappedAlways error:nil];
  double secs = argc > 2 ? atof(argv[2]) : 4;
  IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth:@3840,(id)kIOSurfaceHeight:@2160,
    (id)kIOSurfaceBytesPerElement:@4,(id)kIOSurfaceBytesPerRow:@(15360),(id)kIOSurfacePixelFormat:@(0x3d3d3d31),(id)kIOSurfaceCacheMode:@(0x700)});
  IOSurfaceLock(s,0,NULL); memcpy(IOSurfaceGetBaseAddress(s), px.bytes, 3840*2160*4); IOSurfaceUnlock(s,0,NULL);
  io_iterator_t it; IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleCLCD2"), &it);
  io_service_t sv; IOMFBRef fb = NULL;
  while ((sv = IOIteratorNext(it))) { CFTypeRef e = IORegistryEntryCreateCFProperty(sv, CFSTR("external"), NULL, 0);
    if (e == kCFBooleanTrue && !fb) IOMobileFramebufferOpen(sv, mach_task_self(), 0, &fb); if (e) CFRelease(e); }
  if (!fb) { puts("no external framebuffer"); return 1; }
  CFRunLoopSourceRef src = IOMobileFramebufferGetRunLoopSource(fb, 3);
  if (src) CFRunLoopAddSource(CFRunLoopGetCurrent(), src, kCFRunLoopDefaultMode);
  const char **keys = IOMobileFramebufferSupportedFrameInfo(fb);
  static const char *k[12]; static int nk;
  for (int i = 0; keys && keys[i] && nk < 11; i++) { printf("supported key: %s\n", keys[i]); k[nk++] = keys[i]; }
  IOReturn fr = IOMobileFramebufferFrameInfo(fb, cb, NULL, nk, k[0], k[1], k[2], k[3], k[4], k[5], k[6], k[7], k[8], k[9],
                                             k[10], NULL);
  printf("run loop source %p, FrameInfo enable (%d keys) 0x%x\n", src, nk, fr);
  // RESUB=1: subscribe again every 0.5 s, in case another client (WindowServer) takes the subscription back.
  if (getenv("RESUB")) {
    __block int resubs = 0;
    [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
      IOReturn r2 = IOMobileFramebufferFrameInfo(fb, cb, NULL, nk, k[0], k[1], k[2], k[3], k[4], k[5], k[6], k[7], k[8],
                                                 k[9], k[10], NULL);
      if (++resubs <= 2) printf("resubscribe 0x%x (callbacks so far %d)\n", r2, calls);
    }];
  }
  if (!getenv("LISTEN")) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
    CGRect r = CGRectMake(0, 0, 3840, 2160);
    bool pace = getenv("PACE") != NULL;
    uint64_t target = 0;
    for (int k = 0; k < secs * 24; k++) {
      if (pace && last_pres && period_ticks) {
        uint64_t per = period_ticks, now = mach_absolute_time();
        if (!target) target = last_pres + 2 * per;
        else target += per;
        while (target < now + per / 4) target += per;            // never ask for a refresh that is about to pass
        uint64_t submit_at = target - per / 2;
        if (submit_at > now) mach_wait_until(submit_at);
      }
      int tok; IOMobileFramebufferSwapBegin(fb, &tok); IOMobileFramebufferSwapSetLayer(fb, 0, s, r, r, 0);
      for (uint32_t q = 1; q < 4; q++) IOMobileFramebufferSwapSetLayer(fb, q, NULL, CGRectZero, CGRectZero, 0);
      if (pace && target) { uint32_t kind = 1; IOMobileFramebufferSwapSetTimestamps(fb, &kind, &target, 1); }
      IOReturn er = IOMobileFramebufferSwapEnd(fb);
      if (k < 2 || er) printf("swap %d end 0x%x\n", k, er);
      if (!pace || !target) usleep(41667);
    }
  });
  CFRunLoopRunInMode(kCFRunLoopDefaultMode, secs + 0.5, false);
  printf("%d frame info callbacks, %d shown, %d held (gap over 1.5 refreshes), %d repeats, %d skips, period %llu ticks\n",
         calls, shown, held, repeats, skips,
         (unsigned long long)period_ticks);
  IOMobileFramebufferFrameInfo(fb, NULL, NULL, 0, NULL);
}}
