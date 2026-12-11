/* SPDX-License-Identifier: GPL-2.0-or-later */
// Measures the external display's vsync notifications (what macOS's compositor is driven by): interval and spread.
// Usage: vsyncwatch [seconds]
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#include <mach/mach_time.h>
typedef void *IOMFBRef;
extern IOReturn IOMobileFramebufferOpen(io_service_t, task_port_t, uint32_t, IOMFBRef *);
extern IOReturn IOMobileFramebufferEnableVSyncNotifications(IOMFBRef, void *, void *);
extern CFRunLoopSourceRef IOMobileFramebufferGetVSyncRunLoopSource(IOMFBRef);
static uint64_t last; static double sum, mn = 1e9, mx; static int n; static mach_timebase_info_data_t tb;
static void cb(void *fb, uint64_t a, uint64_t b, uint64_t c, uint64_t d) {
  uint64_t now = mach_absolute_time();
  if (last) { double ms = (now - last) * tb.numer / (double)tb.denom / 1e6; sum += ms; n++; if (ms < mn) mn = ms; if (ms > mx) mx = ms;
    if (n <= 5) printf("vsync args %llx %llx %llx %llx, +%.2f ms\n", a, b, c, d, ms); }
  last = now;
}
int main(int argc, char **argv) { @autoreleasepool { setvbuf(stdout, NULL, _IONBF, 0); mach_timebase_info(&tb);
  io_iterator_t it; IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleCLCD2"), &it);
  io_service_t sv; IOMFBRef fb = NULL;
  while ((sv = IOIteratorNext(it))) { CFTypeRef e = IORegistryEntryCreateCFProperty(sv, CFSTR("external"), NULL, 0);
    if (e == kCFBooleanTrue && !fb) IOMobileFramebufferOpen(sv, mach_task_self(), 0, &fb); if (e) CFRelease(e); }
  if (!fb) { puts("no external framebuffer"); return 1; }
  printf("enable 0x%x\n", IOMobileFramebufferEnableVSyncNotifications(fb, cb, NULL));
  CFRunLoopSourceRef src = IOMobileFramebufferGetVSyncRunLoopSource(fb);
  if (src) CFRunLoopAddSource(CFRunLoopGetCurrent(), src, kCFRunLoopDefaultMode);
  CFRunLoopRunInMode(kCFRunLoopDefaultMode, argc > 1 ? atof(argv[1]) : 5, false);
  printf("%d vsyncs, mean %.3f ms (%.3f Hz), min %.2f, max %.2f\n", n, n ? sum / n : 0, n ? 1000 * n / sum : 0, mn, mx);
}}
