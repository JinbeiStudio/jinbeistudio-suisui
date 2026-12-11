/* SPDX-License-Identifier: GPL-2.0-or-later */
// Listens to the display chip's per-frame CRC notifications on the built-in screen (no swap, nothing shown).
#import <Foundation/Foundation.h>
typedef void *IOMFBRef;
extern IOReturn IOMobileFramebufferGetMainDisplay(IOMFBRef *);
extern IOReturn IOMobileFramebufferEnableCRCNotifications(IOMFBRef, void *, void *);
extern IOReturn IOMobileFramebufferDisableCRCNotifications(IOMFBRef);
extern CFRunLoopSourceRef IOMobileFramebufferGetCRCRunLoopSource(IOMFBRef);
extern IOReturn IOMobileFramebufferEnableVSyncNotifications(IOMFBRef, void *, void *);
extern CFRunLoopSourceRef IOMobileFramebufferGetVSyncRunLoopSource(IOMFBRef);
static int n;
// Argument meanings are unknown: print the raw register values.
static void cb(void *fb, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e) {
  if (n++ < 12) printf("crc cb: %llx %llx %llx %llx %llx\n", a, b, c, d, e);
}
static int v;
static void vcb(void *fb, uint64_t a, uint64_t b, uint64_t c, uint64_t d) { v++; }
int main(int argc, char **argv) { @autoreleasepool { setvbuf(stdout, NULL, _IONBF, 0);
  double secs = argc > 1 ? atof(argv[1]) : 2;
  IOMFBRef fb = NULL; printf("open 0x%x\n", IOMobileFramebufferGetMainDisplay(&fb));
  printf("enable crc 0x%x\n", IOMobileFramebufferEnableCRCNotifications(fb, cb, NULL));
  CFRunLoopSourceRef src = IOMobileFramebufferGetCRCRunLoopSource(fb); printf("crc source %p\n", src);
  if (src) CFRunLoopAddSource(CFRunLoopGetCurrent(), src, kCFRunLoopDefaultMode);
  printf("enable vsync 0x%x\n", IOMobileFramebufferEnableVSyncNotifications(fb, vcb, NULL));
  CFRunLoopSourceRef vs = IOMobileFramebufferGetVSyncRunLoopSource(fb);
  if (vs) CFRunLoopAddSource(CFRunLoopGetCurrent(), vs, kCFRunLoopDefaultMode);
  extern IOReturn IOMobileFramebufferScheduleWithDispatchQueue(IOMFBRef, dispatch_queue_t);
  if (argc > 2) printf("dispatch 0x%x\n", IOMobileFramebufferScheduleWithDispatchQueue(fb, dispatch_get_main_queue()));
  CFRunLoopRunInMode(kCFRunLoopDefaultMode, secs, false);
  printf("%d crc callbacks, %d vsyncs in %.1f s\n", n, v, secs);
  IOMobileFramebufferDisableCRCNotifications(fb);
}}
