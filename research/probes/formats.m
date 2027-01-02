/* SPDX-License-Identifier: GPL-2.0-or-later */
// Which picture formats does this Mac's display chip really show in Dolby Vision mode? Each test shows a big white number
// for 4 seconds over a plain blue window: a number means the chip showed our picture, plain blue (any tint) that it
// ignored it. It also counts what the chip itself reports, then puts the screen back and prints a report.
// Save your work first. Ctrl-C stops and restores the screen. Needs suisui-mode (Homebrew's mpv-suisui) on the PATH.
// Build: clang -fobjc-arc formats.m -o formats -framework Cocoa -framework IOKit -framework IOSurface \
//          -F/System/Library/PrivateFrameworks -framework IOMobileFramebuffer
// Usage: formats            (about 90 seconds)
//        formats --here     (no mode change, on any screen: only checks that the program works)
#import <Cocoa/Cocoa.h>
#import <IOKit/IOKitLib.h>
#import <IOSurface/IOSurface.h>
#include <sys/sysctl.h>

typedef void *IOMFBRef;
extern IOReturn IOMobileFramebufferOpen(io_service_t, task_port_t, uint32_t, IOMFBRef *);
extern IOReturn IOMobileFramebufferGetDisplaySize(IOMFBRef, CGSize *);
extern IOReturn IOMobileFramebufferSwapBegin(IOMFBRef, int *);
extern IOReturn IOMobileFramebufferSwapSetLayer(IOMFBRef, uint32_t, IOSurfaceRef, CGRect, CGRect, uint32_t);
extern IOReturn IOMobileFramebufferSwapEnd(IOMFBRef);
extern IOReturn IOMobileFramebufferSwapWait(IOMFBRef, int, int);
extern IOReturn IOMobileFramebufferFrameInfo(IOMFBRef, void *callback, void *ctx, uint32_t count, ...);
extern CFRunLoopSourceRef IOMobileFramebufferGetRunLoopSource(IOMFBRef, uint32_t);
extern const char **IOMobileFramebufferSupportedFrameInfo(IOMFBRef);

static IOMFBRef fb;
static int W, H;
static bool here;
static NSWindow *window;
static NSMutableString *report;

static void say(NSString *f, ...)
{
    va_list a;
    va_start(a, f);
    NSString *s = [[NSString alloc] initWithFormat:f arguments:a];
    va_end(a);
    printf("%s\n", s.UTF8String);
    @synchronized(report) { [report appendFormat:@"%@\n", s]; }
}

// What the chip reports for each refresh it showed: how many, and how many different pictures (by checksum).
static int refreshes;
static NSMutableSet *pictures;
static bool has_checksum;
static void on_frame(IOMFBRef f, uint32_t seq, CFDictionaryRef info, void *ctx)
{
    id sum = ((__bridge NSDictionary *)info)[@"Blend_CRC"];
    @synchronized(pictures) {
        refreshes++;
        if (sum) { has_checksum = true; [pictures addObject:sum]; }
    }
}

static bool has_builtin_screen(void)
{
    for (NSScreen *s in NSScreen.screens)
        if (CGDisplayIsBuiltin([s.deviceDescription[@"NSScreenNumber"] unsignedIntValue])) return true;
    return false;
}

static NSScreen *target_screen(void)
{
    if (here) return NSScreen.mainScreen;
    for (NSScreen *s in NSScreen.screens)
        if (!CGDisplayIsBuiltin([s.deviceDescription[@"NSScreenNumber"] unsignedIntValue])) return s;
    return nil;
}

// The controller with the screen: an external one in use, else the main one on a Mac without a built-in screen.
static bool open_display(void)
{
    if (fb) IOMobileFramebufferFrameInfo(fb, NULL, NULL, 0, NULL);      // the previous mode's
    fb = NULL;
    io_service_t main_one = 0, pick = 0;
    for (NSString *driver in @[@"AppleCLCD2", @"IOMobileFramebufferShim"]) {
        io_iterator_t it;
        if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(driver.UTF8String), &it)) continue;
        for (io_service_t s; (s = IOIteratorNext(it));) {
            NSDictionary *p = nil;
            CFMutableDictionaryRef raw = NULL;
            if (!IORegistryEntryCreateCFProperties(s, &raw, NULL, 0)) p = CFBridgingRelease(raw);
            bool external = [p[@"external"] boolValue], used = p[@"DisplayAttributes"] != nil;
            if (external && used && !pick && !here) pick = s;
            if (!external && !main_one) main_one = s;
        }
        IOObjectRelease(it);
    }
    if (!pick && (here || !has_builtin_screen())) pick = main_one;
    if (!pick || IOMobileFramebufferOpen(pick, mach_task_self(), 0, &fb) || !fb) return false;
    CGSize size = {0};
    IOMobileFramebufferGetDisplaySize(fb, &size);
    W = (int)size.width;
    H = (int)size.height;
    io_name_t name = "?";
    io_registry_entry_t parent;
    if (!IORegistryEntryGetParentEntry(pick, kIOServicePlane, &parent)) IORegistryEntryGetName(parent, name);
    id layers = CFBridgingRelease(IORegistryEntryCreateCFProperty(pick, CFSTR("IOMFBNumLayers"), NULL, 0));
    say(@"display: %s, %dx%d, IOMFBNumLayers %@", name, W, H,
        layers ? [[[layers description] componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
                  componentsJoinedByString:@""] : @"not listed");
    return W > 0 && H > 0;
}

static void listen_to_chip(void)
{
    CFRunLoopSourceRef src = IOMobileFramebufferGetRunLoopSource(fb, 3);
    if (src) CFRunLoopAddSource(CFRunLoopGetMain(), src, kCFRunLoopCommonModes);
    const char **all = IOMobileFramebufferSupportedFrameInfo(fb), *k[2] = {NULL, NULL};
    int n = 0;
    for (int i = 0; all && all[i]; i++)
        if (!strcmp(all[i], "Blend_CRC") || !strcmp(all[i], "Presentation_time")) if (n < 2) k[n++] = all[i];
    if (!n || IOMobileFramebufferFrameInfo(fb, on_frame, NULL, n, k[0], k[1], NULL)) say(@"the chip's own report isn't available");
}

// Seven-segment digits: which of top, upper left, upper right, middle, lower left, lower right, bottom are lit.
static bool lit(int test, int variant, int x, int y)
{
    static const char *seg[] = {"1110111", "0010010", "1011101", "1011011", "0111010", "1101011", "1101111", "1010010",
                                "1111111", "1111011"};
    int h = H / 2, w = h / 2, t = h / 10, top = H / 4, digits = test > 9 ? 2 : 1;
    // A bar that comes and goes makes two different pictures, which the chip's checksums can tell apart.
    if (variant && y > H - H / 10 && y < H - H / 20 && x > W / 4 && x < W * 3 / 4) return true;
    for (int i = 0; i < digits; i++) {
        int left = W / 2 - digits * (w + t) / 2 + i * (w + t * 2), a = x - left, b = y - top;
        if (a < 0 || a >= w || b < 0 || b >= h) continue;
        const char *s = seg[digits == 2 && !i ? test / 10 : test % 10];
        if (s[0] == '1' && b < t) return true;
        if (s[1] == '1' && a < t && b < h / 2) return true;
        if (s[2] == '1' && a >= w - t && b < h / 2) return true;
        if (s[3] == '1' && abs(b - h / 2) < t / 2) return true;
        if (s[4] == '1' && a < t && b >= h / 2) return true;
        if (s[5] == '1' && a >= w - t && b >= h / 2) return true;
        if (s[6] == '1' && b >= h - t) return true;
    }
    return false;
}

static IOSurfaceRef picture(uint32_t format, int test, int variant)
{
    NSMutableDictionary *d = [@{(id)kIOSurfaceWidth: @(W), (id)kIOSurfaceHeight: @(H),
                                (id)kIOSurfacePixelFormat: @(format), (id)kIOSurfaceCacheMode: @(0x700)} mutableCopy];
    bool planes = format == '===2' || format == '===3';
    size_t row = ((size_t)W * 2 + 63) & ~63ul, crow = format == '===2' ? row * 2 : row, full = ((size_t)W * 4 + 63) & ~63ul;
    if (planes) {
        // 12-bit samples at the top of 16: luma, then Cb/Cr side by side, full width for ===2 (4:4:4, our guess).
        size_t first = (row * H + 16383) & ~16383ul, second = (crow * H + 16383) & ~16383ul;
        d[(id)kIOSurfacePlaneInfo] = @[
            @{(id)kIOSurfacePlaneWidth: @(W), (id)kIOSurfacePlaneHeight: @(H), (id)kIOSurfacePlaneBytesPerElement: @2,
              (id)kIOSurfacePlaneBytesPerRow: @(row), (id)kIOSurfacePlaneOffset: @0, (id)kIOSurfacePlaneSize: @(first)},
            @{(id)kIOSurfacePlaneWidth: @(format == '===2' ? W : W / 2), (id)kIOSurfacePlaneHeight: @(H),
              (id)kIOSurfacePlaneBytesPerElement: @4, (id)kIOSurfacePlaneBytesPerRow: @(crow),
              (id)kIOSurfacePlaneOffset: @(first), (id)kIOSurfacePlaneSize: @(second)}];
        d[(id)kIOSurfaceAllocSize] = @(first + second);
    } else {
        d[(id)kIOSurfaceBytesPerElement] = @4;
        d[(id)kIOSurfaceBytesPerRow] = @(full);
    }
    IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef)d);
    if (!s) return NULL;
    IOSurfaceLock(s, 0, NULL);
    uint8_t *base = planes ? IOSurfaceGetBaseAddressOfPlane(s, 0) : IOSurfaceGetBaseAddress(s);
    dispatch_apply(H, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t y) {
        if (planes) {
            uint16_t *p = (uint16_t *)(base + y * row);
            for (int x = 0; x < W; x++) p[x] = (lit(test, variant, x, (int)y) ? 3760 : 256) << 4;
        } else {
            uint32_t *p = (uint32_t *)(base + y * full);
            for (int x = 0; x < W; x++) p[x] = lit(test, variant, x, (int)y) ? 0xffffffff : format == 'ARGB' ? 0x000000ff : 0xff000000;
        }
    });
    if (planes) {
        uint16_t *c = IOSurfaceGetBaseAddressOfPlane(s, 1);
        for (size_t i = 0; i < crow / 2 * H; i++) c[i] = 2048 << 4;
    }
    IOSurfaceUnlock(s, 0, NULL);
    return s;
}

static void run_test(int test, const char *mode, uint32_t format)
{
    char name[5] = {(char)(format >> 24), (char)(format >> 16), (char)(format >> 8), (char)format, 0};
    IOSurfaceRef s[2] = {picture(format, test, 0), picture(format, test, 1)};
    if (!s[0] || !s[1]) { say(@"#%-2d %-9s %s: macOS can't make this picture", test, mode, name); return; }
    usleep(300000);
    @synchronized(pictures) { refreshes = 0; [pictures removeAllObjects]; }
    CGRect r = CGRectMake(0, 0, W, H);
    int sent = 0, shown = 0, cleared = 0;
    IOReturn bad = 0;
    for (NSDate *end = [NSDate dateWithTimeIntervalSinceNow:4]; end.timeIntervalSinceNow > 0 && !bad; sent++) {
        int token = 0;
        bad = IOMobileFramebufferSwapBegin(fb, &token);
        if (!bad) bad = IOMobileFramebufferSwapSetLayer(fb, 0, s[sent / 12 % 2], r, r, 0);
        // Layers the chip doesn't have are refused here, which is fine.
        cleared = 0;
        for (uint32_t k = 1; k < 16 && !bad; k++)
            if (!IOMobileFramebufferSwapSetLayer(fb, k, NULL, CGRectZero, CGRectZero, 0)) cleared++;
        IOReturn e = IOMobileFramebufferSwapEnd(fb);
        if (!bad) bad = e;
        if (!bad && !IOMobileFramebufferSwapWait(fb, token, 1)) shown++;
    }
    usleep(300000);
    int seen, different;
    @synchronized(pictures) { seen = refreshes; different = (int)pictures.count; }
    say(@"#%-2d %-9s %s, %d layers cleared: %@; sent %d, wait ok %d; chip: %d refreshes, %@", test, mode, name, cleared,
        bad ? [NSString stringWithFormat:@"REFUSED 0x%x", bad] : @"accepted", sent, shown, seen,
        has_checksum ? [NSString stringWithFormat:@"%d different pictures", different] : @"no checksums");
    CFRelease(s[0]);
    CFRelease(s[1]);
}

static void window_alone(const char *mode)
{
    @synchronized(pictures) { refreshes = 0; [pictures removeAllObjects]; }
    sleep(2);
    @synchronized(pictures) {
        say(@"--  %-9s the blue window alone; chip: %d refreshes, %d different pictures", mode, refreshes, (int)pictures.count);
    }
}

static bool tool(NSArray *args)
{
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/env"];
    t.arguments = [@[@"suisui-mode"] arrayByAddingObjectsFromArray:args];
    NSPipe *p = [NSPipe pipe];
    t.standardOutput = p;
    if (![t launchAndReturnError:nil]) return false;
    NSString *out = [[NSString alloc] initWithData:[p.fileHandleForReading readDataToEndOfFile] encoding:NSUTF8StringEncoding];
    [t waitUntilExit];
    say(@"suisui-mode %@: %@", [args componentsJoinedByString:@" "],
        [[out stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] stringByReplacingOccurrencesOfString:@"\n" withString:@"; "]);
    return t.terminationStatus == 0;
}

static void finish(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (fb) IOMobileFramebufferFrameInfo(fb, NULL, NULL, 0, NULL);
        if (!here) tool(@[@"back"]);
        printf("\n===== report: please copy from here =====\n%s===== end, plus the numbers you saw =====\n", report.UTF8String);
        fflush(stdout);
        exit(0);
    });
}

// The blue window, over everything on the tested screen.
static bool cover(void)
{
    __block bool ok = false;
    dispatch_sync(dispatch_get_main_queue(), ^{
        NSScreen *s = target_screen();
        if (!s) return;
        if (!window) {
            window = [[NSWindow alloc] initWithContentRect:s.frame styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered defer:NO];
            window.backgroundColor = [NSColor colorWithSRGBRed:0 green:0 blue:0.6 alpha:1];
            window.level = CGShieldingWindowLevel();
            window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary;
            CGDisplayHideCursor(kCGDirectMainDisplay);
        }
        [window setFrame:s.frame display:YES];
        [window orderFrontRegardless];
        ok = true;
    });
    return ok;
}

static void tests(void)
{
    static const uint32_t formats[] = {'===1', '===2', '===3'};
    const struct { const char *name; NSArray *args; } modes[] = {
        {"DV 23.976", @[@"dolbytv", @"23.976"]}, {"DV 60", @[@"dolbytv", @"60"]}, {"SDR 60", @[@"sdr", @"60"]}};
    int n = 0;
    for (int m = 0; m < (here ? 1 : 3); m++) {
        if (!here && !tool(modes[m].args)) { say(@"this mode isn't available"); continue; }
        if (!here) sleep(3);
        if (!cover() || !open_display()) { say(@"no screen to test on"); break; }
        dispatch_sync(dispatch_get_main_queue(), ^{ listen_to_chip(); });
        sleep(1);
        const char *name = here ? "as it is" : modes[m].name;
        window_alone(name);                  // what "ignored" looks like to the chip
        run_test(++n, name, 'ARGB');         // known to show: the check that the test itself works
        for (int f = 0; f < 3; f++) run_test(++n, name, formats[f]);
    }
    finish();
}

int main(int argc, char **argv) { @autoreleasepool {
    setvbuf(stdout, NULL, _IONBF, 0);
    here = argc > 1 && !strcmp(argv[1], "--here");
    report = [NSMutableString new];
    pictures = [NSMutableSet new];
    char model[64] = "", chip[64] = "";
    size_t a = sizeof(model), b = sizeof(chip);
    sysctlbyname("hw.model", model, &a, NULL, 0);
    sysctlbyname("machdep.cpu.brand_string", chip, &b, NULL, 0);
    say(@"%s, %s, macOS %@", model, chip, NSProcessInfo.processInfo.operatingSystemVersionString);
    [NSApplication sharedApplication];
    NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
    signal(SIGINT, SIG_IGN);
    dispatch_source_t stop = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0, dispatch_get_global_queue(0, 0));
    dispatch_source_set_event_handler(stop, ^{ finish(); });
    dispatch_resume(stop);
    // Whatever happens, the screen comes back.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{ finish(); });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ tests(); });
    [NSApp run];
}}
