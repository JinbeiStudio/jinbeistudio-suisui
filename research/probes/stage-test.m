/* SPDX-License-Identifier: GPL-2.0-or-later */
// Stand-in player: a titled window (full screen if FS=1), staged onto the invisible screen by libsuisui-display, with
// the pointer test (moved onto the TV, expected back on the invisible screen), then restored. Usage: stage-test [tv]
#import <Cocoa/Cocoa.h>
#include "suisui_stage.h"
static void logcb(void *c, int l, const char *m) { printf("stage: %s\n", m); }
static void where(const char *when, NSWindow *w) {
  printf("%s: window on '%s', %.0fx%.0f, full screen %d, occlusion visible %d\n", when, w.screen.localizedName.UTF8String,
         w.frame.size.width, w.frame.size.height, (int)((w.styleMask & NSWindowStyleMaskFullScreen) != 0),
         (int)((w.occlusionState & NSWindowOcclusionStateVisible) != 0));
}
int main(int argc, char **argv) { @autoreleasepool { setvbuf(stdout, NULL, _IONBF, 0);
  const char *tv = argc > 1 ? argv[1] : "LG";
  NSApplication *app = [NSApplication sharedApplication]; [app setActivationPolicy:NSApplicationActivationPolicyRegular];
  NSScreen *home = NSScreen.screens[0];
  for (NSScreen *sc in NSScreen.screens) if ([sc.localizedName containsString:@(tv)]) home = sc;
  NSWindow *w = [[NSWindow alloc] initWithContentRect:NSInsetRect(home.frame, 200, 150)
                                            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                                              backing:NSBackingStoreBuffered defer:NO screen:home];
  w.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary; w.title = @"stage test";
  [w makeKeyAndOrderFront:nil]; [app activateIgnoringOtherApps:YES];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    where("before", w);
    dispatch_async(dispatch_get_global_queue(0, 0), ^{     // like mpv's output thread
      struct suisui_stage *s = suisui_stage_start(tv, logcb, NULL);
      dispatch_sync(dispatch_get_main_queue(), ^{
        where("staged", w);
        for (NSScreen *sc in NSScreen.screens) {
          CGRect b = CGDisplayBounds([sc.deviceDescription[@"NSScreenNumber"] unsignedIntValue]);
          printf("  screen '%s' at %.0f,%.0f %.0fx%.0f\n", sc.localizedName.UTF8String, b.origin.x, b.origin.y, b.size.width, b.size.height);
        }
      });
      NSScreen *t = nil;
      for (NSScreen *sc in NSScreen.screens) if ([sc.localizedName containsString:@(tv)]) t = sc;
      if (t) {
        CGRect tb = CGDisplayBounds([t.deviceDescription[@"NSScreenNumber"] unsignedIntValue]);
        CGWarpMouseCursorPosition(CGPointMake(tb.origin.x + tb.size.width / 2, tb.origin.y + tb.size.height / 2));
        usleep(200000);
        CGEventRef e = CGEventCreate(NULL); CGPoint p = CGEventGetLocation(e); CFRelease(e);
        __block NSString *on = @"?";
        dispatch_sync(dispatch_get_main_queue(), ^{
          for (NSScreen *sc in NSScreen.screens) {
            CGRect b = CGDisplayBounds([sc.deviceDescription[@"NSScreenNumber"] unsignedIntValue]);
            if (CGRectContainsPoint(b, p)) on = sc.localizedName;
          }
        });
        printf("pointer put on the TV's centre, now on '%s' at %.0f,%.0f\n", on.UTF8String, p.x, p.y);
      }
      suisui_stage_stop(s);
      dispatch_sync(dispatch_get_main_queue(), ^{ where("restored", w); exit(0); });
    });
  });
  if (getenv("FS")) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{ [w toggleFullScreen:nil]; });
  [app run];
}}
