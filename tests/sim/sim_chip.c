/* SPDX-License-Identifier: GPL-2.0-or-later */
/* The Mac's side: display controllers as macOS lists them, and the display chip's swaps. The rules come from
 * measurements on a MacBook Air M1 (research/journal.md): one swap per refresh, in order; a swap started while one is
 * still in flight merges into it; the tunnel format needs its layer alone, and the TV in Dolby Vision. */
#include <CoreGraphics/CoreGraphics.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <IOSurface/IOSurface.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "sim.h"

const struct sim_mac sim_macbook_air_m1 = {"MacBook Air M1", true,
    {{"AppleCLCD2", "disp0", false, true}, {"AppleCLCD2", "dispext0", true, true}}, 2};
const struct sim_mac sim_macbook_air_m1_unplugged = {"MacBook Air M1, nothing plugged in", true,
    {{"AppleCLCD2", "disp0", false, true}, {"AppleCLCD2", "dispext0", true, false}}, 2};
const struct sim_mac sim_mac_mini_m4 = {"Mac mini M4", false,
    {{"IOMobileFramebufferShim", "dispext0", true, true}, {"IOMobileFramebufferShim", "dispext1", true, false}}, 2};

enum { LATCH_NS = 1500000, REFUSED = 0xe00002c2, LOST = 0xe00002e3, OBJECT = 0x5100 };

static struct {
    const struct sim_mac *mac;
    struct sim_link link;
    pthread_mutex_t lock;
    uint64_t t0, last_refresh, first_refresh;
    int token, last_token;
    bool unplugged, open_swap;
    struct { IOSurfaceRef layer[4]; } next;
    struct sim_figures fig;
    unsigned seed;
    void (*glass)(void *, const uint8_t *, size_t);
    void *glass_ctx;
    uint64_t due[1024];
} S = {.lock = PTHREAD_MUTEX_INITIALIZER};

static uint64_t now(void)
{
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    return mach_absolute_time() * tb.numer / tb.denom;
}
static uint64_t period(void) { return (uint64_t)(1e9 / S.link.hz); }

void sim_start(const struct sim_mac *mac, struct sim_link link)
{
    pthread_mutex_lock(&S.lock);
    S.mac = mac; S.link = link; S.t0 = now();
    S.last_refresh = S.first_refresh = 0; S.token = S.last_token = 0;
    S.unplugged = S.open_swap = false; S.seed = 1; S.glass = NULL;
    S.fig = (struct sim_figures){.controller = -1};
    pthread_mutex_unlock(&S.lock);
}
void sim_unplug(void) { pthread_mutex_lock(&S.lock); S.unplugged = true; pthread_mutex_unlock(&S.lock); }
void sim_on_glass(void (*fn)(void *, const uint8_t *, size_t), void *ctx) { S.glass = fn; S.glass_ctx = ctx; }
struct sim_figures sim_read(void)
{
    pthread_mutex_lock(&S.lock);
    struct sim_figures f = S.fig;
    if (f.shown) f.refreshes = (int)(S.last_refresh - S.first_refresh) + 1;
    f.repeated = f.refreshes - f.shown;
    pthread_mutex_unlock(&S.lock);
    return f;
}

/* ---- macOS's functions, as Suisui calls them ---- */
kern_return_t IOServiceGetMatchingServices(mach_port_t port, CFDictionaryRef match, io_iterator_t *it)
{
    char want[64] = "";
    CFStringRef c = CFDictionaryGetValue(match, CFSTR("IOProviderClass"));
    if (c) CFStringGetCString(c, want, sizeof(want), kCFStringEncodingUTF8);
    CFRelease(match);
    unsigned left = 0;                                  // the controllers still to list, as bits
    for (int i = 0; i < S.mac->count; i++) if (!strcmp(S.mac->c[i].driver, want)) left |= 1u << i;
    unsigned *state = malloc(sizeof(*state));
    *state = left;
    static unsigned *open[16]; static int n;
    open[n % 16] = state;
    *it = (io_iterator_t)(0x7000 + n++ % 16);
    extern unsigned **sim_iterators; sim_iterators = open;
    return KERN_SUCCESS;
}
unsigned **sim_iterators;
io_object_t IOIteratorNext(io_iterator_t it)
{
    unsigned *left = sim_iterators[it - 0x7000];
    for (int i = 0; i < 4; i++) if (*left & 1u << i) { *left &= ~(1u << i); return (io_object_t)(OBJECT + i); }
    return 0;
}
kern_return_t IOObjectRelease(io_object_t o) { return KERN_SUCCESS; }
boolean_t IOObjectIsEqualTo(io_object_t a, io_object_t b) { return a == b; }
CFTypeRef IORegistryEntryCreateCFProperty(io_registry_entry_t e, CFStringRef key, CFAllocatorRef a, IOOptionBits o)
{
    const struct sim_controller *c = &S.mac->c[e - OBJECT];
    if (CFEqual(key, CFSTR("external"))) return c->external ? CFRetain(kCFBooleanTrue) : NULL;
    if (CFEqual(key, CFSTR("DisplayAttributes")) && c->attached)
        return CFDictionaryCreate(NULL, NULL, NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    return NULL;
}
kern_return_t IORegistryEntryGetParentEntry(io_registry_entry_t e, const io_name_t p, io_registry_entry_t *out) { *out = e; return 0; }
kern_return_t IORegistryEntryGetName(io_registry_entry_t e, io_name_t name) { strlcpy(name, S.mac->c[e - OBJECT].chip, 128); return 0; }

CGError CGGetOnlineDisplayList(uint32_t max, CGDirectDisplayID *ids, uint32_t *n)
{
    *n = S.mac->builtin_screen ? 2 : 1;
    for (uint32_t i = 0; i < *n && i < max; i++) ids[i] = i + (S.mac->builtin_screen ? 1 : 2);
    return kCGErrorSuccess;
}
boolean_t CGDisplayIsBuiltin(CGDirectDisplayID d) { return d == 1; }
CGError CGDisplayHideCursor(CGDirectDisplayID d) { return kCGErrorSuccess; }
CGError CGDisplayShowCursor(CGDirectDisplayID d) { return kCGErrorSuccess; }
int _CGSDefaultConnection(void) { return 1; }
CGError CGSSetConnectionProperty(int a, int b, CFStringRef k, CFTypeRef v) { return kCGErrorSuccess; }

IOReturn IOPMAssertionCreateWithDescription(CFStringRef type, CFStringRef name, CFStringRef d, CFStringRef h, CFStringRef p,
                                            CFTimeInterval timeout, CFStringRef action, IOPMAssertionID *id)
{
    if (!CFEqual(type, kIOPMAssertPreventUserIdleDisplaySleep)) return (IOReturn)REFUSED;
    S.fig.awake++;
    *id = 1;
    return 0;
}
IOReturn IOPMAssertionRelease(IOPMAssertionID id) { S.fig.awake--; return 0; }
IOReturn IOPMAssertionDeclareUserActivity(CFStringRef n, IOPMUserActiveType t, IOPMAssertionID *id)
{
    S.fig.woken = true;
    *id = 2;
    return 0;
}

typedef void *IOMFBRef;
IOReturn IOMobileFramebufferOpen(io_service_t s, task_port_t t, uint32_t type, IOMFBRef *fb)
{
    S.fig.controller = (int)(s - OBJECT);
    *fb = &S;
    return S.mac->c[S.fig.controller].attached ? 0 : (IOReturn)REFUSED;
}
IOReturn IOMobileFramebufferGetMainDisplay(IOMFBRef *fb) { *fb = NULL; return (IOReturn)REFUSED; }
IOReturn IOMobileFramebufferGetDisplaySize(IOMFBRef fb, CGSize *s) { *s = CGSizeMake(3840, 2160); return 0; }

void (*sim_each_swap)(struct sim_link *link);
IOReturn IOMobileFramebufferSwapBegin(IOMFBRef fb, int *token)
{
    if (sim_each_swap) sim_each_swap(&S.link);
    pthread_mutex_lock(&S.lock);
    *token = ++S.token;
    S.open_swap = true;
    memset(&S.next, 0, sizeof(S.next));
    pthread_mutex_unlock(&S.lock);
    return 0;
}
IOReturn IOMobileFramebufferSwapSetLayer(IOMFBRef fb, uint32_t l, IOSurfaceRef s, CGRect src, CGRect dst, uint32_t f)
{
    if (l > 3) return (IOReturn)REFUSED;
    S.next.layer[l] = s;
    return 0;
}
IOReturn IOMobileFramebufferSwapSetEventWait(IOMFBRef fb, uint32_t l, void *ev, uint64_t v) { return 0; }
IOReturn IOMobileFramebufferSwapSetTimestamps(IOMFBRef fb, const uint32_t *k, const uint64_t *v, uint32_t n) { return 0; }

IOReturn IOMobileFramebufferSwapEnd(IOMFBRef fb)
{
    pthread_mutex_lock(&S.lock);
    IOSurfaceRef s = S.next.layer[0];
    bool ok = S.open_swap && s && !S.next.layer[1] && !S.next.layer[2] && !S.next.layer[3] && S.link.dolby_vision &&
              IOSurfaceGetPixelFormat(s) == '===1' && IOSurfaceGetWidth(s) == 3840 && IOSurfaceGetHeight(s) == 2160;
    S.open_swap = false;
    if (!ok) { S.fig.refused++; pthread_mutex_unlock(&S.lock); return (IOReturn)REFUSED; }
    uint64_t t = now(), p = period(), next = (t + LATCH_NS - S.t0) / p + 1;
    if (S.last_refresh && S.t0 + S.last_refresh * p > t) {
        S.fig.merged++;                                 // the previous one isn't on the glass yet: this one replaces it
        next = S.last_refresh;
    } else {
        S.fig.shown++;
    }
    if (!S.first_refresh) S.first_refresh = next;
    S.last_refresh = next;
    S.last_token = S.token;
    S.due[S.token % 1024] = S.t0 + next * p;
    if (S.glass) {
        IOSurfaceLock(s, kIOSurfaceLockReadOnly, NULL);
        S.glass(S.glass_ctx, IOSurfaceGetBaseAddress(s), IOSurfaceGetBytesPerRow(s));
        IOSurfaceUnlock(s, kIOSurfaceLockReadOnly, NULL);
    }
    pthread_mutex_unlock(&S.lock);
    return 0;
}
IOReturn IOMobileFramebufferSwapWait(IOMFBRef fb, int token, int seconds)
{
    pthread_mutex_lock(&S.lock);
    if (S.unplugged) { pthread_mutex_unlock(&S.lock); usleep(20000); return (IOReturn)LOST; }
    // Threads waiting for the same refresh wake one after the other, in no set order.
    uint64_t due = S.due[token % 1024] + (uint64_t)(S.link.jitter_us ? rand_r(&S.seed) % S.link.jitter_us : 0) * 1000;
    pthread_mutex_unlock(&S.lock);
    for (uint64_t t; (t = now()) < due;) usleep((useconds_t)((due - t) / 1000 + 1));
    return 0;
}
