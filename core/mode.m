/* SPDX-License-Identifier: GPL-2.0-or-later */
// suisui-mode <dolbytv|dolby|hdr10|sdr|rate> <fps> [ac3|eac3|truehd] | sound back | back | info: puts the external display in the video's dynamic range
// at its frame rate, as an Apple TV's "match content" or Kodi does, then restores the mode saved before the first
// switch. info prints which Dolby Vision modes the TV offers and its low-latency target from its EDID.
// dolbytv = standard (TV-led) Dolby Vision, the one Suisui needs; dolby = low-latency Dolby Vision; rate = the frame
// rate only. With a codec, the TV's sound is put in that Dolby format first and held until back; sound back undoes
// only that. A TV without HDR10 (or SDR) modes still gets the rate; Dolby Vision is required.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include "edid_dv.h"
#include "mode_pick.h"
#include "sound.h"

static bool has_builtin_screen(void) {
  CGDirectDisplayID ids[16];
  uint32_t n = 0;
  if (CGGetOnlineDisplayList(16, ids, &n)) return true;
  for (uint32_t i = 0; i < n; i++)
    if (CGDisplayIsBuiltin(ids[i])) return true;
  return false;
}

static NSUInteger mode_count(id d) { return [[d valueForKey:@"availableModes"] count]; }

// The TV: the external display; on a Mac without a built-in screen (Mac mini's HDMI port), the main one. macOS also
// lists ports with nothing plugged in, as external displays with no modes: never those.
static id external(void) {
  Class ca = NSClassFromString(@"CADisplay");
  for (id d in [ca valueForKey:@"displays"])
    if ([[d valueForKey:@"displayType"] intValue] == 1 && mode_count(d)) return d;
  id main = has_builtin_screen() ? nil : [ca valueForKey:@"mainDisplay"];
  return mode_count(main) ? main : nil;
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
  // For bug reports, apart from what players read.
  for (id d in [NSClassFromString(@"CADisplay") valueForKey:@"displays"])
    fprintf(stderr, "macOS lists: type %d, %lu modes%s\n", [[d valueForKey:@"displayType"] intValue],
            (unsigned long)mode_count(d), [d isEqual:ext] ? " (the TV)" : "");
  BOOL tvled = NO, lldv = NO;
  for (id m in [ext valueForKey:@"availableModes"]) {
    tvled |= [colorMode(m) isEqual:@"DolbyVision"];
    lldv |= [colorMode(m) isEqual:@"DolbyVisionLowLatency"];
  }
  printf("dolbytv %s\ndolby %s\n", tvled ? "yes" : "no", lldv ? "yes" : "no");
  NSData *edid = ext ? edid_of(ext) : nil;
  struct suisui_edid_dv dv = suisui_edid_dolby(edid.bytes, edid.length);
  if (dv.has_target) printf("peak %.0f\nmin %.5f\n", suisui_pq_nits(dv.max_pq), suisui_pq_nits(dv.min_pq));
  NSString *output = sound_output();
  if (output) printf("sound %s\n", output.UTF8String);
  if (!dv.has_target) printf("edid %s\n", !edid ? "unavailable" : dv.found ? "dolby block without a target" : "no dolby block");
  return 0;
}

int main(int argc, char **argv) { @autoreleasepool {
  if (argc < 2) { fprintf(stderr, "usage: suisui-mode dolbytv|dolby|hdr10|sdr|rate <fps> | back | info\n"); return 64; }
  NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Suisui"];
  [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *state = [dir stringByAppendingPathComponent:@"saved-mode.plist"];
  NSString *sound = [dir stringByAppendingPathComponent:@"saved-sound"];
  if (!strcmp(argv[1], "sound")) { sound_back(sound); return 0; }
  if (!strcmp(argv[1], "hold-sound") && argc > 3) return sound_hold(argv[2], atoi(argv[3]), sound);
  id ext = external();
  if (!strcmp(argv[1], "info")) return print_info(ext);   // with no TV: both modes "no"
  if (!ext) { sound_back(sound); puts("no external display"); return 1; }
  id current = [ext valueForKey:@"currentMode"];

  if (!strcmp(argv[1], "back")) {
    NSDictionary *saved = [NSDictionary dictionaryWithContentsOfFile:state];
    if (!saved) { sound_back(sound); puts("nothing saved"); return 0; }
    NSArray *modes = [ext valueForKey:@"availableModes"];
    // Mac mini (M4): Dolby Vision straight to HDR10 left a green picture, so it goes through SDR first.
    if (!has_builtin_screen() && suisui_range_of(colorMode(current).UTF8String) >= SUISUI_RANGE_DV &&
        suisui_range_of([saved[@"colorMode"] UTF8String]) == SUISUI_RANGE_HDR)
      for (id m in modes)
        if ([[m valueForKey:@"width"] isEqual:saved[@"width"]] && [[m valueForKey:@"height"] isEqual:saved[@"height"]] &&
            suisui_range_of(colorMode(m).UTF8String) == SUISUI_RANGE_SDR &&
            fabs(rate(m) - [saved[@"refreshRate"] doubleValue]) < 0.01) { apply(ext, m); current = m; break; }
    for (id m in modes)
      if (same(m, saved)) { if (!same(current, saved)) apply(ext, m); break; }
    [[NSFileManager defaultManager] removeItemAtPath:state error:nil];
    sound_back(sound);   // after the picture: before it, the TV would blink out of Dolby Vision once more
    printf("back: %s %.2f Hz\n", [saved[@"colorMode"] UTF8String], [saved[@"refreshRate"] doubleValue]);
  } else {
    int want = !strcmp(argv[1], "dolbytv") ? SUISUI_RANGE_DV : !strcmp(argv[1], "dolby") ? SUISUI_RANGE_LLDV
             : !strcmp(argv[1], "hdr10") ? SUISUI_RANGE_HDR : !strcmp(argv[1], "sdr") ? SUISUI_RANGE_SDR
             : SUISUI_RANGE_KEEP;
    double fps = argc > 2 ? atof(argv[2]) : 0;
    NSArray *modes = [ext valueForKey:@"availableModes"];
    struct suisui_mode *list = calloc(modes.count + 1, sizeof(*list));
    int n = 0, cur = -1;
    for (id m in modes) {
      list[n] = (struct suisui_mode){colorMode(m).UTF8String, [[m valueForKey:@"width"] intValue], rate(m), depth(m)};
      if (cur < 0 && same(m, describe(current))) cur = n;
      n++;
    }
    // The current mode may be missing from the list (a virtual one): compared as it is.
    if (cur < 0) { list[n] = (struct suisui_mode){colorMode(current).UTF8String, [[current valueForKey:@"width"] intValue],
                                                   rate(current), depth(current)}; cur = n++; }
    int pick = suisui_mode_pick(list, n, cur, want, fps, want == SUISUI_RANGE_DV || want == SUISUI_RANGE_LLDV);
    if (pick < 0 || pick >= (int)modes.count) {
      if (pick >= 0 && argc > 3) sound_start(argv[3], sound);
      printf(pick < 0 ? "no %s mode\n" : "%s: already in it\n", argv[1]);
      return pick < 0 ? 1 : 0;
    }
    id best = modes[pick];
    if (want != SUISUI_RANGE_KEEP && suisui_range_of(list[pick].color) != want) printf("no %s mode on this TV: frame rate only\n", argv[1]);
    free(list);
    if (![[NSFileManager defaultManager] fileExistsAtPath:state]) [describe(current) writeToFile:state atomically:YES];
    printf("%s: %s %.3f Hz %d-bit for a %.3f fps video\n", argv[1], colorMode(best).UTF8String, rate(best), depth(best), fps);
    if (argc > 3) sound_start(argv[3], sound);
    if (same(current, describe(best))) return 0;   // nothing to change: no blink
    apply(ext, best);
  }
  // CADisplay applies the change asynchronously; leave it time before the process ends.
  [NSThread sleepForTimeInterval:1.5];
}}
