/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Suisui's display code on a simulated Mac and TV: the right display controller on each Mac, one new frame per refresh,
 * and the display time a player is told, measured as mpv does (its estimated rate and jitter). Refused modes and an
 * unplugged TV end cleanly. Usage: sim_timing_test controllers|steady <hz>|faults */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <sys/wait.h>
#include <unistd.h>
#include "sim.h"
#include "suisui_display.h"

#define CHECK(c, ...) do { if (!(c)) { printf("FAILED: " __VA_ARGS__); puts(""); fail = 1; } } while (0)
static int fail;
static const char *self;    /* also stands in for the cover: run with a duration, it says ready and stays */

static struct suisui_display *open_on(const struct sim_mac *mac, struct sim_link link)
{
    sim_start(mac, link);
    struct suisui_display_opts o = {.refresh_hz = link.hz, .cover_path = self};
    const char *error = NULL;
    return suisui_display_open(&o, &error);
}

static void controllers(void)
{
    struct sim_link link = {.hz = 60, .dolby_vision = true};
    const struct { const struct sim_mac *mac; int want; } t[] = {
        {&sim_macbook_air_m1, 1}, {&sim_mac_mini_m4, 0}, {&sim_macbook_air_m1_unplugged, -1}};
    for (int i = 0; i < 3; i++) {
        struct suisui_display *d = open_on(t[i].mac, link);
        int got = sim_read().controller;
        printf("%s: controller %d\n", t[i].mac->name, got);
        CHECK(!!d == (t[i].want >= 0) && got == t[i].want, "%s: expected controller %d", t[i].mac->name, t[i].want);
        suisui_display_close(d);
    }
}

/* A player like mpv: a frame ready at varying times within each refresh, the display time read after each hand-off. */
static void steady(double hz)
{
    const struct sim_mac *macs[] = {&sim_macbook_air_m1, &sim_mac_mini_m4};
    for (int m = 0; m < 2; m++) {
        struct suisui_display *d = open_on(macs[m], (struct sim_link){.hz = hz, .jitter_us = 400, .dolby_vision = true});
        if (!d) { CHECK(0, "%s: no display", macs[m]->name); continue; }
        int frames = (int)(hz * 8), n = 0, odd = 0;
        double period = 1e9 / hz, sum = 0, sq = 0;
        uint64_t prev = 0;
        unsigned seed = 7;
        for (int i = 0; i < frames; i++) {
            usleep((useconds_t)(rand_r(&seed) % (unsigned)(period / 1000 * 0.4)));    // decoding, uneven
            CHECK(!suisui_display_queue(d, i % suisui_display_slots(d)), "frame %d refused", i);
            uint64_t next, p;
            suisui_display_timing(d, &next, &p);
            if (i < hz) continue;                                                     // the first second settles
            if (prev) {
                double g = ((double)next - (double)prev) / period;
                sum += g; sq += (g - 1) * (g - 1); n++;
                odd += fabs(g - 1) > 0.3;
            }
            prev = next;
        }
        struct sim_figures f = sim_read();
        double rate = hz * n / sum, jitter = sqrt(sq / n);
        printf("%s at %.3f Hz: player measures %.3f Hz, jitter %.4f, %d odd steps; %d refreshes, %d repeated, %d merged\n",
               macs[m]->name, hz, rate, jitter, odd, f.refreshes, f.repeated, f.merged);
        CHECK(!f.merged && !f.refused, "%d frames lost, %d refused", f.merged, f.refused);
        if (getenv("SUISUI_VIRTUAL_MAC")) { puts("virtual Mac: smoothness not checked"); suisui_display_close(d); continue; }
        CHECK(fabs(rate / hz - 1) < 0.01, "the player would measure %.2f Hz", rate);
        CHECK(jitter < 0.05 && odd <= 1, "display times jump (jitter %.3f, %d odd steps)", jitter, odd);
        CHECK(f.repeated <= 2, "%d frames repeated", f.repeated);
        suisui_display_close(d);
    }
}

/* Whether the stand-in cover, this test's only child, still runs. */
static bool covered(void)
{
    return waitpid(-1, NULL, WNOHANG) == 0;
}

static void faults(void)
{
    struct suisui_display *d = open_on(&sim_macbook_air_m1, (struct sim_link){.hz = 60, .dolby_vision = false});
    for (int i = 0; i < 4; i++) { suisui_display_queue(d, i); usleep(40000); }
    CHECK(suisui_display_queue(d, 5) < 0, "frames accepted outside Dolby Vision");
    suisui_display_close(d);
    d = open_on(&sim_macbook_air_m1, (struct sim_link){.hz = 60, .dolby_vision = true});
    for (int i = 0; i < 10; i++) CHECK(!suisui_display_queue(d, i % 8), "refused while plugged in");
    CHECK(covered(), "no cover during the film");
    CHECK(sim_read().woken && sim_read().awake == 1, "the Mac may put the TV to sleep during a film");
    sim_unplug();
    int r = 0;
    for (int i = 0; i < 20 && !r; i++) { r = suisui_display_queue(d, i % 8); usleep(20000); }
    CHECK(r < 0, "the TV is gone and frames are still accepted");
    CHECK(!covered(), "the black cover stays over the desktop once the TV's picture is lost");
    suisui_display_close(d);
    CHECK(sim_read().awake == 0, "the screens can't sleep after the film");
    puts("wrong mode refused, unplugged TV noticed, screens kept on during the film only");
}

int main(int argc, char **argv)
{
    const char *what = argc > 1 ? argv[1] : "";
    if (atoi(what) > 0) { puts("ready"); fflush(stdout); pause(); }
    self = !strcmp(what, "faults") ? argv[0] : NULL;
    if (!strcmp(what, "controllers")) controllers();
    else if (!strcmp(what, "steady")) steady(argc > 2 ? atof(argv[2]) : 24);
    else if (!strcmp(what, "faults")) faults();
    else return 2;
    return fail;
}
