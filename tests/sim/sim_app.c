/* SPDX-License-Identifier: GPL-2.0-or-later */
/* The simulated Mac and TV as a library, for a whole player: swap_in.sh points a copy of libsuisui at it in place of
 * macOS's display frameworks, so the player and the rest of the process keep the real ones. The TV's mode comes from the
 * simulated suisui-mode (sim_modes.m). SUISUI_SIM=air|mini, SUISUI_SIM_DIR=folder (mode, figures). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "sim.h"

static int frames, rejected, wrong_mode;
static int inner, outer;                /* brightness range in the middle of the picture, and beside it */

static int range(const uint8_t *px, size_t stride, int x0, int y0)
{
    int lo = 255, hi = 0;
    for (int y = y0; y < y0 + 200; y += 4)
        for (int x = x0; x < x0 + 400; x += 4) {
            int v = px[(size_t)y * stride + (size_t)x * 4 + 1];
            if (v < lo) lo = v;
            if (v > hi) hi = v;
        }
    return hi - lo;
}

static void glass(void *ctx, const uint8_t *px, size_t stride)
{
    struct sim_tv_frame f;
    frames++;
    if (!sim_tv_decode(px, stride, &f)) rejected++;
    inner = range(px, stride, 1720, 980);
    outer = range(px, stride, 400, 980);
}

static void each_swap(struct sim_link *link)
{
    char path[1024], mode[64] = "";
    double hz = 0;
    snprintf(path, sizeof(path), "%s/mode", getenv("SUISUI_SIM_DIR"));
    FILE *f = fopen(path, "r");
    if (f) {
        if (fscanf(f, "%63s %lf", mode, &hz) == 2) link->hz = hz;
        fclose(f);
    }
    link->dolby_vision = !strcmp(mode, "DolbyVision");
    wrong_mode += !link->dolby_vision;
    // Written as it goes: a player that crashes leaves its figures too.
    struct sim_figures g = sim_read();
    snprintf(path, sizeof(path), "%s/figures", getenv("SUISUI_SIM_DIR"));
    if (!(f = fopen(path, "w"))) return;
    fprintf(f, "frames=%d rejected=%d refused=%d wrong_mode=%d merged=%d controller=%d awake=%d inner=%d outer=%d\n", frames,
            rejected, g.refused, wrong_mode, g.merged, g.controller, g.awake, inner, outer);
    fclose(f);
}

__attribute__((constructor)) static void start(void)
{
    const char *mac = getenv("SUISUI_SIM");
    if (!mac || !getenv("SUISUI_SIM_DIR")) { fputs("sim: SUISUI_SIM and SUISUI_SIM_DIR needed\n", stderr); abort(); }
    sim_start(!strcmp(mac, "mini") ? &sim_mac_mini_m4 : &sim_macbook_air_m1, (struct sim_link){.hz = 60, .jitter_us = 400});
    sim_on_glass(glass, NULL);
    sim_each_swap = each_swap;
}
