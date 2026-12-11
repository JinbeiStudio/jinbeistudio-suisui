/* SPDX-License-Identifier: GPL-2.0-or-later */
// Turns Apple Silicon display dithering on or off (as the Stillcolor app does): dithering flips the lowest bit of
// every pixel, which is where Dolby's in-frame metadata lives. Resets on reconnect or restart.
// Usage: dither on|off|status
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>

int main(int argc, char **argv) { @autoreleasepool {
  const char *want = argc > 1 ? argv[1] : "status";
  io_iterator_t it;
  if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleCLCD2"), &it) != KERN_SUCCESS) return 1;
  io_service_t s; int n = 0;
  while ((s = IOIteratorNext(it))) {
    if (strcmp(want, "status")) {
      kern_return_t kr = IORegistryEntrySetCFProperty(s, CFSTR("enableDither"), strcmp(want, "on") ? kCFBooleanFalse : kCFBooleanTrue);
      if (kr != KERN_SUCCESS) printf("framebuffer %d: set failed (0x%x)\n", n, kr);
    }
    CFTypeRef v = IORegistryEntryCreateCFProperty(s, CFSTR("enableDither"), kCFAllocatorDefault, 0);
    printf("framebuffer %d: enableDither = %s\n", n++, v == kCFBooleanTrue ? "Yes" : v == kCFBooleanFalse ? "No" : "?");
    if (v) CFRelease(v);
    IOObjectRelease(s);
  }
  IOObjectRelease(it);
}}
