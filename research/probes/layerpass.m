/* SPDX-License-Identifier: GPL-2.0-or-later */
// Experiment: let macOS's own compositor present our frames. A full-screen opaque window on the LG shows a CALayer
// whose contents is an '===1' passthrough IOSurface (real-time cache), swapped among N preloaded tunnel frames at
// 24 fps. If WindowServer hands that surface straight to the display chip (direct scanout), the TV decodes Dolby
// Vision and the timing is WindowServer's own (smooth in the bar test).
// Usage: layerpass <frames.bgra> <n> <seconds> [screen name, default LG]
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <IOSurface/IOSurface.h>

enum { W = 3840, H = 2160 };

static IOSurfaceRef make(const void *bytes) {
  IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(W), (id)kIOSurfaceHeight: @(H),
    (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfaceBytesPerRow: @(W * 4),
    (id)kIOSurfacePixelFormat: @(0x3d3d3d31), (id)kIOSurfaceCacheMode: @(0x700)});
  IOSurfaceLock(s, 0, NULL); memcpy(IOSurfaceGetBaseAddress(s), bytes, (size_t)W * H * 4); IOSurfaceUnlock(s, 0, NULL);
  return s;
}

int main(int argc, char **argv) { @autoreleasepool {
  setvbuf(stdout, NULL, _IONBF, 0);
  if (argc < 4) { puts("usage: layerpass <frames.bgra> <n> <seconds> [screen]"); return 1; }
  NSData *file = [NSData dataWithContentsOfFile:@(argv[1]) options:NSDataReadingMappedAlways error:nil];
  size_t fb = (size_t)W * H * 4, n = MIN((size_t)atoi(argv[2]), file.length / fb);
  double secs = atof(argv[3]);
  const char *name = argc > 4 ? argv[4] : "LG";
  NSMutableArray *surfaces = [NSMutableArray array];
  for (size_t i = 0; i < n; i++) [surfaces addObject:(__bridge_transfer id)make((const uint8_t *)file.bytes + i * fb)];

  NSApplication *app = [NSApplication sharedApplication];
  [app setActivationPolicy:NSApplicationActivationPolicyRegular];
  NSScreen *sc = NSScreen.screens[0];
  for (NSScreen *x in NSScreen.screens) if ([x.localizedName containsString:@(name)]) sc = x;
  NSWindow *w = [[NSWindow alloc] initWithContentRect:sc.frame styleMask:NSWindowStyleMaskBorderless
                                              backing:NSBackingStoreBuffered defer:NO screen:sc];
  w.opaque = YES; w.backgroundColor = NSColor.blackColor; w.hasShadow = NO;
  w.level = CGShieldingWindowLevel();
  w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
  CALayer *layer = [CALayer layer];
  layer.opaque = YES;
  layer.contentsGravity = kCAGravityResize;
  layer.magnificationFilter = layer.minificationFilter = kCAFilterNearest;
  layer.contents = surfaces[0];
  w.contentView.layer = layer; w.contentView.wantsLayer = YES;
  [w setFrame:sc.frame display:YES];
  [w makeKeyAndOrderFront:nil];
  [app activateIgnoringOtherApps:YES];
  [NSCursor hide];
  printf("%zu '===1' surface(s) on '%s' (%.0fx%.0f points)\n", n, sc.localizedName.UTF8String, sc.frame.size.width,
         sc.frame.size.height);

  __block size_t k = 0;
  [NSTimer scheduledTimerWithTimeInterval:1.0 / 24 repeats:YES block:^(NSTimer *t) {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.contents = surfaces[++k % n];
    [CATransaction commit];
  }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    printf("%zu frames shown\n", k); exit(0);
  });
  [app run];
}}
