/* SPDX-License-Identifier: GPL-2.0-or-later */
// Creates an invisible screen (CGVirtualDisplay, private CoreGraphics API, as DeskPad/BetterDisplay use), 1920x1080
// points backed by 3840x2160 pixels, puts a window on it, and reports what macOS sees. Usage: vscreen-test [seconds]
#import <Cocoa/Cocoa.h>
@interface CGVirtualDisplayDescriptor : NSObject
@property (retain, nonatomic) dispatch_queue_t queue;
@property (retain, nonatomic) NSString *name;
@property (nonatomic) unsigned int maxPixelsWide, maxPixelsHigh, productID, vendorID, serialNum;
@property (nonatomic) CGSize sizeInMillimeters;
@property (copy, nonatomic) void (^terminationHandler)(id, id);
@end
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)w height:(unsigned int)h refreshRate:(double)r;
@end
@interface CGVirtualDisplaySettings : NSObject
@property (retain, nonatomic) NSArray *modes;
@property (nonatomic) unsigned int hiDPI;
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@property (readonly, nonatomic) unsigned int displayID;
@end
int main(int argc, char **argv) { @autoreleasepool {
  double secs = argc > 1 ? atof(argv[1]) : 4;
  NSApplication *app = [NSApplication sharedApplication]; [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
  CGVirtualDisplayDescriptor *d = [CGVirtualDisplayDescriptor new];
  d.name = @"Suisui"; d.maxPixelsWide = 3840; d.maxPixelsHigh = 2160; d.sizeInMillimeters = CGSizeMake(1600, 900);
  d.vendorID = 0x5353; d.productID = 0x0001; d.serialNum = 1; d.queue = dispatch_get_main_queue();
  d.terminationHandler = ^(id a, id b) { puts("virtual screen terminated"); };
  CGVirtualDisplay *v = [[CGVirtualDisplay alloc] initWithDescriptor:d];
  CGVirtualDisplaySettings *s = [CGVirtualDisplaySettings new];
  s.hiDPI = 1; s.modes = @[[[CGVirtualDisplayMode alloc] initWithWidth:1920 height:1080 refreshRate:60]];
  printf("virtual display id %u, settings %s\n", v.displayID, [v applySettings:s] ? "applied" : "refused");
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    CGRect b = CGDisplayBounds(v.displayID);
    CGDisplayModeRef m = CGDisplayCopyDisplayMode(v.displayID);
    printf("bounds %.0f,%.0f %.0fx%.0f points, mode %zux%zu pixels\n", b.origin.x, b.origin.y, b.size.width, b.size.height,
           m ? CGDisplayModeGetPixelWidth(m) : 0, m ? CGDisplayModeGetPixelHeight(m) : 0);
    for (NSScreen *sc in NSScreen.screens) printf("screen '%s' %.0fx%.0f scale %.0f\n", sc.localizedName.UTF8String,
                                                 sc.frame.size.width, sc.frame.size.height, sc.backingScaleFactor);
    NSScreen *target = nil;
    for (NSScreen *sc in NSScreen.screens)
      if ([sc.deviceDescription[@"NSScreenNumber"] unsignedIntValue] == v.displayID) target = sc;
    NSWindow *w = [[NSWindow alloc] initWithContentRect:target ? target.frame : NSMakeRect(0, 0, 640, 360)
                                              styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    w.backgroundColor = NSColor.blackColor; [w orderFrontRegardless];
    printf("window on '%s', visible %d, occlusion visible %d\n", w.screen.localizedName.UTF8String, w.isVisible,
           (int)((w.occlusionState & NSWindowOcclusionStateVisible) != 0));
  });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(0); });
  [app run];
}}
