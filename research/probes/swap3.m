/* SPDX-License-Identifier: GPL-2.0-or-later */
// Experiment: DCP passthrough format '===3' (12-bit YCbCr 4:2:2, two planes), the route tvOS likely uses, where the
// display chip builds the HDMI tunnel itself. Unpacks our 8-bit tunnel frames (cb1-tunnel / engine-tunnel output) back
// into their 12-bit samples (metadata bits included) and swaps them on the external display at 24 fps.
// Usage: swap3 <frames.bgra> <frames to use> <seconds> [shift]   shift 4 = 12 bits at the top of 16 (default), 0 = bottom
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOSurface/IOSurface.h>
#include <mach/mach_time.h>
typedef void *IOMFBRef;
extern IOReturn IOMobileFramebufferOpen(io_service_t, task_port_t, uint32_t, IOMFBRef *);
extern IOReturn IOMobileFramebufferSwapBegin(IOMFBRef, int *);
extern IOReturn IOMobileFramebufferSwapSetLayer(IOMFBRef, uint32_t, IOSurfaceRef, CGRect, CGRect, uint32_t);
extern IOReturn IOMobileFramebufferSwapEnd(IOMFBRef);
extern IOReturn IOMobileFramebufferSwapWait(IOMFBRef, int, int);

enum { W = 3840, H = 2160 };

static IOSurfaceRef make3(void) {
  size_t bpr = W * 2, plane = bpr * H;
  NSDictionary *y = @{(id)kIOSurfacePlaneWidth: @(W), (id)kIOSurfacePlaneHeight: @(H), (id)kIOSurfacePlaneBytesPerElement: @2,
                      (id)kIOSurfacePlaneBytesPerRow: @(bpr), (id)kIOSurfacePlaneOffset: @0, (id)kIOSurfacePlaneSize: @(plane)};
  NSDictionary *c = @{(id)kIOSurfacePlaneWidth: @(W / 2), (id)kIOSurfacePlaneHeight: @(H), (id)kIOSurfacePlaneBytesPerElement: @4,
                      (id)kIOSurfacePlaneBytesPerRow: @(bpr), (id)kIOSurfacePlaneOffset: @(plane), (id)kIOSurfacePlaneSize: @(plane)};
  return IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(W), (id)kIOSurfaceHeight: @(H),
    (id)kIOSurfacePixelFormat: @('===3'), (id)kIOSurfacePlaneInfo: @[y, c], (id)kIOSurfaceAllocSize: @(2 * plane),
    (id)kIOSurfaceCacheMode: @(0x700)});
}

int main(int argc, char **argv) { @autoreleasepool { setvbuf(stdout, NULL, _IONBF, 0);
  if (argc < 4) { puts("usage: swap3 <frames.bgra> <n> <seconds> [shift]"); return 1; }
  NSData *file = [NSData dataWithContentsOfFile:@(argv[1]) options:NSDataReadingMappedAlways error:nil];
  size_t fb = (size_t)W * H * 4, n = MIN((size_t)atoi(argv[2]), file.length / fb);
  double secs = atof(argv[3]); int shift = argc > 4 ? atoi(argv[4]) : 4;
  IOSurfaceRef *s = calloc(n, sizeof(*s));
  for (size_t i = 0; i < n; i++) {
    s[i] = make3(); if (!s[i]) { puts("surface creation refused"); return 1; }
    IOSurfaceLock(s[i], 0, NULL);
    uint16_t *Y = IOSurfaceGetBaseAddressOfPlane(s[i], 0), *C = IOSurfaceGetBaseAddressOfPlane(s[i], 1);
    const uint8_t *t = (const uint8_t *)file.bytes + i * fb;
    // Carrier (BGRA bytes): B = C[3:0]<<4 | Y[3:0], G = Y[11:4], R = C[11:4]; Cb on even pixels, Cr on odd.
    for (size_t p = 0; p < (size_t)W * H; p++) {
      unsigned b = t[4 * p], g = t[4 * p + 1], r = t[4 * p + 2];
      Y[p] = (uint16_t)(((g << 4) | (b & 15)) << shift);
      C[p] = (uint16_t)(((r << 4) | (b >> 4)) << shift);   // interleaved Cb,Cr per pixel pair = same order as pixels
    }
    IOSurfaceUnlock(s[i], 0, NULL);
  }
  printf("%zu frame(s) as '===3', shift %d\n", n, shift);
  io_iterator_t it; IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleCLCD2"), &it);
  io_service_t sv; IOMFBRef fbr = NULL;
  while ((sv = IOIteratorNext(it))) { CFTypeRef e = IORegistryEntryCreateCFProperty(sv, CFSTR("external"), NULL, 0);
    if (e == kCFBooleanTrue && !fbr) IOMobileFramebufferOpen(sv, mach_task_self(), 0, &fbr); if (e) CFRelease(e); }
  if (!fbr) { puts("no external framebuffer"); return 1; }
  mach_timebase_info_data_t tb; mach_timebase_info(&tb);
  uint64_t period = (uint64_t)(1e9 / 24 * tb.denom / tb.numer), t0 = mach_absolute_time();
  CGRect r = CGRectMake(0, 0, W, H); int total = (int)(secs * 24), shownLate = 0;
  for (int k = 0; k < total; k++) {
    mach_wait_until(t0 + k * period);
    int tok; IOReturn b = IOMobileFramebufferSwapBegin(fbr, &tok);
    IOReturn l = b ? b : IOMobileFramebufferSwapSetLayer(fbr, 0, s[k % n], r, r, 0);
    for (uint32_t q = 1; q < 4 && !l; q++) l = IOMobileFramebufferSwapSetLayer(fbr, q, NULL, CGRectZero, CGRectZero, 0);
    IOReturn e = b ? b : IOMobileFramebufferSwapEnd(fbr);
    if (k < 2 || b || l || e) printf("swap %d: begin 0x%x layer 0x%x end 0x%x\n", k, b, l, e);
    if (b || l || e) return 1;
  }
  printf("%d swaps done\n", total);
}}
