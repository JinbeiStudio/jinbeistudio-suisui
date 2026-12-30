/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Suisui display: see include/suisui_display.h. */
#include "suisui_display.h"
#include "display_pick.h"

#include <fcntl.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#include <CoreGraphics/CoreGraphics.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <IOSurface/IOSurface.h>

typedef void *IOMFBRef;
/* Private functions a macOS may lack: weak, so that a player still starts there, without this output. */
#define MAY_LACK extern __attribute__((weak_import))
MAY_LACK IOReturn IOMobileFramebufferOpen(io_service_t, task_port_t, uint32_t, IOMFBRef *);
MAY_LACK IOReturn IOMobileFramebufferGetMainDisplay(IOMFBRef *);
MAY_LACK IOReturn IOMobileFramebufferGetDisplaySize(IOMFBRef, CGSize *);
MAY_LACK IOReturn IOMobileFramebufferSwapBegin(IOMFBRef, int *);
MAY_LACK IOReturn IOMobileFramebufferSwapSetLayer(IOMFBRef, uint32_t, IOSurfaceRef, CGRect, CGRect, uint32_t);
MAY_LACK IOReturn IOMobileFramebufferSwapEnd(IOMFBRef);
MAY_LACK IOReturn IOMobileFramebufferSwapWait(IOMFBRef, int, int);
MAY_LACK IOReturn IOMobileFramebufferSwapSetEventWait(IOMFBRef, uint32_t, void *, uint64_t);
/* Swap timestamps: kinds 1-7, values in mach host time. QuartzCore sets kind 1 = target presentation time. */
MAY_LACK IOReturn IOMobileFramebufferSwapSetTimestamps(IOMFBRef, const uint32_t *, const uint64_t *, uint32_t);

extern char **environ;

/* The player packs ahead while one frame is on screen, one may still be read by the chip and some are queued. */
enum { TW = SUISUI_TUNNEL_W, TH = SUISUI_TUNNEL_H, SLOTS = 8, QMAX = 4 };

struct suisui_display {
    struct suisui_display_opts o;
    IOMFBRef fb;
    IOSurfaceRef ring[SLOTS];
    CGRect dst;
    id fence;                   /* IOSurfaceSharedEvent for fenced swaps */
    bool cursor_hidden;
    uint64_t fence_value;
    pid_t cover;
    pthread_t presenter;
    bool presenting, stop, failed;
    pthread_mutex_t lock;
    pthread_cond_t cond;
    bool in_flight;             /* presenter is submitting or waiting for a swap to show */
    int q_slot[QMAX];
    uint64_t q_seq[QMAX], flip_seq;
    int q_head, q_count, q_depth;
    int pending;                /* slot on screen from now on (-1 = none yet) */
    int previous;               /* slot shown before it: on the glass until pending's swap completes (-1 = none) */
    uint64_t pending_seq;
    struct suisui_display_stats st;
    uint64_t shown_ns, period_ns;
    IOPMAssertionID awake;      /* keeps the screens on (player's thread) */
    uint64_t awake_ns;
    mach_timebase_info_data_t tb;
};

/* CoreGraphics' own switch letting a process hide the pointer while it isn't frontmost (the cover is in front). */
MAY_LACK int _CGSDefaultConnection(void);
MAY_LACK CGError CGSSetConnectionProperty(int, int, CFStringRef, CFTypeRef);

/* macOS's own pointer on the TV makes WindowServer swap frames without Dolby Vision in, and the TV drops out of it for
 * a moment: hidden for the session. Players that want a pointer draw it into their overlay. */
static void hide_cursor(struct suisui_display *d, bool hide)
{
    if (hide == d->cursor_hidden) return;
    if (hide) {
        int cid = _CGSDefaultConnection();
        CGSSetConnectionProperty(cid, cid, CFSTR("SetsCursorInBackground"), kCFBooleanTrue);
        CGDisplayHideCursor(kCGNullDirectDisplay);
    } else {
        CGDisplayShowCursor(kCGNullDirectDisplay);
    }
    d->cursor_hidden = hide;
}

#define say(d, level, ...) suisui_log((d)->o.log, (d)->o.log_ctx, level, __VA_ARGS__)

static uint64_t mach_to_ns(const struct suisui_display *d, uint64_t ticks)
{
    return ticks * d->tb.numer / d->tb.denom;
}

static uint64_t now_ns(const struct suisui_display *d)
{
    return mach_to_ns(d, mach_absolute_time());
}


/* The DCP maps only real-time-cache surfaces (0x700) for display; '===1' is its 8-bit RGB passthrough format. */
static IOSurfaceRef make_surface(bool passthrough)
{
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                         &kCFTypeDictionaryValueCallBacks);
    int32_t v[] = {TW, TH, 4, TW * 4, passthrough ? '===1' : 'ARGB', 0x700};
    CFStringRef k[] = {kIOSurfaceWidth, kIOSurfaceHeight, kIOSurfaceBytesPerElement, kIOSurfaceBytesPerRow,
                       kIOSurfacePixelFormat, kIOSurfaceCacheMode};
    for (int i = 0; i < 6; i++) {
        CFNumberRef n = CFNumberCreate(NULL, kCFNumberSInt32Type, &v[i]);
        CFDictionarySetValue(d, k[i], n);
        CFRelease(n);
    }
    /* Allocated and prefetched up front and marked in use, as Apple's compositor does for the surfaces it keeps:
     * with fenced swaps this measured best for swapping between different surfaces. */
    CFDictionarySetValue(d, CFSTR("IOSurfacePreallocPages"), kCFBooleanTrue);
    CFDictionarySetValue(d, CFSTR("IOSurfacePrefetchPages"), kCFBooleanTrue);
    IOSurfaceRef s = IOSurfaceCreate(d);
    CFRelease(d);
    if (s)
        IOSurfaceIncrementUseCount(s);
    return s;
}

static bool has_builtin_screen(void)
{
    CGDirectDisplayID ids[16];
    uint32_t n = 0;
    if (CGGetOnlineDisplayList(16, ids, &n))
        return true; // unknown: never risk the laptop's own panel
    for (uint32_t i = 0; i < n; i++)
        if (CGDisplayIsBuiltin(ids[i]))
            return true;
    return false;
}

enum { MAX_CONTROLLERS = 16 };

/* Adds the controllers of one driver class, each once (a class also matches its subclasses). */
static int add_controllers(const char *driver, io_service_t *svc, struct suisui_controller *c, int n)
{
    io_iterator_t it;
    if (IOServiceGetMatchingServices(MACH_PORT_NULL /* the default port, under a name macOS 11 has */, IOServiceMatching(driver), &it))
        return n;
    io_service_t s;
    while ((s = IOIteratorNext(it))) {
        bool known = n == MAX_CONTROLLERS;
        for (int i = 0; i < n && !known; i++) known = IOObjectIsEqualTo(svc[i], s);
        if (known) { IOObjectRelease(s); continue; }
        CFTypeRef ext = IORegistryEntryCreateCFProperty(s, CFSTR("external"), kCFAllocatorDefault, 0);
        // macOS lists the plugged-in screen's attributes on its controller.
        CFTypeRef attrs = IORegistryEntryCreateCFProperty(s, CFSTR("DisplayAttributes"), kCFAllocatorDefault, 0);
        c[n] = (struct suisui_controller){.external = ext == kCFBooleanTrue, .attached = attrs != NULL};
        if (ext) CFRelease(ext);
        if (attrs) CFRelease(attrs);
        svc[n++] = s;
    }
    IOObjectRelease(it);
    return n;
}

/* The display controller driving the TV (display_pick.h), named in the log (dcp: main, dcpext: external). */
static IOMFBRef open_external(struct suisui_display *d)
{
    io_service_t svc[MAX_CONTROLLERS];
    struct suisui_controller c[MAX_CONTROLLERS];
    /* The driver's name differs between Macs: AppleCLCD2 (MacBook Air M1), IOMobileFramebufferShim (Mac mini M4). */
    int n = add_controllers("AppleCLCD2", svc, c, 0);
    n = add_controllers("IOMobileFramebufferShim", svc, c, n);
    int pick = suisui_pick_controller(c, n, has_builtin_screen());
    IOMFBRef fb = NULL;
    if (pick >= 0) {
        io_name_t chip = "?";
        io_registry_entry_t parent;
        if (!IORegistryEntryGetParentEntry(svc[pick], kIOServicePlane, &parent)) {
            IORegistryEntryGetName(parent, chip);
            IOObjectRelease(parent);
        }
        IOReturn r = IOMobileFramebufferOpen(svc[pick], mach_task_self(), 0, &fb);
        if (r) say(d, SUISUI_LOG_ERROR, "opening the %s display controller failed (0x%x)", chip, r);
        else say(d, SUISUI_LOG_INFO, "display controller: %s%s", chip, c[pick].external ? "" : " (main, HDMI port)");
    } else {
        say(d, SUISUI_LOG_ERROR, "no display controller with a TV plugged in (%d found)", n);
    }
    for (int i = 0; i < n; i++)
        IOObjectRelease(svc[i]);
    return fb;
}

/* The screens stay on while frames keep coming: each request lasts a minute and is renewed well before, so a film left
 * paused lets them sleep as usual. Without it the Mac turns the TV off mid-film. */
static void keep_awake(struct suisui_display *d)
{
    uint64_t n = now_ns(d);
    if (d->o.headless || (d->awake_ns && n - d->awake_ns < 20000000000ull)) return;
    IOPMAssertionID old = d->awake;
    if (IOPMAssertionCreateWithDescription(kIOPMAssertPreventUserIdleDisplaySleep, CFSTR("Suisui: playing Dolby Vision"),
                                           NULL, NULL, NULL, 60, kIOPMAssertionTimeoutActionRelease, &d->awake))
        d->awake = 0;
    if (old) IOPMAssertionRelease(old);
    d->awake_ns = n;
}

static void start_cover(struct suisui_display *d)
{
    const char *path = d->o.cover_path;
    if (!path || !path[0])
        return;
    char *argv[16] = {(char *)path, "86400", (char *)(d->o.cover_screen ? d->o.cover_screen : "")};
    for (int i = 0; d->o.restore_argv && d->o.restore_argv[i] && i < 12; i++) argv[3 + i] = (char *)d->o.restore_argv[i];
    /* The cover prints a line once it is in place: until then WindowServer is still drawing that screen, and each
     * of its swaps takes a refresh from ours. */
    int fd[2] = {-1, -1};
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    if (!pipe(fd))
        posix_spawn_file_actions_adddup2(&fa, fd[1], STDOUT_FILENO);
    /* Keep the cover off our stderr, so it never holds a pipe of whoever runs the player. */
    posix_spawn_file_actions_addopen(&fa, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    if (posix_spawn(&d->cover, path, &fa, NULL, argv, environ)) {
        d->cover = 0;
        say(d, SUISUI_LOG_WARN, "could not start the cover window %s", path);
    }
    posix_spawn_file_actions_destroy(&fa);
    if (fd[1] >= 0) close(fd[1]);
    if (fd[0] >= 0) {
        struct pollfd pf = {.fd = fd[0], .events = POLLIN};
        char c;
        if (d->cover > 0 && (poll(&pf, 1, 4000) <= 0 || read(fd[0], &c, 1) != 1))
            say(d, SUISUI_LOG_WARN, "cover window not ready after 4 s");
        close(fd[0]);
    }
}

/* The cover leaves with the picture: left alone it would hide the player and the desktop behind black. */
static void stop_cover(struct suisui_display *d)
{
    if (d->cover > 0) {
        kill(d->cover, SIGTERM);
        waitpid(d->cover, NULL, 0);
    }
    d->cover = 0;
}

/* The expected refresh period, measured once frames show (lock held). */
static uint64_t period(const struct suisui_display *d)
{
    if (d->period_ns) return d->period_ns;
    return (uint64_t)(1e9 / (d->o.refresh_hz > 0 ? d->o.refresh_hz : 24));
}

/* One gap between two shown swaps (lock held): about one refresh feeds the measured period, over 1.5 is late. */
static void note_gap(struct suisui_display *d, uint64_t g)
{
    uint64_t p = period(d);
    if (g > p / 2 && g < p * 3 / 2)
        d->period_ns = d->period_ns ? (d->period_ns * 15 + g) / 16 : g;
    if (g > p * 3 / 2) d->st.late_gaps++;
}

/* A shown swap in the figures (lock held): the same frame again, or frames never shown in between. */
static void count_shown(struct suisui_display *d, uint64_t seq, uint64_t last_seq)
{
    if (seq == last_seq) d->st.repeats++;
    else if (last_seq && seq > last_seq + 1) d->st.skipped += seq - last_seq - 1;
    d->st.swaps++;
}

/* Records a shown swap in the figures and refresh timing (lock held), before waking the player for the next frame. */
static void record_shown(struct suisui_display *d, uint64_t seq, uint64_t last_seq, uint64_t at)
{
    count_shown(d, seq, last_seq);
    if (d->shown_ns && at > d->shown_ns) {
        uint64_t g = at - d->shown_ns;
        note_gap(d, g);
        if (g / 1e6 > d->st.max_gap_ms) d->st.max_gap_ms = g / 1e6;
    }
    d->shown_ns = at;
    d->in_flight = false;
}

/* Presenter: one swap per refresh of the real link, each submitted shortly after the previous one is on screen
 * (SwapWait returns at the refresh), with the next queued frame. The player never touches the chip, so its timing
 * cannot collide with the chip's (a swap started while one is in flight merges into it: a frame held twice). */
static void *present_loop(void *arg)
{
    struct suisui_display *d = arg;
    /* Real-time scheduling (as CoreAudio and display-link threads use): submit within a few milliseconds of each
     * refresh even while decoding and packing keep the CPU and GPU busy. */
    double per_ms = 1e6 * d->tb.denom / d->tb.numer;
    pthread_mutex_lock(&d->lock);
    double expected_ms = period(d) / 1e6;
    pthread_mutex_unlock(&d->lock);
    thread_time_constraint_policy_data_t rt = {
        .period = (uint32_t)(expected_ms * per_ms), .computation = (uint32_t)(2 * per_ms),
        .constraint = (uint32_t)(10 * per_ms), .preemptible = TRUE};
    if (thread_policy_set(pthread_mach_thread_np(pthread_self()), THREAD_TIME_CONSTRAINT_POLICY,
                          (thread_policy_t)&rt, THREAD_TIME_CONSTRAINT_POLICY_COUNT) != KERN_SUCCESS)
        say(d, SUISUI_LOG_WARN, "presenter could not get real-time scheduling");
    CGRect full = CGRectMake(0, 0, TW, TH);
    uint64_t last_seq = 0, shown_mach = 0, last_shown = 0;
    int lost = 0;                               /* swaps in a row that never completed */
    bool ts_warned = false;
    const uint64_t submit_delay = 10000000;     /* after the previous frame showed, as Apple's compositor waits */
    while (true) {
        pthread_mutex_lock(&d->lock);
        while (!d->stop && d->pending < 0 && !d->q_count)
            pthread_cond_wait(&d->cond, &d->lock);
        if (d->stop) {
            pthread_mutex_unlock(&d->lock);
            break;
        }
        if (d->q_count) {
            /* Next queued frame; with none queued (player late or paused) the last one is shown again. */
            if (d->pending != d->q_slot[d->q_head]) d->previous = d->pending;
            d->pending = d->q_slot[d->q_head];
            d->pending_seq = d->q_seq[d->q_head];
            d->q_head = (d->q_head + 1) % QMAX;
            d->q_count--;
            pthread_cond_broadcast(&d->cond);
        }
        d->in_flight = true;
        int slot = d->pending;
        uint64_t seq = d->pending_seq;
        pthread_mutex_unlock(&d->lock);
        /* Submit a little after the refresh, not at it: right at the refresh the chip is still finishing the
         * previous swap, and a new one then merges into it or misses the next refresh. */
        if (last_shown) {
            uint64_t wake = last_shown + submit_delay, n = now_ns(d);
            if (wake > n)
                usleep((useconds_t)((wake - n) / 1000));
        }
        if (d->o.headless) {
            /* A simulated screen: shows the frame at its next refresh, on a steady clock like a real link. */
            uint64_t p = (uint64_t)(1e9 / (d->o.refresh_hz > 0 ? d->o.refresh_hz : 24));
            uint64_t n = now_ns(d), next = last_shown ? last_shown - submit_delay + p : n;
            if (next > n) usleep((useconds_t)((next - n) / 1000));
            uint64_t at = last_shown ? next : now_ns(d);
            pthread_mutex_lock(&d->lock);
            record_shown(d, seq, last_seq, at);
            pthread_mutex_unlock(&d->lock);
            last_seq = seq;
            last_shown = at + submit_delay;
            continue;
        }
        int token;
        IOReturn b = IOMobileFramebufferSwapBegin(d->fb, &token);
        IOReturn l = b ? b : IOMobileFramebufferSwapSetLayer(d->fb, 0, d->ring[slot], full, d->dst, 0);
        if (!l && d->fence) {
            /* Fenced swap (already signalled): the kernel takes its asynchronous surface-mapping path. */
            d->fence_value++;
            ((void (*)(id, SEL, uint64_t))objc_msgSend)(d->fence, sel_registerName("setSignaledValue:"), d->fence_value);
            l = IOMobileFramebufferSwapSetEventWait(d->fb, 0, (void *)d->fence, d->fence_value);
        }
        /* A passthrough layer must be the only one enabled. */
        for (uint32_t k = 1; k < 4 && !l; k++)
            l = IOMobileFramebufferSwapSetLayer(d->fb, k, NULL, CGRectZero, CGRectZero, 0);
        /* Target presentation time, as Apple's compositor does (IOMFBDisplay::finish_update): kind 1 = the refresh
         * after the previous shown swap, minus 1/8 period. */
        if (!l && shown_mach) {
            pthread_mutex_lock(&d->lock);
            uint64_t period_abs = period(d) * d->tb.denom / d->tb.numer;
            pthread_mutex_unlock(&d->lock);
            uint64_t target = shown_mach + period_abs - period_abs / 8;
            uint32_t kind = 1;
            IOReturn tr = IOMobileFramebufferSwapSetTimestamps(d->fb, &kind, &target, 1);
            if (tr && !ts_warned) { say(d, SUISUI_LOG_WARN, "swap timestamp refused (0x%x)", tr); ts_warned = true; }
        }
        IOReturn e = b ? b : IOMobileFramebufferSwapEnd(d->fb);
        if (b || l || e) {
            say(d, SUISUI_LOG_ERROR, "swap refused: begin 0x%x layer 0x%x end 0x%x (is the Mac in a DolbyVision "
                "3840x2160 mode?)", b, l, e);
            pthread_mutex_lock(&d->lock);
            d->failed = true;
            d->in_flight = false;
            d->pending = -1;
            d->q_count = 0;
            pthread_cond_broadcast(&d->cond);
            pthread_mutex_unlock(&d->lock);
            continue;
        }
        uint64_t w0 = now_ns(d);
        IOReturn shown = IOMobileFramebufferSwapWait(d->fb, token, 1);   /* timeout in seconds; 0 when shown */
        if (shown) {
            /* After a standby, an unplug or a mode change, swaps never complete: the previous surface may still be on
             * the glass, so nothing moves on, and a few in a row end the session instead of one swap a second. */
            say(d, SUISUI_LOG_WARN, "swap not shown (0x%x)", shown);
            bool dead = ++lost >= 3;
            if (dead) {
                say(d, SUISUI_LOG_ERROR, "the display stopped showing frames (TV off, unplugged or mode changed)");
                stop_cover(d);
            }
            pthread_mutex_lock(&d->lock);
            d->in_flight = false;
            if (dead) {
                d->failed = true;
                d->pending = -1;
                d->q_count = 0;
                pthread_cond_broadcast(&d->cond);
            }
            pthread_mutex_unlock(&d->lock);
            continue;
        }
        lost = 0;
        shown_mach = mach_absolute_time();
        uint64_t at = mach_to_ns(d, shown_mach);
        uint64_t waited = at - w0;
        bool held = false;
        int swaps = 0;
        pthread_mutex_lock(&d->lock);
        record_shown(d, seq, last_seq, at);
        /* A swap submitted shortly after a refresh and shown more than ~1.3 periods later was held a refresh. */
        if (waited > period(d) * 13 / 10) {
            d->st.held++;
            held = true;
            swaps = d->st.swaps;
        }
        pthread_mutex_unlock(&d->lock);
        if (held)
            say(d, SUISUI_LOG_VERBOSE, "HELD swap %d (frame seq %llu) waited %.1f ms", swaps,
                (unsigned long long)seq, waited / 1e6);
        last_seq = seq;
        last_shown = at;
    }
    return NULL;
}

static bool has_chip_functions(void)
{
    return &IOMobileFramebufferOpen && &IOMobileFramebufferGetMainDisplay && &IOMobileFramebufferGetDisplaySize &&
           &IOMobileFramebufferSwapBegin && &IOMobileFramebufferSwapSetLayer && &IOMobileFramebufferSwapEnd &&
           &IOMobileFramebufferSwapWait && &IOMobileFramebufferSwapSetEventWait &&
           &IOMobileFramebufferSwapSetTimestamps && &_CGSDefaultConnection && &CGSSetConnectionProperty;
}

struct suisui_display *suisui_display_open(const struct suisui_display_opts *opts, const char **error)
{
    struct suisui_display *d = calloc(1, sizeof(*d));
    if (!d) { if (error) *error = "out of memory"; return NULL; }
    if (opts) d->o = *opts;
    mach_timebase_info(&d->tb);
    d->pending = d->previous = -1;
    d->q_depth = d->o.queue_depth >= 1 && d->o.queue_depth <= QMAX ? d->o.queue_depth : 1;
    pthread_mutex_init(&d->lock, NULL);
    pthread_cond_init(&d->cond, NULL);
    d->dst = CGRectMake(0, 0, TW, TH);
    if (!d->o.headless && !has_chip_functions()) {
        if (error) *error = "this macOS lacks the display functions Suisui needs";
        pthread_cond_destroy(&d->cond);
        pthread_mutex_destroy(&d->lock);
        free(d);
        return NULL;
    }
    if (!d->o.headless) {
        /* Screens already asleep are woken: a TV that is off shows nothing and takes no mode. */
        IOPMAssertionID woken;
        IOPMAssertionDeclareUserActivity(CFSTR("Suisui: playing Dolby Vision"), kIOPMUserActiveLocal, &woken);
        keep_awake(d);
    }
    if (d->o.headless) {
        say(d, SUISUI_LOG_WARN, "headless test: nothing is shown");
    } else if (d->o.internal) {
        IOMobileFramebufferGetMainDisplay(&d->fb);
        CGSize sz = {0};
        if (d->fb) IOMobileFramebufferGetDisplaySize(d->fb, &sz);
        d->dst = CGRectMake(0, 0, sz.width, sz.height);
        say(d, SUISUI_LOG_WARN, "dry run on the built-in screen: raw tunnel bytes, shown pink");
    } else {
        d->fb = open_external(d);
    }
    if (!d->fb && !d->o.headless) {
        if (error) *error = "no display";
        suisui_display_close(d);
        return NULL;
    }
    for (int i = 0; i < SLOTS; i++)
        if (!(d->ring[i] = make_surface(!d->o.internal))) {
            if (error) *error = "surface creation failed";
            suisui_display_close(d);
            return NULL;
        }
    if (!d->o.headless) {
        start_cover(d);
        hide_cursor(d, true);
    }
    Class ev = objc_getClass("IOSurfaceSharedEvent");
    if (ev)
        d->fence = ((id (*)(id, SEL))objc_msgSend)(((id (*)(id, SEL))objc_msgSend)((id)ev, sel_registerName("alloc")),
                                                    sel_registerName("init"));
    d->presenting = !pthread_create(&d->presenter, NULL, present_loop, d);
    if (!d->presenting) {
        if (error) *error = "presenter thread failed";
        suisui_display_close(d);
        return NULL;
    }
    return d;
}

int suisui_display_slots(const struct suisui_display *d) { (void)d; return SLOTS; }
int suisui_display_queue_depth(const struct suisui_display *d) { return d->q_depth; }

uint8_t *suisui_display_lock_slot(struct suisui_display *d, int slot, size_t *stride)
{
    if (slot < 0 || slot >= SLOTS) return NULL;
    IOSurfaceLock(d->ring[slot], 0, NULL);
    if (stride) *stride = IOSurfaceGetBytesPerRow(d->ring[slot]);
    return IOSurfaceGetBaseAddress(d->ring[slot]);
}

void suisui_display_unlock_slot(struct suisui_display *d, int slot)
{
    if (slot >= 0 && slot < SLOTS) IOSurfaceUnlock(d->ring[slot], 0, NULL);
}

int suisui_display_slot_busy(struct suisui_display *d, int slot)
{
    pthread_mutex_lock(&d->lock);
    bool busy = slot == d->pending || slot == d->previous;
    for (int i = 0; i < d->q_count && !busy; i++) busy = d->q_slot[(d->q_head + i) % QMAX] == slot;
    pthread_mutex_unlock(&d->lock);
    return busy;
}

int suisui_display_queue(struct suisui_display *d, int slot)
{
    if (slot < 0 || slot >= SLOTS) return -1;
    keep_awake(d);
    pthread_mutex_lock(&d->lock);
    while (d->q_count >= d->q_depth && !d->stop && !d->failed)
        pthread_cond_wait(&d->cond, &d->lock);
    int r = d->stop || d->failed ? -1 : 0;
    if (!r) {
        int at = (d->q_head + d->q_count) % QMAX;
        d->q_slot[at] = slot;
        d->q_seq[at] = ++d->flip_seq;
        d->q_count++;
        pthread_cond_broadcast(&d->cond);
    }
    pthread_mutex_unlock(&d->lock);
    return r;
}

double suisui_display_refresh_hz(struct suisui_display *d)
{
    pthread_mutex_lock(&d->lock);
    uint64_t p = d->period_ns;
    pthread_mutex_unlock(&d->lock);
    // Before frames show, the rate the mode switch asked for: players set up their display sync from the start.
    return p ? 1e9 / p : d->o.refresh_hz > 0 ? d->o.refresh_hz : 0;
}

void suisui_display_timing(struct suisui_display *d, uint64_t *next_shown_ns, uint64_t *period_ns)
{
    pthread_mutex_lock(&d->lock);
    uint64_t p = d->period_ns, last = d->shown_ns;
    /* The swap in flight takes the next refresh after the last shown one, and each queued frame takes one after. */
    uint64_t ahead = (uint64_t)((d->in_flight ? 1 : 0) + d->q_count);
    *next_shown_ns = last && p ? last + p * ahead : 0;
    *period_ns = p;
    pthread_mutex_unlock(&d->lock);
}

void suisui_display_get_stats(struct suisui_display *d, struct suisui_display_stats *out)
{
    pthread_mutex_lock(&d->lock);
    *out = d->st;
    out->refresh_hz = d->period_ns ? 1e9 / d->period_ns : 0;
    pthread_mutex_unlock(&d->lock);
}

void suisui_display_close(struct suisui_display *d)
{
    if (!d) return;
    if (d->presenting) {
        pthread_mutex_lock(&d->lock);
        d->stop = true;
        pthread_cond_broadcast(&d->cond);
        pthread_mutex_unlock(&d->lock);
        pthread_join(d->presenter, NULL);
    }
    if (d->awake) IOPMAssertionRelease(d->awake);
    stop_cover(d);
    hide_cursor(d, false);
    for (int i = 0; i < SLOTS; i++)
        if (d->ring[i]) {
            IOSurfaceDecrementUseCount(d->ring[i]);
            CFRelease(d->ring[i]);
        }
    if (d->fence)
        ((void (*)(id, SEL))objc_msgSend)(d->fence, sel_registerName("release"));
    pthread_mutex_destroy(&d->lock);
    pthread_cond_destroy(&d->cond);
    free(d);
}
