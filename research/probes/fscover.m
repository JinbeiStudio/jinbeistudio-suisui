/* SPDX-License-Identifier: GPL-2.0-or-later */
// Like blackcover, but in its own full-screen Space on the given screen, so that screen's menu bar is gone too.
// Usage: fscover <seconds> [screen name, default LG]
#import <Cocoa/Cocoa.h>
int main(int argc, char **argv) { @autoreleasepool {
  double secs = argc > 1 ? atof(argv[1]) : 5;
  NSApplication *app = [NSApplication sharedApplication]; [app setActivationPolicy:NSApplicationActivationPolicyRegular];
  NSScreen *sc = NSScreen.screens[0];
  for (NSScreen *x in NSScreen.screens) if ([x.localizedName containsString:@(argc > 2 ? argv[2] : "LG")]) sc = x;
  NSRect r = NSInsetRect(sc.frame, 200, 200);
  NSWindow *w = [[NSWindow alloc] initWithContentRect:r styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                                              backing:NSBackingStoreBuffered defer:NO screen:sc];
  w.backgroundColor = NSColor.blackColor; w.opaque = YES;
  w.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
  [w makeKeyAndOrderFront:nil]; [app activateIgnoringOtherApps:YES];
  // "ready" on stdout once the full-screen animation is over and settled (the player waits for it).
  [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowDidEnterFullScreenNotification object:w queue:nil
                                                usingBlock:^(NSNotification *n) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      puts("ready"); fflush(stdout); });
  }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [w toggleFullScreen:nil]; [NSCursor hide]; });
  // Leave with the player that started us, however it ends (a killed player never closes its cover).
  static dispatch_source_t parent;
  parent = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, getppid(), DISPATCH_PROC_EXIT, dispatch_get_main_queue());
  dispatch_source_set_event_handler(parent, ^{ exit(0); });
  dispatch_resume(parent);
  if (getppid() == 1) exit(0);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(0); });
  [app run];
}}
