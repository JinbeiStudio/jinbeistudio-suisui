/* SPDX-License-Identifier: GPL-2.0-or-later */
// Opens a window (white text and a 20 % white panel over black), captures it with libsuisui-display's interface
// capture for 2 s and writes the overlay (premultiplied BGRA 3840x2160). Usage: capture-test <out.bgra>
#import <Cocoa/Cocoa.h>
#include "suisui_capture.h"
static void logcb(void *c, int l, const char *m) { fprintf(stderr, "capture: %s\n", m); }
@interface TestView : NSView @end
@implementation TestView
- (void)drawRect:(NSRect)r {
  [[NSColor blackColor] setFill]; NSRectFill(self.bounds);
  [[NSColor colorWithWhite:1 alpha:0.2] setFill]; NSRectFillUsingOperation(NSMakeRect(40, 40, 520, 120), NSCompositingOperationSourceOver);
  [@"Play  ▶︎  12:34 / 1:07:48" drawAtPoint:NSMakePoint(70, 90) withAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:32],
    NSForegroundColorAttributeName: NSColor.whiteColor}];
}
@end
int main(int argc, char **argv) { @autoreleasepool {
  NSApplication *app = [NSApplication sharedApplication]; [app setActivationPolicy:NSApplicationActivationPolicyRegular];
  NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, 640, 360) styleMask:NSWindowStyleMaskTitled
                                              backing:NSBackingStoreBuffered defer:NO];
  w.contentView = [TestView new]; [w makeKeyAndOrderFront:nil];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
    struct suisui_capture *c = suisui_capture_start(logcb, NULL);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      size_t st = 0; uint64_t gen = 0;
      const uint8_t *px = suisui_capture_lock(c, &st, &gen);
      fprintf(stderr, "capture gen %llu, visible %d\n", gen, px != NULL);
      if (px) { FILE *f = fopen(argv[1], "wb"); fwrite(px, 1, st * 2160, f); fclose(f); }
      suisui_capture_unlock(c); suisui_capture_stop(c); exit(0);
    });
  });
  [app run];
}}
