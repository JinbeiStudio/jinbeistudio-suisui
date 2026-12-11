/* SPDX-License-Identifier: GPL-2.0-or-later */
// Step 1 on the built-in screen: swap one full-screen solid frame straight to the display chip, hold it, then stop
// (WindowServer's next redraw replaces it). Usage: panelswap [seconds] [flags] [rgb hex, default ff0000]
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <CoreVideo/CoreVideo.h>
typedef void *IOMFBRef;
extern IOReturn IOMobileFramebufferGetMainDisplay(IOMFBRef *);
extern IOReturn IOMobileFramebufferGetDisplaySize(IOMFBRef, CGSize *);
extern IOReturn IOMobileFramebufferSwapBegin(IOMFBRef, int *);
extern IOReturn IOMobileFramebufferSwapSetLayer(IOMFBRef, uint32_t, IOSurfaceRef, CGRect, CGRect, uint32_t);
extern IOReturn IOMobileFramebufferSwapEnd(IOMFBRef);
int main(int argc, char **argv) { @autoreleasepool { setvbuf(stdout, NULL, _IONBF, 0);
  double secs = argc > 1 ? atof(argv[1]) : 2; uint32_t flags = argc > 2 ? (uint32_t)strtoul(argv[2], NULL, 0) : 0;
  uint32_t rgb = argc > 3 ? (uint32_t)strtoul(argv[3], NULL, 16) : 0xff0000;
  IOMFBRef fb = NULL; printf("open 0x%x\n", IOMobileFramebufferGetMainDisplay(&fb));
  CGSize sz = {0}; IOMobileFramebufferGetDisplaySize(fb, &sz); int w = sz.width, h = sz.height; printf("%dx%d\n", w, h);
  // Surface variant (argv[4]): plain | global | wc | cvpb
  const char *var = argc > 4 ? argv[4] : "plain";
  NSMutableDictionary *d = [@{(id)kIOSurfaceWidth: @(w), (id)kIOSurfaceHeight: @(h),
    (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfaceBytesPerRow: @(w * 4), (id)kIOSurfacePixelFormat: @('BGRA')} mutableCopy];
  // Pixel format from PF (four characters), default BGRA.
  const char *pf = getenv("PF"); if (pf && strlen(pf) == 4) d[(id)kIOSurfacePixelFormat] = @((uint32_t)pf[0] << 24 | pf[1] << 16 | pf[2] << 8 | pf[3]);
  if (!strcmp(var, "global")) d[@"IOSurfaceIsGlobal"] = @YES;
  if (!strcmp(var, "wc")) d[(id)kIOSurfaceCacheMode] = @(kIOMapWriteCombineCache);
  // The kernel only maps real-time-cache surfaces (0x700) for display fetch (IOMobileFramebufferAP::surface_map).
  if (!strcmp(var, "rt")) d[(id)kIOSurfaceCacheMode] = @(0x700);
  IOSurfaceRef s;
  if (!strcmp(var, "cvpb")) { CVPixelBufferRef pb = NULL;
    CVPixelBufferCreate(NULL, w, h, 'BGRA', (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &pb);
    s = CVPixelBufferGetIOSurface(pb); CFRetain(s); }
  else s = IOSurfaceCreate((__bridge CFDictionaryRef)d);
  printf("surface %s id %u bpr %zu\n", var, IOSurfaceGetID(s), IOSurfaceGetBytesPerRow(s));
  IOSurfaceLock(s, 0, NULL); uint32_t *p = IOSurfaceGetBaseAddress(s);
  for (size_t i = 0; i < (size_t)w * h; i++) p[i] = 0xff000000 | rgb; IOSurfaceUnlock(s, 0, NULL);
  CGRect r = CGRectMake(0, 0, w, h);
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow:secs]; int n = 0;
  while ([end timeIntervalSinceNow] > 0) {
    int id = -1; IOReturn b = IOMobileFramebufferSwapBegin(fb, &id);
    IOReturn l = b ? b : IOMobileFramebufferSwapSetLayer(fb, 0, s, r, r, flags);
    // Passthrough must be the only enabled layer: clear the others WindowServer uses.
    if (getenv("ONLY")) for (uint32_t k = 1; k < 4 && !l; k++) l = IOMobileFramebufferSwapSetLayer(fb, k, NULL, CGRectZero, CGRectZero, 0);
    IOReturn e = b ? b : IOMobileFramebufferSwapEnd(fb);
    if (n < 2 || b || l || e) printf("swap %d id %d: begin 0x%x layer 0x%x end 0x%x\n", n, id, b, l, e);
    if (b || l || e) break;
    n++; usleep(33000);
  }
  printf("%d swaps\n", n);
}}
