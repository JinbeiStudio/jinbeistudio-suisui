/* SPDX-License-Identifier: GPL-2.0-or-later */
// Shows a frame HDRProcessor converted for a Dolby Vision TV (raw RGhA file from `enc`) full screen on the LG,
// with Apple's DolbyVisionHDMIData attached to its IOSurface, to see whether the display path forwards it.
// Usage: ptvshow <frame.rgha|frame.bgra> [--no-hdmi] [seconds]; a .bgra frame (already tunnel-packed) is shown as is.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <IOSurface/IOSurface.h>

int main(int argc, char **argv) { @autoreleasepool {
  setvbuf(stdout, NULL, _IONBF, 0);
  NSString *path = @(argv[1]);
  BOOL tag = !(argc > 2 && !strcmp(argv[2], "--no-hdmi"));
  double secs = argc > 3 ? atof(argv[3]) : 20;
  NSData *px = [NSData dataWithContentsOfFile:path];
  NSData *hd = [NSData dataWithContentsOfFile:[path stringByAppendingString:@".hdmi"]];
  BOOL packed = [path hasSuffix:@".bgra"];
  IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef)@{
    (id)kIOSurfaceWidth: @3840, (id)kIOSurfaceHeight: @2160, (id)kIOSurfaceBytesPerElement: packed ? @4 : @8,
    (id)kIOSurfaceBytesPerRow: packed ? @15360 : @30720, (id)kIOSurfacePixelFormat: packed ? @('BGRA') : @('RGhA')});
  IOSurfaceLock(s, 0, NULL);
  memcpy(IOSurfaceGetBaseAddress(s), px.bytes, MIN(px.length, IOSurfaceGetAllocSize(s)));
  IOSurfaceUnlock(s, 0, NULL);
  // HDRProcessor's output is linear light in BT.2020 primaries (1.0 = SDR white); a packed frame is tagged later
  // with the screen's own space, so that no colour conversion touches its bytes.
  if (!packed) IOSurfaceSetValue(s, CFSTR("IOSurfaceColorSpace"), CGColorSpaceCopyPropertyList(CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearITUR_2020)));
  if (tag && hd) IOSurfaceSetValue(s, CFSTR("DolbyVisionHDMIData"), (__bridge CFDataRef)hd);
  printf("surface ready, hdmiData %s (%lu bytes)\n", tag && hd ? "attached" : "not attached", (unsigned long)hd.length);

  NSApplication *app = [NSApplication sharedApplication];
  [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
  NSScreen *screen = nil;
  for (NSScreen *sc in NSScreen.screens) if ([sc.localizedName containsString:@"LG"]) screen = sc;
  if (!screen) { printf("no LG screen\n"); return 1; }
  if (packed) IOSurfaceSetValue(s, CFSTR("IOSurfaceColorSpace"), CGColorSpaceCopyPropertyList(screen.colorSpace.CGColorSpace));
  NSWindow *win = [[NSWindow alloc] initWithContentRect:screen.frame styleMask:NSWindowStyleMaskBorderless
                                                backing:NSBackingStoreBuffered defer:NO screen:screen];
  win.level = NSScreenSaverWindowLevel;
  win.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary;
  // A layer-hosting view: AppKit never redraws over a layer it doesn't own (a layer-backed view showed only grey).
  win.backgroundColor = NSColor.blackColor;
  NSView *view = win.contentView; CALayer *layer = [CALayer layer];
  view.layer = layer; view.wantsLayer = YES;
  if (packed) {
    // A CGImage in the screen's own colour space reaches the TV unconverted (an IOSurface layer stayed empty).
    CGDataProviderRef dp = CGDataProviderCreateWithCFData((__bridge CFDataRef)px);
    layer.contents = (__bridge_transfer id)CGImageCreate(3840, 2160, 8, 32, 15360, screen.colorSpace.CGColorSpace,
      kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little, dp, NULL, false, kCGRenderingIntentDefault);
  } else layer.contents = (__bridge id)s;
  layer.contentsGravity = kCAGravityResize;
  layer.wantsExtendedDynamicRangeContent = !packed;
  layer.magnificationFilter = layer.minificationFilter = kCAFilterNearest;
  [win setFrame:screen.frame display:YES];
  [win orderFrontRegardless];
  printf("showing on %s for %.0f s\n", screen.localizedName.UTF8String, secs);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(0); });
  [app run];
}}
