/* SPDX-License-Identifier: GPL-2.0-or-later */
// Covers a screen (default the built-in one; [name] = a screen whose name contains it, e.g. LG) with an opaque black window and hides the cursor, so WindowServer has nothing to redraw.
#import <Cocoa/Cocoa.h>
int main(int argc, char **argv) { @autoreleasepool {
  double secs = argc > 1 ? atof(argv[1]) : 5;
  NSApplication *app = [NSApplication sharedApplication]; [app setActivationPolicy:NSApplicationActivationPolicyRegular];
  NSScreen *sc = NSScreen.screens[0];
  if (argc > 2) for (NSScreen *x in NSScreen.screens) if ([x.localizedName containsString:@(argv[2])]) sc = x;
  NSWindow *w = [[NSWindow alloc] initWithContentRect:sc.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO screen:sc];
  w.backgroundColor = NSColor.blackColor; w.opaque = YES; w.hasShadow = NO;
  // Above everything (shielding level) and on every Space, including other apps' full-screen Spaces.
  w.level = CGShieldingWindowLevel();
  w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary |
                         NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
  [w makeKeyAndOrderFront:nil]; [app activateIgnoringOtherApps:YES]; [NSCursor hide];
  dispatch_async(dispatch_get_main_queue(), ^{ puts("ready"); fflush(stdout); });
  // Leave with the player that started us, however it ends (a killed player never closes its cover).
  static dispatch_source_t parent;
  parent = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, getppid(), DISPATCH_PROC_EXIT, dispatch_get_main_queue());
  dispatch_source_set_event_handler(parent, ^{ exit(0); });
  dispatch_resume(parent);
  if (getppid() == 1) exit(0);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(0); });
  [app run];
}}
