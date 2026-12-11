/* SPDX-License-Identifier: GPL-2.0-or-later */
// Times IOMobileFramebufferSwapWait on the external display: swaps a frame N times, waiting on each token.
// Usage: swapwait <frame.bgra> <count> <timeout>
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
static double ms(void){ static mach_timebase_info_data_t tb; if(!tb.denom) mach_timebase_info(&tb); return mach_absolute_time()*tb.numer/tb.denom/1e6; }
int main(int argc, char **argv) { @autoreleasepool { setvbuf(stdout, NULL, _IONBF, 0);
  NSData *px = [NSData dataWithContentsOfFile:@(argv[1]) options:NSDataReadingMappedAlways error:nil];
  int n = atoi(argv[2]), to = atoi(argv[3]);
  IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth:@3840,(id)kIOSurfaceHeight:@2160,
    (id)kIOSurfaceBytesPerElement:@4,(id)kIOSurfaceBytesPerRow:@(15360),(id)kIOSurfacePixelFormat:@('===1'),(id)kIOSurfaceCacheMode:@(0x700)});
  IOSurfaceLock(s,0,NULL); memcpy(IOSurfaceGetBaseAddress(s), px.bytes, 3840*2160*4); IOSurfaceUnlock(s,0,NULL);
  io_iterator_t it; IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleCLCD2"), &it);
  io_service_t sv; IOMFBRef fb = NULL;
  while ((sv = IOIteratorNext(it))) { CFTypeRef e = IORegistryEntryCreateCFProperty(sv, CFSTR("external"), NULL, 0);
    if (e == kCFBooleanTrue && !fb) IOMobileFramebufferOpen(sv, mach_task_self(), 0, &fb); if (e) CFRelease(e); }
  CGRect r = CGRectMake(0,0,3840,2160); double last = ms();
  for (int i = 0; i < n; i++) {
    int tok; IOMobileFramebufferSwapBegin(fb, &tok); IOMobileFramebufferSwapSetLayer(fb, 0, s, r, r, 0);
    for (uint32_t k = 1; k < 4; k++) IOMobileFramebufferSwapSetLayer(fb, k, NULL, CGRectZero, CGRectZero, 0);
    IOReturn e = IOMobileFramebufferSwapEnd(fb); double a = ms();
    IOReturn w = IOMobileFramebufferSwapWait(fb, tok, to); double b = ms();
    printf("swap %d end 0x%x, wait 0x%x took %.2f ms, since last %.2f ms\n", i, e, w, b - a, b - last); last = b;
  }
}}
