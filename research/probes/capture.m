/* SPDX-License-Identifier: GPL-2.0-or-later */
// Captures the external display (CGDisplayCapture: WindowServer stops compositing other windows to it) for N seconds.
// Usage: capture [seconds]
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
int main(int argc, char **argv) { @autoreleasepool { setvbuf(stdout, NULL, _IONBF, 0);
  CGDirectDisplayID ids[8]; uint32_t n = 0; CGGetActiveDisplayList(8, ids, &n);
  CGDirectDisplayID ext = 0;
  for (uint32_t i = 0; i < n; i++) {
    printf("display %u builtin %d main %d %zux%zu\n", ids[i], CGDisplayIsBuiltin(ids[i]), CGDisplayIsMain(ids[i]), CGDisplayPixelsWide(ids[i]), CGDisplayPixelsHigh(ids[i]));
    if (CGDisplayPixelsWide(ids[i]) == 1920) ext = ids[i];   // the LG (1920x1080 points)
  }
  if (!ext) { puts("no external display"); return 1; }
  CGError e = CGDisplayCaptureWithOptions(ext, kCGCaptureNoFill);
  printf("capture display %u: %d\n", ext, e);
  CFRunLoopRunInMode(kCFRunLoopDefaultMode, argc > 1 ? atof(argv[1]) : 10, false);
  CGDisplayRelease(ext);
}}
