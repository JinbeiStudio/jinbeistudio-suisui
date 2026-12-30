/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Suisui session: see include/suisui_session.h. */
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <libgen.h>
#include <limits.h>
#include <pthread.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <CoreGraphics/CoreGraphics.h>
#include "suisui_display.h"
#include "suisui_overlay.h"
#include "suisui_session.h"

extern char **environ;

enum { TW = SUISUI_TUNNEL_W, TH = SUISUI_TUNNEL_H, MAX_SLOTS = 16, HISTORY = 16, MAX_RECTS = 16 };
static const int64_t JUST_IN_TIME_NS = 2000000000;   // after the overlay last changed
static const int64_t POINTER_FOR_NS = 3000000000;    // the pointer shows this long after the mouse last moved
enum { ARROW_W = 44, ARROW_H = 64, ARROW_TIP = 3 };  // the pointer's size in tunnel pixels; its tip, from the corner

// A combined overlay (controls + subtitles), shared by the frames packed with it; back to its session's spares when
// the last one is done, as allocating 33 MB anew costs page faults on every change.
struct image {
    atomic_int refs;
    uint64_t gen;
    struct suisui_session *owner;
    struct suisui_glass glass[SUISUI_MAX_GLASS];
    int glass_count;
    uint8_t px[];
};

struct slot {
    uint64_t id;                    // frame held in this slot (0 = none)
    uint64_t done;                  // frame whose packing finished
    int status;
    const char *error;
    struct suisui_frame frame;
    void (*release)(void *);
    void *release_ctx;
    uint64_t ui_gen;                // overlay plug-in generation it was packed with
    uint64_t pointer_gen;           // pointer state it was packed with
    uint64_t ov_gen;                // combined overlay image it was packed with (0 = none)
};

struct suisui_session {
    void (*log)(void *, int, const char *);
    void *log_ctx;
    struct suisui_display *disp;
    // Engine
    void *engine_lib;
    struct suisui_engine *engine;
    suisui_pack_fn pack;
    suisui_destroy_fn destroy;
    // Overlay plug-in
    void *overlay_lib;
    struct suisui_overlay *overlay;
    suisui_overlay_lock_fn ov_lock;
    suisui_overlay_changed_fn ov_changed;
    suisui_overlay_glass_fn ov_glass;   // optional
    suisui_overlay_unlock_fn ov_unlock;
    suisui_overlay_stop_fn ov_stop;
    // Frames
    dispatch_queue_t packer;        // serial: packs in order
    pthread_mutex_t lock;
    pthread_cond_t cond;
    struct slot slots[MAX_SLOTS];
    int nslots, ahead, ready;
    uint64_t waited;                // the last frame wait() readied: earlier ones won't show
    // Subtitles: the last layer the player gave, kept for repacking
    uint8_t *subs;
    int sub_rects[MAX_RECTS][4], sub_count;
    bool sub_changed;
    int sub_dirty[4];               // where the subtitles changed since the last overlay image
    // Combined overlay
    struct image *current, *spare[2];   // spares: guarded by lock
    uint64_t gen, ui_seen, engine_gen;
    int dirty[HISTORY][4];          // per generation: what changed from the one before (all zero = all)
    bool had_ui;
    int64_t ui_changed_ns;
    char mode_program[PATH_MAX];
    const char *restore[8];         // mode switch arguments run at close (NULL-terminated; [0] NULL = none)
    char restore_buf[256];
    double gui_nits;
    bool hold_wanted, hold;         // subtitle hold: asked for, and subtitles seen
    // Figures
    int64_t pack_ns, pack_max_ns;
    int packed, el_frames;
    bool warned;
    const char *dump;
    bool dumped;
    // Watches the overlay plug-in, so a still picture is redrawn when it changes.
    dispatch_source_t watch;
    dispatch_queue_t watch_queue;       // serial, so stopping can wait for a check under way
    void (*redraw_needed)(void *);
    uint64_t watched_gen, watched_pointer;
    // The mouse's pointer (guarded by lock), drawn by the engine at the last moment before each frame.
    bool pointer_wanted, pointer_seen, pointer_on, arrow_sent;
    int pointer_x, pointer_y;
    uint64_t pointer_gen;
    int64_t pointer_moved_ns;
    CGDirectDisplayID tv;
    int (*pointer_position)(void *, int *, int *);
    uint8_t arrow[ARROW_H][ARROW_W][4];
};

#define say(s, level, ...) suisui_log((s)->log, (s)->log_ctx, level, __VA_ARGS__)

static int64_t now_ns(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

// A file next to libsuisui itself (engines, plug-ins and the cover are installed together).
static void beside_me(const char *name, char *out, size_t size)
{
    Dl_info info;
    char dir[PATH_MAX] = ".";
    if (dladdr((const void *)beside_me, &info) && info.dli_fname) {
        char copy[PATH_MAX];
        snprintf(copy, sizeof(copy), "%s", info.dli_fname);
        snprintf(dir, sizeof(dir), "%s", dirname(copy));
    }
    snprintf(out, size, "%s/%s", dir, name);
}

static void image_unref(struct image *i)
{
    if (!i || atomic_fetch_sub(&i->refs, 1) != 1) return;
    struct suisui_session *s = i->owner;
    pthread_mutex_lock(&s->lock);
    for (int k = 0; k < 2 && i; k++)
        if (!s->spare[k]) { s->spare[k] = i; i = NULL; }
    pthread_mutex_unlock(&s->lock);
    free(i);
}

static struct image *image_new(struct suisui_session *s)
{
    struct image *i = NULL;
    pthread_mutex_lock(&s->lock);
    for (int k = 0; k < 2 && !i; k++)
        if (s->spare[k]) { i = s->spare[k]; s->spare[k] = NULL; }
    pthread_mutex_unlock(&s->lock);
    if (!i) i = malloc(sizeof(*i) + (size_t)TW * TH * 4);
    if (i) {
        atomic_init(&i->refs, 1);
        i->owner = s;
    }
    return i;
}

static struct image *image_ref(struct image *i)
{
    if (i) atomic_fetch_add(&i->refs, 1);
    return i;
}

static bool load_engine(struct suisui_session *s, const char *path, const char **error)
{
    char def[PATH_MAX];
    if (!path || !path[0]) {
        beside_me("libsuisui-cb1.dylib", def, sizeof(def));
        path = def;
    }
    // An engine keeps its own FFmpeg/libplacebo: RTLD_LOCAL so they never bind to the player's.
    s->engine_lib = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    suisui_create_fn create = s->engine_lib ? (suisui_create_fn)dlsym(s->engine_lib, "suisui_create") : NULL;
    s->pack = s->engine_lib ? (suisui_pack_fn)dlsym(s->engine_lib, "suisui_pack") : NULL;
    s->destroy = s->engine_lib ? (suisui_destroy_fn)dlsym(s->engine_lib, "suisui_destroy") : NULL;
    if (!create || !s->pack || !s->destroy) {
        say(s, SUISUI_LOG_ERROR, "no Suisui engine at %s (%s)", path, s->engine_lib ? "missing symbols" : dlerror());
        *error = "no Suisui engine";
        return false;
    }
    s->engine = create(error);
    if (!s->engine) return false;
    say(s, SUISUI_LOG_INFO, "Suisui engine: %s", path);
    return true;
}

static void load_overlay(struct suisui_session *s, const char *name)
{
    char path[PATH_MAX];
    if (strchr(name, '/')) snprintf(path, sizeof(path), "%s", name);
    else {
        char file[128];
        snprintf(file, sizeof(file), "libsuisui-%s.dylib", name);
        beside_me(file, path, sizeof(path));
    }
    s->overlay_lib = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    suisui_overlay_start_fn start = NULL;
    if (s->overlay_lib) {
        start = (suisui_overlay_start_fn)dlsym(s->overlay_lib, "suisui_overlay_start");
        s->ov_lock = (suisui_overlay_lock_fn)dlsym(s->overlay_lib, "suisui_overlay_lock");
        s->ov_changed = (suisui_overlay_changed_fn)dlsym(s->overlay_lib, "suisui_overlay_changed");
        s->ov_glass = (suisui_overlay_glass_fn)dlsym(s->overlay_lib, "suisui_overlay_glass");
        s->ov_unlock = (suisui_overlay_unlock_fn)dlsym(s->overlay_lib, "suisui_overlay_unlock");
        s->ov_stop = (suisui_overlay_stop_fn)dlsym(s->overlay_lib, "suisui_overlay_stop");
    }
    if (!start || !s->ov_lock || !s->ov_changed || !s->ov_unlock || !s->ov_stop) {
        say(s, SUISUI_LOG_WARN, "no overlay plug-in at %s; playing without it", path);
        return;
    }
    s->overlay = start(s->log, s->log_ctx);
}

static bool run(struct suisui_session *s, const char *program, const char *const *args)
{
    const char *argv[16] = {program};
    int n = 1;
    for (; args && args[n - 1] && n < 15; n++)
        argv[n] = args[n - 1];
    pid_t pid;
    int status = -1;
    if (!posix_spawn(&pid, program, NULL, NULL, (char *const *)argv, environ))
        waitpid(pid, &status, 0);
    if (status == -1 || !WIFEXITED(status) || WEXITSTATUS(status)) {
        say(s, SUISUI_LOG_ERROR, "display mode switch failed (%s)", program);
        return false;
    }
    return true;
}

// The usual arrow, white with a dark edge, as premultiplied BGRA drawn with CoreGraphics.
static void draw_arrow(struct suisui_session *s)
{
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(s->arrow, ARROW_W, ARROW_H, 8, ARROW_W * 4, cs,
                                           kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    if (!c) return;
    // In a 17 x 25 point box, flipped so y grows downwards, then scaled to the tunnel.
    CGContextTranslateCTM(c, 0, ARROW_H);
    CGContextScaleCTM(c, ARROW_W / 17.0, -ARROW_H / 25.0);
    const CGPoint pts[] = {{1, 1}, {1, 19}, {5.5, 15}, {8.5, 22}, {11.5, 20.8}, {8.6, 14}, {14.5, 14}};
    CGContextAddLines(c, pts, sizeof(pts) / sizeof(pts[0]));
    CGContextClosePath(c);
    CGContextSetRGBFillColor(c, 1, 1, 1, 1);
    CGContextSetRGBStrokeColor(c, 0, 0, 0, 0.85);
    CGContextSetLineWidth(c, 1.2);
    CGContextSetLineJoin(c, kCGLineJoinRound);
    CGContextDrawPath(c, kCGPathFillStroke);
    CGContextRelease(c);
}

// The TV's screen: the first external one, as the cover finds it.
static CGDirectDisplayID external_display(void)
{
    CGDirectDisplayID ids[8];
    uint32_t n = 0;
    if (CGGetActiveDisplayList(8, ids, &n) != kCGErrorSuccess) return 0;
    for (uint32_t i = 0; i < n; i++)
        if (!CGDisplayIsBuiltin(ids[i])) return ids[i];
    return 0;
}

// The mouse in tunnel pixels, when it is on the TV.
static int mouse_on_tv(struct suisui_session *s, int *x, int *y)
{
    CGEventRef e = CGEventCreate(NULL);
    if (!e) return 0;
    CGPoint p = CGEventGetLocation(e);
    CFRelease(e);
    CGRect b = CGDisplayBounds(s->tv);
    if (!s->tv || !CGRectContainsPoint(b, p)) return 0;
    *x = (int)((p.x - b.origin.x) * TW / b.size.width);
    *y = (int)((p.y - b.origin.y) * TH / b.size.height);
    return 1;
}

// Where the pointer is and whether it shows: it shows while the mouse moves on the TV and a moment after. Each change
// is a new generation, which frames packed before it are packed again for.
static void sample_pointer(struct suisui_session *s)
{
    if (!s->pointer_wanted) return;
    int x = 0, y = 0;
    int on = s->pointer_position ? s->pointer_position(s->log_ctx, &x, &y) : mouse_on_tv(s, &x, &y);
    int64_t t = now_ns();
    pthread_mutex_lock(&s->lock);
    if (on && (x != s->pointer_x || y != s->pointer_y)) {
        // Where it starts isn't a move: the pointer shows once the mouse moves.
        if (s->pointer_seen) s->pointer_moved_ns = t;
        s->pointer_seen = true;
        s->pointer_x = x;
        s->pointer_y = y;
        if (s->pointer_on) s->pointer_gen++;
    }
    bool show = on && s->pointer_moved_ns && t - s->pointer_moved_ns < POINTER_FOR_NS;
    if (show != s->pointer_on) {
        s->pointer_on = show;
        s->pointer_gen++;
    }
    pthread_mutex_unlock(&s->lock);
}

struct suisui_session *suisui_session_open(const struct suisui_session_opts *o, const char **error)
{
    const char *dummy;
    if (!error) error = &dummy;
    *error = NULL;
    struct suisui_session *s = calloc(1, sizeof(*s));
    s->log = o->log;
    s->log_ctx = o->log_ctx;
    s->ready = -1;
    pthread_mutex_init(&s->lock, NULL);
    pthread_cond_init(&s->cond, NULL);
    s->packer = dispatch_queue_create("suisui.packer", dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    if (!load_engine(s, o->engine, error)) {
        suisui_session_close(s);
        return NULL;
    }
    char cover[PATH_MAX];
    const char *cover_path = o->cover;
    if (!cover_path || !cover_path[0]) {
        beside_me("suisui-cover", cover, sizeof(cover));
        cover_path = cover;
    } else if (!strcmp(cover_path, "none")) {
        cover_path = NULL;
    }
    s->dump = o->dump && o->dump[0] ? strdup(o->dump) : NULL;
    bool switching = o->mode_switch && o->mode_switch[0];
    const char *watchdog[9] = {NULL};
    if (switching) {
        if (strchr(o->mode_switch, '/')) snprintf(s->mode_program, sizeof(s->mode_program), "%s", o->mode_switch);
        else beside_me(o->mode_switch, s->mode_program, sizeof(s->mode_program));
        // Kept for close: the caller's strings may be gone by then.
        size_t used = 0;
        for (int i = 0; o->mode_restore_args && o->mode_restore_args[i] && i < 7; i++) {
            size_t n = strlen(o->mode_restore_args[i]) + 1;
            if (used + n > sizeof(s->restore_buf)) break;
            memcpy(s->restore_buf + used, o->mode_restore_args[i], n);
            s->restore[i] = s->restore_buf + used;
            used += n;
        }
        // An app that quits or crashes never closes the session: the cover, which outlives it, restores the mode then.
        if (s->restore[0]) {
            watchdog[0] = s->mode_program;
            for (int i = 0; s->restore[i]; i++) watchdog[i + 1] = s->restore[i];
        }
    }
    struct suisui_display_opts d = {.internal = o->internal, .headless = o->headless, .refresh_hz = o->refresh_hz, .cover_path = cover_path,
                                    .cover_screen = o->cover_screen, .log = o->log, .log_ctx = o->log_ctx,
                                    .restore_argv = watchdog[0] ? watchdog : NULL};
    s->disp = suisui_display_open(&d, error);
    if (!s->disp) {
        suisui_session_close(s);
        return NULL;
    }
    // Once the cover is up and before the first frame: the player's own screen stays on the TV until the film is
    // ready, then one blink takes it to Dolby Vision.
    if (switching) {
        if (!run(s, s->mode_program, o->mode_switch_args)) {
            *error = "display mode switch failed";
            suisui_session_close(s);
            return NULL;
        }
        say(s, SUISUI_LOG_INFO, "display switched to standard Dolby Vision");
    }
    if (o->overlay && o->overlay[0])
        load_overlay(s, o->overlay);
    // The display repeats the last frame by itself (pauses, slow players): only the player can pack it again, so it
    // is told when the overlay changed, as Kodi redraws its interface at every refresh.
    s->redraw_needed = o->redraw_needed;
    s->gui_nits = o->gui_nits;
    s->hold_wanted = o->subtitle_hold;
    s->pointer_position = o->pointer_position;
    s->tv = o->headless ? 0 : external_display();
    s->pointer_wanted = o->pointer && (s->tv || o->pointer_position);
    if (s->pointer_wanted) draw_arrow(s);
    if ((s->overlay || s->pointer_wanted) && s->redraw_needed) {
        s->watch_queue = dispatch_queue_create("suisui.watch", DISPATCH_QUEUE_SERIAL);
        s->watch = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, s->watch_queue);
        dispatch_source_set_timer(s->watch, DISPATCH_TIME_NOW, NSEC_PER_SEC / 24, NSEC_PER_MSEC);
        dispatch_source_set_event_handler(s->watch, ^{
            uint64_t gen = 0;
            if (s->overlay) {
                size_t stride;
                s->ov_lock(s->overlay, &stride, &gen);
                s->ov_unlock(s->overlay);
            }
            sample_pointer(s);
            pthread_mutex_lock(&s->lock);
            uint64_t pointer = s->pointer_gen;
            pthread_mutex_unlock(&s->lock);
            if (gen != s->watched_gen || pointer != s->watched_pointer) {
                s->watched_gen = gen;
                s->watched_pointer = pointer;
                s->redraw_needed(s->log_ctx);
            }
        });
        dispatch_resume(s->watch);
    }
    s->nslots = suisui_display_slots(s->disp);
    if (s->nslots > MAX_SLOTS) s->nslots = MAX_SLOTS;
    // Packed ahead in the background, so one slow frame is absorbed instead of shown. The rest of the slots belong to
    // the display (queued, on screen, still on the glass) and to the frame show() will queue next.
    s->ahead = s->nslots - 3 - suisui_display_queue_depth(s->disp);
    if (s->ahead > 5) s->ahead = 5;
    if (s->ahead < 1) s->ahead = 1;
    s->subs = calloc((size_t)TW * TH, 4);
    return s;
}

int suisui_session_ahead(struct suisui_session *s)
{
    sample_pointer(s);
    if (s->pointer_on) return 1;
    return s->overlay && now_ns() - s->ui_changed_ns < JUST_IN_TIME_NS ? 1 : s->ahead;
}

// The slot holding frame id, or -1.
static int slot_of(struct suisui_session *s, uint64_t id)
{
    for (int k = 0; id && k < s->nslots; k++)
        if (s->slots[k].id == id) return k;
    return -1;
}

int suisui_session_has(struct suisui_session *s, uint64_t id)
{
    return slot_of(s, id) >= 0;
}

// A slot to pack into: none of its frame still to show (from frame keep on), not the one show() will queue, and not
// used by the display (queued, on screen or still on the glass). Frame ids can jump (seeks, dropped frames), so the
// slot is never derived from the id. -1 when the display holds them all for over a second.
static int free_slot(struct suisui_session *s, uint64_t keep)
{
    for (int tries = 0; tries < 100; tries++) {
        int best = -1;
        for (int k = 0; k < s->nslots; k++) {
            const struct slot *sl = &s->slots[k];
            if (k == s->ready || (sl->id && sl->id >= keep) || suisui_display_slot_busy(s->disp, k)) continue;
            if (best < 0 || sl->id < s->slots[best].id) best = k;
        }
        if (best >= 0) return best;
        usleep(10000);   // the display frees one within a refresh
    }
    return -1;
}

static void clip(int r[4])
{
    if (r[0] < 0) r[0] = 0;
    if (r[1] < 0) r[1] = 0;
    if (r[2] > TW) r[2] = TW;
    if (r[3] > TH) r[3] = TH;
    if (r[2] < r[0]) r[2] = r[0];
    if (r[3] < r[1]) r[3] = r[1];
}

// Keeps the player's latest subtitles (copied: its buffer is reused), and where they changed.
static void take_subtitles(struct suisui_session *s, const struct suisui_layer *l)
{
    int count = l && l->pixels ? (l->count < MAX_RECTS ? l->count : MAX_RECTS) : 0;
    bool changed = count ? l->changed || !s->sub_count : s->sub_count > 0;
    if (!changed) return;
    s->sub_changed = true;
    if (count && l->changed_rects && l->changed_count > 0) {
        for (int r = 0; r < l->changed_count; r++) {
            int c[4] = {l->changed_rects[r][0], l->changed_rects[r][1], l->changed_rects[r][2], l->changed_rects[r][3]};
            clip(c);
            suisui_rect_union(s->sub_dirty, c);
        }
    } else {
        for (int r = 0; r < s->sub_count; r++) suisui_rect_union(s->sub_dirty, s->sub_rects[r]);   // what goes away
        for (int r = 0; r < count; r++) {
            int c[4] = {l->rects[r][0], l->rects[r][1], l->rects[r][2], l->rects[r][3]};
            clip(c);
            suisui_rect_union(s->sub_dirty, c);
        }
    }
    s->sub_count = count;
    if (count && s->hold_wanted) s->hold = true;
    for (int r = 0; r < count; r++) {
        int *c = s->sub_rects[r];
        c[0] = l->rects[r][0]; c[1] = l->rects[r][1]; c[2] = l->rects[r][2]; c[3] = l->rects[r][3];
        clip(c);
        for (int y = c[1]; y < c[3]; y++)
            memcpy(s->subs + ((size_t)y * TW + c[0]) * 4, l->pixels + (size_t)y * l->stride + (size_t)c[0] * 4,
                   (size_t)(c[2] - c[0]) * 4);
    }
}

// The overlay as it stands: the plug-in's image with the subtitles over it, rebuilt only when either changed.
static struct image *overlay_now(struct suisui_session *s)
{
    size_t ui_stride = 0;
    uint64_t ui_gen = 0;
    const uint8_t *ui = s->overlay ? s->ov_lock(s->overlay, &ui_stride, &ui_gen) : NULL;
    bool ui_changed = s->overlay && ui_gen != s->ui_seen;
    if (ui_changed) s->ui_changed_ns = now_ns();
    if (s->sub_changed || ui_changed) {
        // What changed from the previous image: the plug-in's changed part and the subtitles' (all of it when there
        // was no image before, or the plug-in's image came or went).
        int dirty[4] = {0};
        bool all = !s->current || s->had_ui != (ui != NULL);
        if (!all && ui_changed && ui) {
            int part[4] = {0};
            s->ov_changed(s->overlay, s->ui_seen, part);
            all = part[2] <= part[0];
            suisui_rect_union(dirty, part);
        }
        if (!all && s->sub_changed) suisui_rect_union(dirty, s->sub_dirty);
        if (all) memset(dirty, 0, sizeof(dirty));
        memset(s->sub_dirty, 0, sizeof(s->sub_dirty));
        s->had_ui = ui != NULL;
        s->ui_seen = ui_gen;
        s->sub_changed = false;
        image_unref(s->current);
        s->current = NULL;
        if (ui || s->sub_count) {
            struct image *i = image_new(s);
            if (i) {
                for (int y = 0; y < TH; y++) {
                    uint8_t *d = i->px + (size_t)y * TW * 4;
                    if (ui) memcpy(d, ui + (size_t)y * ui_stride, (size_t)TW * 4);
                    else memset(d, 0, (size_t)TW * 4);
                }
                // Subtitles over the controls, premultiplied "over", inside their rectangles only.
                for (int r = 0; r < s->sub_count; r++)
                    for (int y = s->sub_rects[r][1]; y < s->sub_rects[r][3]; y++)
                        for (int x = s->sub_rects[r][0]; x < s->sub_rects[r][2]; x++) {
                            const uint8_t *sp = s->subs + ((size_t)y * TW + x) * 4;
                            uint8_t *dp = i->px + ((size_t)y * TW + x) * 4;
                            unsigned a = sp[3];
                            if (!a) continue;
                            for (int k = 0; k < 4; k++)
                                dp[k] = (uint8_t)(sp[k] + dp[k] * (255 - a) / 255);
                        }
                i->glass_count = ui && s->ov_glass ? s->ov_glass(s->overlay, i->glass) : 0;
                i->gen = ++s->gen;
                pthread_mutex_lock(&s->lock);
                memcpy(s->dirty[i->gen % HISTORY], dirty, sizeof(dirty));
                pthread_mutex_unlock(&s->lock);
                s->current = i;
            }
        }
    }
    if (s->overlay) s->ov_unlock(s->overlay);
    return image_ref(s->current);
}

// The union of what changed since the overlay the engine has; false when it can't tell (then all of it).
static bool changed_since_engine(struct suisui_session *s, uint64_t gen, int r[4])
{
    if (!s->engine_gen || gen <= s->engine_gen || gen - s->engine_gen >= HISTORY) return false;
    r[0] = r[1] = r[2] = r[3] = 0;
    pthread_mutex_lock(&s->lock);
    bool ok = true;
    for (uint64_t g = s->engine_gen + 1; g <= gen && ok; g++) {
        const int *d = s->dirty[g % HISTORY];
        ok = d[2] > d[0];              // an empty entry means "all of it"
        suisui_rect_union(r, d);
    }
    pthread_mutex_unlock(&s->lock);
    return ok;
}

// Tests: the first packed frame carrying an overlay, raw tunnel bytes (packer queue only).
static void dump_once(struct suisui_session *s, const uint8_t *out, size_t stride)
{
    if (!s->dump || s->dumped) return;
    s->dumped = true;
    FILE *fp = fopen(s->dump, "wb");
    if (fp) { fwrite(out, 1, stride * TH, fp); fclose(fp); }
}

// On the packer queue: frame id into its slot, with that overlay (reference given to it). The frame is a copy: the
// slot may hold a later one by then.
static void pack(struct suisui_session *s, int slot, uint64_t id, struct suisui_frame f, struct image *ov)
{
    struct slot *sl = &s->slots[slot];
    const char *error = NULL;
    int64_t t0 = now_ns();
    if (ov) {
        f.overlay = ov->px;
        f.overlay_stride = (size_t)TW * 4;
        f.glass = ov->glass;
        f.glass_count = ov->glass_count;
        f.overlay_changed = ov->gen != s->engine_gen;
        if (f.overlay_changed && !changed_since_engine(s, ov->gen, f.overlay_dirty))
            memset(f.overlay_dirty, 0, sizeof(f.overlay_dirty));
    }
    if (f.pointer) f.pointer_changed = !s->arrow_sent;   // the arrow never changes: sent once per engine
    size_t stride = 0;
    uint8_t *out = suisui_display_lock_slot(s->disp, slot, &stride);
    int r = s->pack(s->engine, &f, out, stride, &error);
    if (f.pointer) s->arrow_sent = !r;
    // Only an overlay the engine took counts as uploaded: after a failure the next one goes up whole.
    if (ov) s->engine_gen = r ? 0 : ov->gen;
    if (!r && ov) dump_once(s, out, stride);
    suisui_display_unlock_slot(s->disp, slot);
    image_unref(ov);
    int64_t took = now_ns() - t0;
    pthread_mutex_lock(&s->lock);
    s->pack_ns += took;
    s->packed++;
    if (f.el_y) s->el_frames++;
    if (took > s->pack_max_ns) s->pack_max_ns = took;
    if (r && !s->warned) {
        say(s, SUISUI_LOG_WARN, "engine refused a frame: %s", error ? error : "?");
        s->warned = true;
    }
    sl->status = r;
    sl->error = error;
    sl->done = id;
    pthread_cond_broadcast(&s->cond);
    pthread_mutex_unlock(&s->lock);
}

// Gives a slot's frame back to the player, after any packing of it still queued.
static void release_slot(struct suisui_session *s, struct slot *sl)
{
    if (!sl->id) return;
    void (*release)(void *) = sl->release;
    void *ctx = sl->release_ctx;
    sl->id = 0;
    sl->release = NULL;
    if (release) dispatch_async(s->packer, ^{ release(ctx); });
}

// Packs a slot's frame (again) with the overlay as it stands; ov is a reference given to it.
static void pack_slot(struct suisui_session *s, int slot, struct image *ov)
{
    struct slot *sl = &s->slots[slot];
    pthread_mutex_lock(&s->lock);
    sl->done = 0;
    sl->ui_gen = s->ui_seen;
    sl->ov_gen = ov ? ov->gen : 0;
    sl->pointer_gen = s->pointer_gen;
    bool pointer = s->pointer_on;
    int px = s->pointer_x - ARROW_TIP, py = s->pointer_y - ARROW_TIP;
    pthread_mutex_unlock(&s->lock);
    uint64_t id = sl->id;
    struct suisui_frame f = sl->frame;
    f.gui_nits = s->gui_nits;
    f.overlay_hold = s->hold;
    if (pointer) {
        f.pointer = &s->arrow[0][0][0];
        f.pointer_stride = ARROW_W * 4;
        f.pointer_w = ARROW_W;
        f.pointer_h = ARROW_H;
        f.pointer_x = px;
        f.pointer_y = py;
    }
    dispatch_async(s->packer, ^{ pack(s, slot, id, f, ov); });
}

void suisui_session_submit(struct suisui_session *s, uint64_t id, const struct suisui_frame *frame,
                           const struct suisui_layer *subtitles, void (*release)(void *), void *release_ctx)
{
    int slot = free_slot(s, s->waited + 1);
    if (slot < 0) {
        char held[160] = "";
        for (int k = 0; k < s->nslots; k++)
            snprintf(held + strlen(held), sizeof(held) - strlen(held), " %llu%s%s", (unsigned long long)s->slots[k].id,
                     k == s->ready ? "r" : "", suisui_display_slot_busy(s->disp, k) ? "b" : "");
        say(s, SUISUI_LOG_WARN, "no free surface for frame %llu (last shown %llu; slots:%s): skipped",
            (unsigned long long)id, (unsigned long long)s->waited, held);
        if (release) release(release_ctx);
        return;
    }
    struct slot *sl = &s->slots[slot];
    release_slot(s, sl);
    take_subtitles(s, subtitles);
    pthread_mutex_lock(&s->lock);
    sl->id = id;
    sl->frame = *frame;
    sl->release = release;
    sl->release_ctx = release_ctx;
    pthread_mutex_unlock(&s->lock);
    pack_slot(s, slot, overlay_now(s));
}

static int wait_done(struct suisui_session *s, int slot, uint64_t id, const char **error)
{
    pthread_mutex_lock(&s->lock);
    while (s->slots[slot].done != id)
        pthread_cond_wait(&s->cond, &s->lock);
    int status = s->slots[slot].status;
    if (error) *error = s->slots[slot].error;
    pthread_mutex_unlock(&s->lock);
    return status;
}

// Packs frame id again with the overlay as it stands, into a free slot when its own is already in the display's
// hands (a redraw, a repeat): the surface on screen is never rewritten.
static int repack(struct suisui_session *s, int slot, struct image *ov, const char **error)
{
    uint64_t id = s->slots[slot].id;
    if (slot == s->ready || suisui_display_slot_busy(s->disp, slot)) {
        int to = free_slot(s, id + 1);
        if (to < 0) {
            image_unref(ov);
            return wait_done(s, slot, id, error);
        }
        release_slot(s, &s->slots[to]);
        pthread_mutex_lock(&s->lock);
        s->slots[to] = s->slots[slot];      // the frame moves: its release goes with it
        s->slots[slot].id = 0;
        s->slots[slot].release = NULL;
        pthread_mutex_unlock(&s->lock);
        if (s->ready == slot) s->ready = -1;
        slot = to;
    }
    pack_slot(s, slot, ov);
    int status = wait_done(s, slot, id, error);
    s->ready = status ? -1 : slot;
    return status;
}

// Readies frame id: waits for its packing, then packs it again when the overlay changed since (just in time for
// controls the user is working; also when the frame was already shown, so a paused picture follows the overlay).
static int ready_frame(struct suisui_session *s, uint64_t id, bool on_any_change, const char **error)
{
    int slot = slot_of(s, id);
    if (slot < 0) {
        if (error) *error = "frame not submitted";
        return -1;
    }
    int status = wait_done(s, slot, id, error);
    struct image *ov = s->overlay || on_any_change ? overlay_now(s) : NULL;
    const struct slot *sl = &s->slots[slot];
    bool stale = on_any_change ? (ov ? ov->gen : 0) != sl->ov_gen : s->overlay && sl->ui_gen != s->ui_seen;
    // The pointer moved since this frame was packed: packed again, so it shows where the mouse is now.
    sample_pointer(s);
    pthread_mutex_lock(&s->lock);
    stale = stale || (s->pointer_wanted && sl->pointer_gen != s->pointer_gen);
    pthread_mutex_unlock(&s->lock);
    if (stale) {
        status = repack(s, slot, ov, error);
    } else {
        image_unref(ov);
        s->ready = status ? -1 : slot;
    }
    // Frames before this one won't be shown any more.
    for (int k = 0; k < s->nslots; k++)
        if (s->slots[k].id && s->slots[k].id < id) release_slot(s, &s->slots[k]);
    if (id > s->waited) s->waited = id;
    return status;
}

int suisui_session_wait(struct suisui_session *s, uint64_t id, const char **error)
{
    return ready_frame(s, id, false, error);
}

int suisui_session_redraw(struct suisui_session *s, uint64_t id, const struct suisui_layer *subtitles,
                          const char **error)
{
    take_subtitles(s, subtitles);
    return ready_frame(s, id, true, error);
}

void suisui_session_show(struct suisui_session *s)
{
    if (s->ready >= 0) suisui_display_queue(s->disp, s->ready);
}

void suisui_session_timing(struct suisui_session *s, uint64_t *shown_ns, uint64_t *period_ns)
{
    suisui_display_timing(s->disp, shown_ns, period_ns);
}

double suisui_session_refresh_hz(struct suisui_session *s)
{
    return suisui_display_refresh_hz(s->disp);
}

void suisui_session_close(struct suisui_session *s)
{
    if (!s) return;
    if (s->disp && s->packed) {
        struct suisui_display_stats st;
        suisui_display_get_stats(s->disp, &st);
        say(s, SUISUI_LOG_INFO, "SCORE held %d of %d swaps; refresh %.3f Hz; repeated %d, skipped %llu", st.held,
            st.swaps, st.refresh_hz, st.repeats, (unsigned long long)st.skipped);
        say(s, SUISUI_LOG_INFO, "engine %.1f ms per frame (max %.1f), %d frames (%d with an enhancement layer); swaps "
            "over 50 ms apart: %d (max gap %.1f ms)", s->pack_ns / 1e6 / s->packed, s->pack_max_ns / 1e6, s->packed,
            s->el_frames, st.late_gaps, st.max_gap_ms);
    }
    if (s->watch) {
        dispatch_source_cancel(s->watch);
        dispatch_sync(s->watch_queue, ^{});
    }
    for (int k = 0; k < MAX_SLOTS; k++)
        release_slot(s, &s->slots[k]);
    dispatch_sync(s->packer, ^{});      // queued packing and releases finish before the display and engine go away
    if (s->overlay) s->ov_stop(s->overlay);
    // The TV goes back to its mode while the last Dolby Vision frame still shows behind the cover (as CB1's mode-change
    // hold): macOS's own frames never reach a TV still in Dolby Vision.
    if (s->restore[0]) run(s, s->mode_program, s->restore);
    suisui_display_close(s->disp);
    image_unref(s->current);
    free(s->spare[0]);
    free(s->spare[1]);
    free((void *)s->dump);
    if (s->engine) s->destroy(s->engine);
    // The overlay plug-in may still be stopping on its own thread: its library stays loaded.
    free(s->subs);
    pthread_mutex_destroy(&s->lock);
    pthread_cond_destroy(&s->cond);
    free(s);
}
