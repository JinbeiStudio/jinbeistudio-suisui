/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Unit tests for the session (core/suisui_session.c), with a fake engine and a fake overlay plug-in, the display in
 * its headless mode and no cover: what the session hands the engine, frame by frame. */
#include <assert.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <mach/mach_time.h>
#include "suisui_display.h"
#include "suisui_session.h"
#include "fake.h"


static const char *engine_path, *overlay_path;
static int (*engine_count)(void);
static const struct fake_call *(*engine_call)(int);
static void (*engine_reset)(int, int, int);
static void (*overlay_paint)(int, int, int, int, const unsigned char[4]);
static void (*overlay_glass)(float);

static int released[64];
static void release(void *ctx) { released[(int)(intptr_t)ctx]++; }

// A 3840x2160 10-bit frame with no real pixels: the fake engine only reads pts and the overlay.
static uint16_t plane[16];
static struct suisui_frame frame_at(double pts)
{
    return (struct suisui_frame){.w = SUISUI_TUNNEL_W, .h = SUISUI_TUNNEL_H, .y = (void *)plane, .u = (void *)plane, .v = (void *)plane,
                                 .dovi = plane, .dovi_size = sizeof(plane), .pts = pts};
}

// A subtitle layer: one square of colour at (100, 100)-(200, 200). Free its pixels when done.
static int square[1][4] = {{100, 100, 200, 200}};
static struct suisui_layer subtitle_square(const unsigned char bgra[4])
{
    uint8_t *px = calloc((size_t)SUISUI_TUNNEL_W * SUISUI_TUNNEL_H, 4);
    for (int y = 100; y < 200; y++)
        for (int x = 100; x < 200; x++) memcpy(px + ((size_t)y * SUISUI_TUNNEL_W + x) * 4, bgra, 4);
    return (struct suisui_layer){.pixels = px, .stride = SUISUI_TUNNEL_W * 4, .rects = (const int (*)[4])square,
                                 .count = 1, .changed = 1};
}

static struct suisui_session *open_session(const char *overlay, const char *mode_switch, const char **error)
{
    struct suisui_session_opts o = {.engine = engine_path, .overlay = overlay, .cover = "none",
                                    .mode_switch = mode_switch, .headless = 1};
    return suisui_session_open(&o, error);
}

// As a player does: hand in the frames ahead not handed in yet, wait for the current one, show it.
// The subtitles count as changed for the first frame handed in only, as a player reports them.
static int play(struct suisui_session *s, uint64_t id, const struct suisui_layer *subs)
{
    int r_wait = -1;
    struct suisui_layer layer = subs ? *subs : (struct suisui_layer){0};
    // The current frame first, then the ones ahead (include/suisui_session.h).
    for (uint64_t k = id; k < id + (uint64_t)suisui_session_ahead(s); k++) {
        if (!suisui_session_has(s, k)) {
            struct suisui_frame f = frame_at((double)k);
            suisui_session_submit(s, k, &f, subs ? &layer : NULL, release, (void *)(intptr_t)k);
            layer.changed = 0;
        }
        if (k == id) r_wait = suisui_session_wait(s, id, NULL);
    }
    suisui_session_show(s);
    return r_wait;
}

static const struct fake_call *last_for(double pts)
{
    for (int i = engine_count() - 1; i >= 0; i--)
        if (engine_call(i)->pts == pts) return engine_call(i);
    return NULL;
}

static int packs_of(double pts)
{
    int n = 0;
    for (int i = 0; i < engine_count(); i++) n += engine_call(i)->pts == pts;
    return n;
}

static void test_refuses_bad_setups(void)
{
    const char *error = NULL;
    struct suisui_session_opts o = {.engine = "/nonexistent/libnothing.dylib", .cover = "none", .headless = 1};
    assert(!suisui_session_open(&o, &error) && error);
    error = NULL;
    assert(!open_session(NULL, "/usr/bin/false", &error) && error);
    struct suisui_session *s = open_session(NULL, "/usr/bin/true", &error);
    assert(s);
    suisui_session_close(s);
}

static void test_mode_switch_and_switch_back(void)
{
    char dir[] = "/tmp/suisui-mode-XXXXXX", tool[256], log[256];
    assert(mkdtemp(dir));
    snprintf(tool, sizeof(tool), "%s/mode", dir);
    snprintf(log, sizeof(log), "%s/log", dir);
    FILE *fp = fopen(tool, "w");
    fprintf(fp, "#!/bin/sh\necho \"$*\" >> %s\n", log);
    fclose(fp);
    chmod(tool, 0755);
    const char *args[] = {"dolbytv", "24", NULL}, *back[] = {"back", NULL};
    struct suisui_session_opts o = {.engine = engine_path, .cover = "none", .mode_switch = tool,
                                    .mode_switch_args = args, .mode_restore_args = back, .headless = 1};
    struct suisui_session *s = suisui_session_open(&o, NULL);
    assert(s);
    suisui_session_close(s);
    char seen[64] = "";
    fp = fopen(log, "r");
    size_t n = fread(seen, 1, sizeof(seen) - 1, fp);
    seen[n] = 0;
    fclose(fp);
    assert(!strcmp(seen, "dolbytv 24\nback\n"));
    unlink(log); unlink(tool); rmdir(dir);
}

static void test_frames_flow_and_release_once(void)
{
    engine_reset(0, 0, 3);
    memset(released, 0, sizeof(released));
    struct suisui_session *s = open_session(NULL, NULL, NULL);
    assert(s);
    assert(suisui_session_ahead(s) >= 1);
    for (uint64_t id = 1; id <= 10; id++) {
        int r = play(s, id, NULL);
        assert(id == 3 ? r < 0 : r == 0);      // frame 3 is refused by the fake engine
    }
    assert(!suisui_session_has(s, 1));          // shown frames are given back
    suisui_session_close(s);
    for (int id = 1; id <= 10; id++) assert(released[id] == 1);
    for (int id = 1; id <= 10; id++) assert(packs_of(id) == 1);
    for (int i = 1; i < engine_count(); i++) assert(engine_call(i)->pts > engine_call(i - 1)->pts);
}

static void test_wait_needs_a_submitted_frame(void)
{
    struct suisui_session *s = open_session(NULL, NULL, NULL);
    const char *error = NULL;
    assert(suisui_session_wait(s, 42, &error) < 0 && error);
    suisui_session_close(s);
}

static void test_subtitles_reach_the_engine(void)
{
    engine_reset(150, 150, -1);
    struct suisui_session *s = open_session(NULL, NULL, NULL);
    const unsigned char grey[4] = {64, 64, 64, 128};
    struct suisui_layer subs = subtitle_square(grey);
    assert(play(s, 1, &subs) == 0);
    const struct fake_call *c = last_for(1);
    assert(c->overlay && c->changed && !memcmp(c->probe, grey, 4));
    subs.changed = 0;
    for (uint64_t id = 2; id <= 4; id++) assert(play(s, id, &subs) == 0);
    assert(last_for(4)->overlay && !last_for(4)->changed);   // same subtitles: nothing to upload again
    // Frames handed in ahead keep the subtitles of their time; the ones after lose them.
    for (uint64_t id = 5; id <= 20; id++) assert(play(s, id, NULL) == 0);
    assert(!last_for(20)->overlay);
    suisui_session_close(s);
    free((void *)subs.pixels);
}

static void test_subtitle_rects_are_clipped(void)
{
    engine_reset(0, 0, -1);
    struct suisui_session *s = open_session(NULL, NULL, NULL);
    uint8_t *px = calloc((size_t)SUISUI_TUNNEL_W * SUISUI_TUNNEL_H, 4);
    int rect[2][4] = {{-50, -50, 10, 10}, {SUISUI_TUNNEL_W - 10, SUISUI_TUNNEL_H - 10, 5000, 5000}};
    struct suisui_layer subs = {.pixels = px, .stride = SUISUI_TUNNEL_W * 4, .rects = (const int (*)[4])rect,
                                .count = 2, .changed = 1};
    assert(play(s, 1, &subs) == 0);
    suisui_session_close(s);
    free(px);
}

static void test_subtitles_changed_part(void)
{
    engine_reset(0, 0, -1);
    struct suisui_session *s = open_session(NULL, NULL, NULL);
    const unsigned char grey[4] = {64, 64, 64, 128};
    struct suisui_layer subs = subtitle_square(grey);
    assert(play(s, 1, &subs) == 0);
    // The player says what changed: only that is uploaded.
    int part[1][4] = {{120, 150, 180, 160}};
    subs.changed_rects = (const int (*)[4])part;
    subs.changed_count = 1;
    uint64_t id = 40;                       // past the frames handed in ahead
    struct suisui_frame f = frame_at((double)id);
    suisui_session_submit(s, id, &f, &subs, release, (void *)(intptr_t)0);
    assert(suisui_session_wait(s, id, NULL) == 0);
    const struct fake_call *c = last_for((double)id);
    assert(c->changed && c->dirty[0] == 120 && c->dirty[1] == 150 && c->dirty[2] == 180 && c->dirty[3] == 160);
    // It doesn't: the old and the new places together.
    int moved[1][4] = {{300, 300, 400, 400}};
    subs.rects = (const int (*)[4])moved;
    subs.changed_rects = NULL;
    subs.changed_count = 0;
    f = frame_at((double)++id);
    suisui_session_submit(s, id, &f, &subs, release, (void *)(intptr_t)0);
    assert(suisui_session_wait(s, id, NULL) == 0);
    c = last_for((double)id);
    assert(c->changed && c->dirty[0] == 100 && c->dirty[1] == 100 && c->dirty[2] == 400 && c->dirty[3] == 400);
    suisui_session_close(s);
    free((void *)subs.pixels);
}

static void test_overlay_blending_and_changed_part(void)
{
    engine_reset(150, 150, -1);
    struct suisui_session *s = open_session(overlay_path, NULL, NULL);
    assert(s);
    const unsigned char red[4] = {0, 0, 100, 255};
    overlay_paint(0, 0, 400, 400, red);
    const unsigned char grey[4] = {64, 64, 64, 128};
    struct suisui_layer subs = subtitle_square(grey);
    assert(play(s, 1, &subs) == 0);
    // Premultiplied "over": subtitle + controls * (255 - 128) / 255.
    const unsigned char want[4] = {64, 64, 64 + 100 * 127 / 255, 128 + 255 * 127 / 255};
    assert(!memcmp(last_for(1)->probe, want, 4));
    subs.changed = 0;
    // Only part of the controls changes: the engine is told that part, to upload only it.
    const unsigned char blue[4] = {100, 0, 0, 255};
    overlay_paint(10, 10, 20, 20, blue);
    assert(play(s, 2, &subs) == 0);
    const struct fake_call *c = last_for(2);
    assert(c->changed && c->dirty[0] == 10 && c->dirty[1] == 10 && c->dirty[2] == 20 && c->dirty[3] == 20);
    suisui_session_close(s);
    free((void *)subs.pixels);
}

static void test_glass_goes_with_its_picture(void)
{
    engine_reset(5, 5, -1);
    struct suisui_session *s = open_session(overlay_path, NULL, NULL);
    const unsigned char a[4] = {10, 10, 10, 128};
    overlay_glass(300);
    overlay_paint(0, 0, 50, 50, a);
    assert(play(s, 1, NULL) == 0);
    assert(last_for(1)->panes == 1 && last_for(1)->pane_x == 300);
    overlay_glass(320);
    overlay_paint(0, 0, 50, 50, a);
    assert(play(s, 2, NULL) == 0);
    assert(last_for(2)->pane_x == 320);
    overlay_glass(0);
    overlay_paint(0, 0, 50, 50, a);
    assert(play(s, 3, NULL) == 0);
    assert(last_for(3)->overlay && last_for(3)->panes == 0);
    suisui_session_close(s);
}

static void test_changed_controls_repack_and_go_just_in_time(void)
{
    engine_reset(5, 5, -1);
    struct suisui_session *s = open_session(overlay_path, NULL, NULL);
    const unsigned char a[4] = {10, 10, 10, 255}, b[4] = {200, 200, 200, 255};
    overlay_paint(0, 0, 50, 50, a);
    assert(play(s, 1, NULL) == 0);
    // Frame 2 was packed ahead with a; the controls change before it shows: it is packed again with b.
    struct suisui_frame f = frame_at(2);
    if (!suisui_session_has(s, 2)) suisui_session_submit(s, 2, &f, NULL, release, (void *)(intptr_t)2);
    assert(suisui_session_wait(s, 1, NULL) == 0);    // lets frame 2's first packing finish
    overlay_paint(0, 0, 50, 50, b);
    assert(suisui_session_wait(s, 2, NULL) == 0);
    assert(packs_of(2) == 2 && !memcmp(last_for(2)->probe, b, 4));
    assert(suisui_session_ahead(s) == 1);             // just in time while the controls change
    suisui_session_close(s);
}

static int redraws_asked;
static void count_redraw(void *ctx) { redraws_asked++; }

static struct suisui_session *open_with_overlay(void)
{
    struct suisui_session_opts o = {.engine = engine_path, .overlay = overlay_path, .cover = "none", .headless = 1,
                                    .redraw_needed = count_redraw};
    return suisui_session_open(&o, NULL);
}

static void test_seek_never_writes_the_picture_on_screen(void)
{
    engine_reset(0, 0, -1);
    struct suisui_session *s = open_session(NULL, NULL, NULL);
    for (uint64_t id = 1; id <= 5; id++) assert(play(s, id, NULL) == 0);
    const void *showing = last_for(5)->out, *before = last_for(4)->out;
    // A seek: mpv's frame ids jump by 12. None of the new frames may go into the surfaces the display still uses.
    int from = engine_count();
    for (uint64_t id = 17; id <= 21; id++) {
        struct suisui_frame f = frame_at((double)id);
        suisui_session_submit(s, id, &f, NULL, release, (void *)(intptr_t)0);
    }
    assert(suisui_session_wait(s, 17, NULL) == 0);
    for (int i = from; i < engine_count(); i++)
        assert(engine_call(i)->out != showing && engine_call(i)->out != before);
    suisui_session_close(s);
}

static void test_dropped_frames_are_given_back(void)
{
    engine_reset(0, 0, -1);
    memset(released, 0, sizeof(released));
    struct suisui_session *s = open_session(NULL, NULL, NULL);
    assert(play(s, 1, NULL) == 0);
    // The player drops frames 2 to 6 it had handed in, then goes on from 7: they come back, and it keeps playing.
    for (uint64_t id = 2; id <= 6; id++) {
        struct suisui_frame f = frame_at((double)id);
        if (!suisui_session_has(s, id)) suisui_session_submit(s, id, &f, NULL, release, (void *)(intptr_t)id);
    }
    for (uint64_t id = 7; id <= 20; id++) assert(play(s, id, NULL) == 0);
    for (int id = 2; id <= 6; id++) assert(released[id] == 1);
    suisui_session_close(s);
}

static void test_redraw_follows_the_overlay_without_touching_the_screen(void)
{
    engine_reset(5, 5, -1);
    redraws_asked = 0;
    struct suisui_session *s = open_with_overlay();
    const unsigned char a[4] = {10, 10, 10, 255}, b[4] = {200, 200, 200, 255};
    overlay_paint(0, 0, 50, 50, a);
    assert(play(s, 1, NULL) == 0);
    const void *shown = last_for(1)->out;
    // Paused on frame 1: the controls change, the player is asked to redraw, and the frame is packed again elsewhere.
    overlay_paint(0, 0, 50, 50, b);
    for (int i = 0; i < 50 && !redraws_asked; i++) usleep(10000);
    assert(redraws_asked >= 1);
    assert(suisui_session_redraw(s, 1, NULL, NULL) == 0);
    suisui_session_show(s);
    assert(packs_of(1) == 2 && !memcmp(last_for(1)->probe, b, 4) && last_for(1)->out != shown);
    // Nothing changed since: a redraw packs nothing.
    assert(suisui_session_redraw(s, 1, NULL, NULL) == 0);
    assert(packs_of(1) == 2);
    suisui_session_close(s);
}

static void test_paused_frame_follows_new_subtitles(void)
{
    engine_reset(150, 150, -1);
    struct suisui_session *s = open_session(NULL, NULL, NULL);
    assert(play(s, 1, NULL) == 0);
    const unsigned char grey[4] = {64, 64, 64, 128};
    struct suisui_layer subs = subtitle_square(grey);
    assert(suisui_session_redraw(s, 1, &subs, NULL) == 0);
    assert(packs_of(1) == 2 && last_for(1)->overlay && !memcmp(last_for(1)->probe, grey, 4));
    suisui_session_close(s);
    free((void *)subs.pixels);
}

static void test_failed_upload_is_redone_whole(void)
{
    engine_reset(0, 0, 2);           // frame 2 is refused
    struct suisui_session *s = open_with_overlay();
    const unsigned char a[4] = {10, 10, 10, 255}, b[4] = {20, 20, 20, 255}, c[4] = {30, 30, 30, 255};
    overlay_paint(0, 0, 50, 50, a);
    assert(play(s, 1, NULL) == 0);
    overlay_paint(10, 10, 20, 20, b);
    struct suisui_frame f = frame_at(2);
    if (!suisui_session_has(s, 2)) suisui_session_submit(s, 2, &f, NULL, release, (void *)(intptr_t)2);
    assert(suisui_session_wait(s, 2, NULL) < 0);
    overlay_paint(30, 30, 40, 40, c);
    assert(play(s, 30, NULL) == 0);
    const struct fake_call *k = last_for(30);
    assert(k->changed && !k->dirty[0] && !k->dirty[1] && !k->dirty[2] && !k->dirty[3]);   // all of it
    suisui_session_close(s);
}

static void test_subtitle_hold_and_white_level(void)
{
    engine_reset(0, 0, -1);
    struct suisui_session_opts o = {.engine = engine_path, .cover = "none", .headless = 1, .subtitle_hold = 1,
                                    .gui_nits = 300};
    struct suisui_session *s = suisui_session_open(&o, NULL);
    assert(play(s, 1, NULL) == 0);
    assert(!last_for(1)->hold && last_for(1)->gui_nits == 300);   // no subtitles yet: the film's own active area
    const unsigned char grey[4] = {64, 64, 64, 128};
    struct suisui_layer subs = subtitle_square(grey);
    assert(play(s, 2, &subs) == 0);
    // Once subtitles showed, the full frame is held, also between lines.
    for (uint64_t id = 3; id <= 20; id++) assert(play(s, id, NULL) == 0);
    assert(last_for(20)->hold && !last_for(20)->overlay);
    suisui_session_close(s);
    free((void *)subs.pixels);
}

static uint64_t mach_ns(void)
{
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    return mach_absolute_time() * tb.numer / tb.denom;
}

static void test_timing_for_lip_sync(void)
{
    engine_reset(0, 0, -1);
    struct suisui_session *s = open_session(NULL, NULL, NULL);   // simulated screen at 24 Hz
    uint64_t shown = 1, period = 1;
    suisui_session_timing(s, &shown, &period);
    assert(!shown && !period);                                    // nothing shown yet: unknown
    uint64_t prev = 0, p24 = 1000000000ull / 24;
    for (uint64_t id = 1; id <= 30; id++) {
        assert(play(s, id, NULL) == 0);
        suisui_session_timing(s, &shown, &period);
        if (prev) {
            assert(shown > prev);
            uint64_t step = shown - prev;
            assert(step > p24 * 8 / 10 && step < p24 * 12 / 10);
        }
        if (shown) prev = shown;
    }
    uint64_t now = mach_ns();
    assert(period > p24 * 99 / 100 && period < p24 * 101 / 100);
    // The frame just queued shows after the one in flight (never in the past, and within a few refreshes).
    assert(shown >= now + period / 2 && shown <= now + 4 * period);
    suisui_session_close(s);
}

// The mouse as the test moves it: in tunnel pixels, on the TV or not.
static int mouse_x = 500, mouse_y = 400, mouse_on = 1;
static int fake_mouse(void *ctx, int *x, int *y)
{
    *x = mouse_x;
    *y = mouse_y;
    return mouse_on;
}

static void test_pointer_follows_the_mouse(void)
{
    engine_reset(0, 0, -1);
    struct suisui_session_opts o = {.engine = engine_path, .cover = "none", .headless = 1, .pointer = 1,
                                    .pointer_position = fake_mouse};
    struct suisui_session *s = suisui_session_open(&o, NULL);
    assert(s);
    mouse_x = 500; mouse_y = 400; mouse_on = 1;
    assert(play(s, 1, NULL) == 0);
    assert(!last_for(1)->pointer);                // where the mouse starts isn't a move: no pointer yet
    mouse_x = 600;
    assert(suisui_session_ahead(s) == 1);         // moving: frames packed just in time
    uint64_t id = 40;
    struct suisui_frame f = frame_at((double)id);
    suisui_session_submit(s, id, &f, NULL, release, (void *)(intptr_t)0);
    assert(suisui_session_wait(s, id, NULL) == 0);
    const struct fake_call *c = last_for((double)id);
    assert(c->pointer && c->pointer_x == 600 - 3 && c->pointer_y == 400 - 3 && c->pointer_changed);   // tip on the mouse
    // Packed, then the mouse moves before it shows: packed again where the mouse is now; the arrow isn't sent again.
    f = frame_at((double)++id);
    suisui_session_submit(s, id, &f, NULL, release, (void *)(intptr_t)0);
    usleep(100000);
    mouse_x = 700;
    assert(suisui_session_wait(s, id, NULL) == 0);
    c = last_for((double)id);
    assert(packs_of((double)id) == 2 && c->pointer_x == 700 - 3 && !c->pointer_changed);
    // Off the TV: gone.
    mouse_on = 0;
    f = frame_at((double)++id);
    suisui_session_submit(s, id, &f, NULL, release, (void *)(intptr_t)0);
    assert(suisui_session_wait(s, id, NULL) == 0);
    assert(!last_for((double)id)->pointer);
    // Back, still: it hides a moment after the last move.
    mouse_on = 1;
    mouse_x = 800;
    suisui_session_ahead(s);
    usleep(3200000);
    f = frame_at((double)++id);
    suisui_session_submit(s, id, &f, NULL, release, (void *)(intptr_t)0);
    assert(suisui_session_wait(s, id, NULL) == 0);
    assert(!last_for((double)id)->pointer);
    assert(suisui_session_ahead(s) > 1);
    suisui_session_close(s);
}

int main(int argc, char **argv)
{
    assert(argc == 3);
    engine_path = argv[1];
    overlay_path = argv[2];
    void *e = dlopen(engine_path, RTLD_NOW | RTLD_LOCAL), *o = dlopen(overlay_path, RTLD_NOW | RTLD_LOCAL);
    assert(e && o);
    engine_count = (int (*)(void))dlsym(e, "fake_engine_count");
    engine_call = (const struct fake_call *(*)(int))dlsym(e, "fake_engine_call");
    engine_reset = (void (*)(int, int, int))dlsym(e, "fake_engine_reset");
    overlay_glass = (void (*)(float))dlsym(o, "fake_overlay_glass");
    overlay_paint = (void (*)(int, int, int, int, const unsigned char[4]))dlsym(o, "fake_overlay_paint");
    assert(engine_count && engine_call && engine_reset && overlay_paint);
    test_refuses_bad_setups();
    test_mode_switch_and_switch_back();
    test_frames_flow_and_release_once();
    test_wait_needs_a_submitted_frame();
    test_subtitles_reach_the_engine();
    test_subtitle_rects_are_clipped();
    test_subtitles_changed_part();
    test_overlay_blending_and_changed_part();
    test_glass_goes_with_its_picture();
    test_changed_controls_repack_and_go_just_in_time();
    test_seek_never_writes_the_picture_on_screen();
    test_dropped_frames_are_given_back();
    test_redraw_follows_the_overlay_without_touching_the_screen();
    test_paused_frame_follows_new_subtitles();
    test_failed_upload_is_redone_whole();
    test_subtitle_hold_and_white_level();
    test_timing_for_lip_sync();
    test_pointer_follows_the_mouse();
    puts("session: all tests passed");
    return 0;
}
