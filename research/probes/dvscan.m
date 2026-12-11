/* SPDX-License-Identifier: GPL-2.0-or-later */
// Go/no-go for Dolby Vision passthrough from a normal app: shows a tunnel-packed 4K frame (8-bit BGRA, from bdm)
// full screen on the LG through an opaque CAMetalLayer with no colour management, so macOS can send it straight out
// (direct scanout) instead of compositing it. If the LG then shows the right picture, the bytes arrived untouched.
// Usage: dvscan <frame.bgra> [none|screen|pq] [seconds] [window|fullscreen]
#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>

int main(int argc, char **argv) { @autoreleasepool {
  setvbuf(stdout, NULL, _IONBF, 0);
  if (argc < 2) { puts("usage: dvscan <frame.bgra> [none|screen|pq] [seconds] [window|fullscreen]"); return 1; }
  NSData *px = [NSData dataWithContentsOfFile:@(argv[1])];
  const char *cs = argc > 2 ? argv[2] : "none";
  double secs = argc > 3 ? atof(argv[3]) : 20;
  BOOL fullscreen = argc > 4 && !strcmp(argv[4], "fullscreen");
  if (px.length != 3840 * 2160 * 4) { printf("expected a 3840x2160 BGRA frame, got %lu bytes\n", (unsigned long)px.length); return 1; }

  NSApplication *app = [NSApplication sharedApplication];
  [app setActivationPolicy:NSApplicationActivationPolicyRegular];
  NSScreen *screen = nil;
  for (NSScreen *sc in NSScreen.screens) if ([sc.localizedName containsString:@"LG"]) screen = sc;
  if (!screen) { puts("no LG screen"); return 1; }

  id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
  MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                width:3840 height:2160 mipmapped:NO];
  id<MTLTexture> tex = [dev newTextureWithDescriptor:td];
  [tex replaceRegion:MTLRegionMake2D(0, 0, 3840, 2160) mipmapLevel:0 withBytes:px.bytes bytesPerRow:15360];
  id<MTLCommandQueue> q = [dev newCommandQueue];

  CAMetalLayer *layer = [CAMetalLayer layer];
  layer.device = dev;
  layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
  layer.framebufferOnly = NO; // blit target
  layer.opaque = YES;
  layer.drawableSize = CGSizeMake(3840, 2160);
  layer.contentsScale = 3840.0 / screen.frame.size.width;
  layer.magnificationFilter = layer.minificationFilter = kCAFilterNearest;
  // "none": no colour space, so nothing converts the bytes; "screen": tagged as the screen's own space.
  // "pq": tagged as already BT.2100 PQ, so macOS's HDR pipeline (which treats the DV link as an HDR10 display) has
  // nothing to convert or scale.
  if (!strcmp(cs, "pq")) {
    layer.colorspace = CGColorSpaceCreateWithName(kCGColorSpaceITUR_2100_PQ);
    layer.wantsExtendedDynamicRangeContent = YES;
  } else layer.colorspace = !strcmp(cs, "screen") ? screen.colorSpace.CGColorSpace : NULL;
  layer.displaySyncEnabled = YES;

  NSWindow *win = [[NSWindow alloc] initWithContentRect:screen.frame styleMask:NSWindowStyleMaskBorderless
                                                backing:NSBackingStoreBuffered defer:NO screen:screen];
  win.opaque = YES;
  win.backgroundColor = NSColor.blackColor;
  win.hasShadow = NO;
  win.level = NSScreenSaverWindowLevel;
  NSView *view = win.contentView;
  view.layer = layer; view.wantsLayer = YES;
  [win setFrame:screen.frame display:YES];
  [win makeKeyAndOrderFront:nil];
  [app activateIgnoringOtherApps:YES];
  if (fullscreen) [view enterFullScreenMode:screen withOptions:@{NSFullScreenModeAllScreens: @NO}];
  printf("showing on %s, colour space %s, %s, %.0f s, layer %.0fx%.0f\n", screen.localizedName.UTF8String, cs,
         fullscreen ? "full-screen mode" : "borderless window", secs, layer.drawableSize.width, layer.drawableSize.height);

  // Redrawn every vsync, as a video player does, so the compositor treats it as a live full-screen surface.
  NSTimer *t = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60 repeats:YES block:^(NSTimer *_) {
    id<CAMetalDrawable> d = [layer nextDrawable];
    if (!d) return;
    id<MTLCommandBuffer> cb = [q commandBuffer];
    id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
    [b copyFromTexture:tex toTexture:d.texture];
    [b endEncoding];
    [cb presentDrawable:d];
    [cb commit];
  }];
  (void)t;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(0); });
  [app run];
}}
