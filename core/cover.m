/* SPDX-License-Identifier: GPL-2.0-or-later */
// Covers a screen with a black panel that never takes focus (the player's app keeps the keyboard and remote), above
// everything and on every Space. With the menu bar set to hide, WindowServer then has nothing to redraw there.
// Prints "ready" once shown; leaves with the process that started it.
// Usage: suisui-cover <seconds> [screen name; default: the first external screen]
#import <Cocoa/Cocoa.h>
// A panel that can never take the keyboard: a non-activating panel may still become the key window, and keys then go
// to the cover (macOS beeps) instead of the player's app.
@interface CoverPanel : NSPanel
@end
@implementation CoverPanel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end
int main(int argc, char **argv) { @autoreleasepool {
  double secs = argc > 1 ? atof(argv[1]) : 5;
  NSApplication *app = [NSApplication sharedApplication];
  [app setActivationPolicy:NSApplicationActivationPolicyAccessory];   // no Dock icon, no menu bar of its own
  // Only ever on the TV's screen: never fall back to another one (it would sit black over the Mac's own screen).
  NSString *want = argc > 2 && argv[2][0] ? @(argv[2]) : nil;
  NSScreen *sc = nil;
  for (NSScreen *x in NSScreen.screens) {
    CGDirectDisplayID display = [x.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    if (want ? [x.localizedName containsString:want] : !CGDisplayIsBuiltin(display)) { sc = x; break; }
  }
  if (!sc) { fprintf(stderr, "suisui-cover: no %s screen\n", want ? want.UTF8String : "external"); return 1; }
  NSNumber *screen_id = sc.deviceDescription[@"NSScreenNumber"];
  NSPanel *w = [[CoverPanel alloc] initWithContentRect:sc.frame
                                          styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                            backing:NSBackingStoreBuffered defer:NO screen:sc];
  w.backgroundColor = NSColor.blackColor; w.opaque = YES; w.hasShadow = NO;
  w.level = CGShieldingWindowLevel();
  w.becomesKeyOnlyIfNeeded = YES; w.hidesOnDeactivate = NO; w.ignoresMouseEvents = YES;
  w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary |
                         NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
  [w setFrame:sc.frame display:YES];
  [w orderFrontRegardless];
  // The moment that screen goes away (cable unplugged, display off) or the cover lands elsewhere, quit.
  [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil
                                                     queue:nil usingBlock:^(NSNotification *n) {
    bool there = false;
    for (NSScreen *x in NSScreen.screens) there |= [x.deviceDescription[@"NSScreenNumber"] isEqual:screen_id];
    if (!there || ![w.screen.deviceDescription[@"NSScreenNumber"] isEqual:screen_id]) exit(0);
  }];
  // Belt and braces: check twice a second too.
  [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
    if (![w.screen.deviceDescription[@"NSScreenNumber"] isEqual:screen_id]) exit(0);
  }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    puts("ready"); fflush(stdout); });
  static dispatch_source_t parent;
  parent = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, getppid(), DISPATCH_PROC_EXIT, dispatch_get_main_queue());
  dispatch_source_set_event_handler(parent, ^{ exit(0); });
  dispatch_resume(parent);
  if (getppid() == 1) exit(0);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(0); });
  [app run];
}}
