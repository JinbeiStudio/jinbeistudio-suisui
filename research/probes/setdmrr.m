/* SPDX-License-Identifier: GPL-2.0-or-later */
// Sets the external display's media target rate (IOMFB parameter 15 = adaptive sync: minRR, mediaTargetRate in 16.16
// fixed point, fractional flag), as tvOS's compositor does in IOMFBDisplay::set_dmrr_enabled.
// Usage: setdmrr <rate, e.g. 24 or 23.976 or 0 to clear> [minRR, same format, default 0]
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
typedef void *IOMFBRef;
extern IOReturn IOMobileFramebufferOpen(io_service_t, task_port_t, uint32_t, IOMFBRef *);
extern IOReturn IOMobileFramebufferSetParameter(IOMFBRef, uint32_t, uint32_t, uint64_t *);
int main(int argc, char **argv) { @autoreleasepool {
  double rate = argc > 1 ? atof(argv[1]) : 24, minrr = argc > 2 ? atof(argv[2]) : 0;
  io_iterator_t it; IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleCLCD2"), &it);
  io_service_t sv; IOMFBRef fb = NULL;
  while ((sv = IOIteratorNext(it))) { CFTypeRef e = IORegistryEntryCreateCFProperty(sv, CFSTR("external"), NULL, 0);
    if (e == kCFBooleanTrue && !fb) IOMobileFramebufferOpen(sv, mach_task_self(), 0, &fb); if (e) CFRelease(e); }
  if (!fb) { puts("no external framebuffer"); return 1; }
  uint32_t r = (uint32_t)llround(rate * 65536), m = (uint32_t)llround(minrr * 65536);
  uint64_t v[3] = {m, r, (r & 0xffff) != 0};
  IOReturn ret = IOMobileFramebufferSetParameter(fb, 15, 3, v);
  printf("SetParameter(15, minRR 0x%x, mediaTargetRate 0x%x, fractional %llu) = 0x%x\n", m, r, v[2], ret);
}}
