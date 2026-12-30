/* SPDX-License-Identifier: GPL-2.0-or-later */
// The LG C4's modes and mode changes, for suisui-mode: linked with core/mode.m in place of macOS's CADisplay. The state
// lives in files, as each command is its own process. SUISUI_SIM=air|mini|none, SUISUI_SIM_DIR=folder (mode, log).
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

static NSString *path(NSString *n) { return [@(getenv("SUISUI_SIM_DIR")) stringByAppendingPathComponent:n]; }
static bool mac(const char *n) { return !strcmp(getenv("SUISUI_SIM") ?: "", n); }

@interface SimMode : NSObject
@property NSNumber *width, *height, *refreshRate, *bitDepth;
@property NSString *colorMode;
@end
@implementation SimMode
- (NSString *)line { return [NSString stringWithFormat:@"%@ %.3f", self.colorMode, self.refreshRate.doubleValue]; }
@end

static SimMode *mode(NSString *color, double hz, int bits)
{
    SimMode *m = [SimMode new];
    m.width = @3840; m.height = @2160; m.refreshRate = @(hz); m.bitDepth = @(bits); m.colorMode = color;
    return m;
}

@interface SimDisplay : NSObject
@end
@implementation SimDisplay
+ (NSArray *)displays { return mac("none") ? @[] : @[[SimDisplay new]]; }
+ (id)mainDisplay { return mac("none") ? nil : [SimDisplay new]; }
- (NSNumber *)displayType { return @1; }
- (NSNumber *)displayId { return @0; }
// The LG C4's 3840x2160 modes, recorded from the real one on Dec 30 (macOS 27.0): macOS's names, in its order. Its film
// rate is 23.98, and Dolby Vision stops at 60 Hz.
- (NSArray *)availableModes
{
    static NSMutableArray *all;
    if (all) return all;
    all = [NSMutableArray new];
    const struct { const char *color; int bits; double top; } f[] = {
        {"HDR10_RGBFullRange", 12, 120}, {"HDR10_RGBFullRange", 10, 120}, {"HDR10_422LimitedRange", 12, 60},
        {"HDR10_422LimitedRange", 10, 120}, {"HDR10_444LimitedRange", 10, 120}, {"YCbCr444LimitedRange", 10, 120},
        {"YCbCr444LimitedRange", 8, 120}, {"YCbCr422LimitedRange", 10, 120}, {"YCbCr422LimitedRange", 8, 120},
        {"RGBFullRange", 10, 120}, {"RGBFullRange", 8, 120}, {"RGBLimitedRange", 8, 120}, {"DolbyVision", 12, 60},
        {"DolbyVisionLowLatency", 12, 60}};
    const double hz[] = {120, 119.88, 100, 60, 59.94, 50, 30, 29.97, 25, 24, 23.98};
    for (int i = 0; i < 14; i++)
        for (int k = 0; k < 11; k++)
            if (hz[k] <= f[i].top) [all addObject:mode(@(f[i].color), hz[k], f[i].bits)];
    return all;
}
- (id)currentMode
{
    NSString *now = [NSString stringWithContentsOfFile:path(@"mode") encoding:NSUTF8StringEncoding error:nil];
    for (SimMode *m in self.availableModes)
        if ([m.line isEqual:now]) return m;       // the deepest comes first
    return nil;
}
// Applied a moment later, as on the TV, and logged: on the Mac mini, Dolby Vision straight to HDR10 shows green.
- (void)setCurrentMode:(SimMode *)m
{
    NSString *from = [self.currentMode line];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_global_queue(0, 0), ^{
        bool green = mac("mini") && [from hasPrefix:@"DolbyVision"] && [m.colorMode hasPrefix:@"HDR10"];
        FILE *f = fopen(path(@"log").UTF8String, "a");
        fprintf(f, "%s%s|", m.line.UTF8String, green ? " GREEN" : "");
        fclose(f);
        [m.line writeToFile:path(@"mode") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    });
}
@end

// suisui-mode asks for CADisplay by name: it gets the simulated one, never the real screen.
Class NSClassFromString(NSString *name)
{
    if ([name isEqual:@"CADisplay"]) return SimDisplay.class;
    fprintf(stderr, "sim: unexpected class %s\n", name.UTF8String);
    abort();
}

CGError CGGetOnlineDisplayList(uint32_t max, CGDirectDisplayID *ids, uint32_t *n)
{
    *n = 1;
    if (max && ids) ids[0] = mac("mini") ? 2 : 1;
    return kCGErrorSuccess;
}
boolean_t CGDisplayIsBuiltin(CGDirectDisplayID d) { return d == 1; }
