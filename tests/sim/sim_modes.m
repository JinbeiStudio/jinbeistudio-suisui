/* SPDX-License-Identifier: GPL-2.0-or-later */
// The LG C4's modes and mode changes, for suisui-mode: linked with core/mode.m in place of macOS's CADisplay. The state
// lives in files, as each command is its own process. SUISUI_SIM=air|mini|unplugged|none, SUISUI_SIM_DIR=folder (mode, log).
#import <CoreAudio/CoreAudio.h>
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

// macOS keeps an external display with no modes for a port with nothing plugged in (seen on a MacBook Air M1).
@interface SimEmptyPort : NSObject
@end
@implementation SimEmptyPort
- (NSNumber *)displayType { return @1; }
- (NSNumber *)displayId { return @0; }
- (NSArray *)availableModes { return @[]; }
- (id)currentMode { return mode(@"range:undefined", 0, 0); }
- (void)setCurrentMode:(id)m { abort(); }
@end

@implementation SimDisplay
// On the Mac mini, the HDMI port is the main display, listed beside its empty USB-C port.
+ (NSArray *)displays
{
    if (mac("none")) return @[];
    if (mac("unplugged")) return @[[SimEmptyPort new]];
    return mac("mini") ? @[[SimEmptyPort new], [SimDisplay new]] : @[[SimDisplay new]];
}
+ (id)mainDisplay { return mac("none") || mac("unplugged") ? nil : [SimDisplay new]; }
- (NSNumber *)displayType { return mac("mini") ? @0 : @1; }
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

// The TV's sound device: one stream, in the format named in the file "sound" (lpcm without it), each change logged.
static AudioStreamBasicDescription sound_format(UInt32 id)
{
    return (AudioStreamBasicDescription){.mFormatID = id, .mChannelsPerFrame = 2,
        .mSampleRate = id == 'mtc+' ? 768000 : id == 'cec3' || id == 'cc+3' ? 192000 : 48000};
}
OSStatus AudioObjectGetPropertyData(AudioObjectID o, const AudioObjectPropertyAddress *a, UInt32 qn, const void *q,
                                    UInt32 *size, void *out)
{
    UInt32 one = a->mSelector == kAudioDevicePropertyTransportType ? kAudioDeviceTransportTypeDisplayPort : 7;
    NSString *now = [NSString stringWithContentsOfFile:path(@"sound") encoding:NSUTF8StringEncoding error:nil];
    AudioStreamBasicDescription f = sound_format(now.length == 4 ? CFSwapInt32HostToBig(*(const UInt32 *)now.UTF8String) : 'lpcm');
    const AudioStreamRangedDescription all[] = {{sound_format('lpcm')}, {sound_format('cac3')}, {sound_format('cec3')}, {sound_format('cc+3')}, {sound_format('mtc+')}};
    const void *from = &one;
    UInt32 n = sizeof(one);
    if (a->mSelector == kAudioStreamPropertyPhysicalFormat) from = &f, n = sizeof(f);
    if (a->mSelector == kAudioStreamPropertyAvailablePhysicalFormats) from = all, n = sizeof(all);
    // As on the real one: while the TV's sound is in a Dolby format, macOS's own output is the Mac's speakers.
    if (a->mSelector == kAudioHardwarePropertyDefaultOutputDevice && f.mFormatID != 'lpcm') one = 8;
    if (a->mSelector == kAudioDevicePropertyTransportType && o == 8) one = kAudioDeviceTransportTypeBuiltIn;
    CFStringRef uid = CFSTR("SIM-C4");
    if (a->mSelector == kAudioDevicePropertyDeviceUID) from = &uid, n = sizeof(uid);
    if (*size < n) return kAudioHardwareBadPropertySizeError;
    memcpy(out, from, n);
    *size = n;
    return noErr;
}
OSStatus AudioObjectSetPropertyData(AudioObjectID o, const AudioObjectPropertyAddress *a, UInt32 qn, const void *q,
                                    UInt32 size, const void *in)
{
    UInt32 id = CFSwapInt32HostToBig(((const AudioStreamBasicDescription *)in)->mFormatID);
    NSString *name = [[NSString alloc] initWithBytes:&id length:4 encoding:NSUTF8StringEncoding];
    [name writeToFile:path(@"sound") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    FILE *f = fopen(path(@"log").UTF8String, "a");
    fprintf(f, "sound %s|", name.UTF8String);
    fclose(f);
    return noErr;
}
