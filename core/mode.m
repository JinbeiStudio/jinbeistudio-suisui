/* SPDX-License-Identifier: GPL-2.0-or-later */
// suisui-mode <dolbytv|dolby|hdr10|sdr> <fps> | back | info: puts the external display in the video's dynamic range at
// its frame rate, as an Apple TV's "match content" does, then restores the mode saved before the first switch. info
// prints which Dolby Vision modes the TV offers and its low-latency target from its EDID.
// dolbytv = standard (TV-led) Dolby Vision, the one Suisui needs; dolby = low-latency Dolby Vision.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include "edid_dv.h"

static bool has_builtin_screen(void) {
  CGDirectDisplayID ids[16];
  uint32_t n = 0;
  if (CGGetOnlineDisplayList(16, ids, &n)) return true;
  for (uint32_t i = 0; i < n; i++)
    if (CGDisplayIsBuiltin(ids[i])) return true;
  return false;
}

// The TV: the external display; on a Mac without a built-in screen (Mac mini's HDMI port), the main one.
static id external(void) {
  Class ca = NSClassFromString(@"CADisplay");
  for (id d in [ca valueForKey:@"displays"])
    if ([[d valueForKey:@"displayType"] intValue] == 1) return d;
  return has_builtin_screen() ? nil : [ca valueForKey:@"mainDisplay"];
}

static NSString *colorMode(id m) { return [[m valueForKey:@"colorMode"] description]; }
static double rate(id m) { return [[m valueForKey:@"refreshRate"] doubleValue]; }
static int depth(id m) { return [[m valueForKey:@"bitDepth"] intValue]; }

static NSDictionary *describe(id m) {
  return @{ @"width": [m valueForKey:@"width"], @"height": [m valueForKey:@"height"], @"colorMode": colorMode(m),
            @"refreshRate": @(rate(m)), @"bitDepth": @(depth(m)) };
}

static BOOL same(id m, NSDictionary *d) {
  return [[m valueForKey:@"width"] isEqual:d[@"width"]] && [[m valueForKey:@"height"] isEqual:d[@"height"]] &&
         [colorMode(m) isEqual:d[@"colorMode"]] && depth(m) == [d[@"bitDepth"] intValue] &&
         fabs(rate(m) - [d[@"refreshRate"] doubleValue]) < 0.01;
}

static void apply(id ext, id mode) {
  // Direct first (about 2 s, one blink). The LG once refused some jumps to or from 120 Hz; only then go through 60 Hz.
  [ext performSelector:@selector(setCurrentMode:) withObject:mode];
  for (int i = 0; i < 20 && !same([ext valueForKey:@"currentMode"], describe(mode)); i++) [NSThread sleepForTimeInterval:0.1];
  if (same([ext valueForKey:@"currentMode"], describe(mode))) return;
  for (id m in [ext valueForKey:@"availableModes"])
    if ([[m valueForKey:@"width"] isEqual:[mode valueForKey:@"width"]] && [colorMode(m) isEqual:colorMode(mode)] &&
        depth(m) == depth(mode) && fabs(rate(m) - 60) < 0.01) {
      [ext performSelector:@selector(setCurrentMode:) withObject:m];
      [NSThread sleepForTimeInterval:3];
      break;
    }
  [ext performSelector:@selector(setCurrentMode:) withObject:mode];
}

// The TV's EDID, from macOS's description of the display (CoreDisplay): CoreAnimation's display number first, then
// any external screen online.
static NSData *edid_of(id ext) {
  void *cd = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY);
  CFDictionaryRef (*info)(CGDirectDisplayID) = cd ? dlsym(cd, "CoreDisplay_DisplayCreateInfoDictionary") : NULL;
  if (!info) return nil;
  CGDirectDisplayID ids[17]; uint32_t n = 0;
  @try { ids[n++] = [[ext valueForKey:@"displayId"] unsignedIntValue]; } @catch (NSException *e) {}
  uint32_t online = 0;
  CGGetOnlineDisplayList(16, ids + n, &online);
  for (uint32_t i = 0; i < n + online; i++) {
    if (!ids[i] || CGDisplayIsBuiltin(ids[i])) continue;
    CFDictionaryRef raw = info(ids[i]);
    NSDictionary *d = raw ? CFBridgingRelease(raw) : nil;
    for (NSString *k in @[@"IODisplayEDIDOriginal", @"IODisplayEDID"])
      if ([d[k] isKindOfClass:NSData.class]) return d[k];
  }
  return nil;
}

static int print_info(id ext) {
  BOOL tvled = NO, lldv = NO;
  for (id m in [ext valueForKey:@"availableModes"]) {
    tvled |= [colorMode(m) isEqual:@"DolbyVision"];
    lldv |= [colorMode(m) isEqual:@"DolbyVisionLowLatency"];
  }
  printf("dolbytv %s\ndolby %s\n", tvled ? "yes" : "no", lldv ? "yes" : "no");
  NSData *edid = ext ? edid_of(ext) : nil;
  struct suisui_edid_dv dv = suisui_edid_dolby(edid.bytes, edid.length);
  if (dv.has_target) printf("peak %.0f\nmin %.5f\n", suisui_pq_nits(dv.max_pq), suisui_pq_nits(dv.min_pq));
  else printf("edid %s\n", !edid ? "unavailable" : dv.found ? "dolby block without a target" : "no dolby block");
  return 0;
}

int main(int argc, char **argv) { @autoreleasepool {
  if (argc < 2) { fprintf(stderr, "usage: suisui-mode dolbytv|dolby|hdr10|sdr <fps> | back | info\n"); return 64; }
  NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Suisui"];
  [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *state = [dir stringByAppendingPathComponent:@"saved-mode.plist"];
  id ext = external();
  if (!strcmp(argv[1], "info")) return print_info(ext);   // with no TV: both modes "no"
  if (!ext) { puts("no external display"); return 1; }
  id current = [ext valueForKey:@"currentMode"];

  if (!strcmp(argv[1], "back")) {
    NSDictionary *saved = [NSDictionary dictionaryWithContentsOfFile:state];
    if (!saved) { puts("nothing saved"); return 0; }
    for (id m in [ext valueForKey:@"availableModes"])
      if (same(m, saved)) { if (!same(current, saved)) apply(ext, m); break; }
    [[NSFileManager defaultManager] removeItemAtPath:state error:nil];
    printf("back: %s %.2f Hz\n", [saved[@"colorMode"] UTF8String], [saved[@"refreshRate"] doubleValue]);
  } else {
    // dolbytv: standard (TV-led) Dolby Vision, for Suisui's passthrough output, where the TV decodes the film itself.
    NSString *want = !strcmp(argv[1], "dolbytv") ? @"DolbyVision"
                   : !strcmp(argv[1], "dolby") ? @"DolbyVisionLowLatency"
                   : !strcmp(argv[1], "hdr10") ? @"HDR10_RGBFullRange" : @"RGBFullRange";
    double fps = argc > 2 ? atof(argv[2]) : 0;
    int width = [[current valueForKey:@"width"] intValue];
    // The film's own rate first, then its smallest multiple the TV takes, else 60 Hz; the deepest colour at that rate.
    id best = nil; double bestScore = 1e9;
    for (id m in [ext valueForKey:@"availableModes"]) {
      if ([[m valueForKey:@"width"] intValue] != width || ![colorMode(m) isEqual:want]) continue;
      double score = 1e6;
      for (int k = 1; k <= 5 && fps > 1; k++) if (fabs(rate(m) - fps * k) < 0.02) { score = k; break; }
      if (score == 1e6 && fabs(rate(m) - 60) < 0.01) score = 100;
      score -= depth(m) / 100.0;
      if (score < bestScore) { best = m; bestScore = score; }
    }
    if (!best) { printf("no %s mode\n", want.UTF8String); return 1; }
    if (![[NSFileManager defaultManager] fileExistsAtPath:state]) [describe(current) writeToFile:state atomically:YES];
    if (!same(current, describe(best))) apply(ext, best);
    printf("%s: %.3f Hz %d-bit for a %.3f fps video\n", want.UTF8String, rate(best), depth(best), fps);
  }
  // CADisplay applies the change asynchronously; leave it time before the process ends.
  [NSThread sleepForTimeInterval:1.5];
}}
