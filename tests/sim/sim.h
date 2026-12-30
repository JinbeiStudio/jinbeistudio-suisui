/* SPDX-License-Identifier: GPL-2.0-or-later */
/* A simulated Mac and TV, for tests: the display chip (sim_chip.c) replaces macOS's functions at link time, so Suisui's
 * own display code runs unchanged; the TV (sim_tv.c) decodes what arrives, as a TV does. */
#ifndef SUISUI_SIM_H
#define SUISUI_SIM_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct sim_controller {
    const char *driver, *chip;          /* the driver's class, and its display processor */
    bool external, attached;
};

struct sim_mac {
    const char *name;
    bool builtin_screen;
    struct sim_controller c[4];
    int count;
};

/* MacBook Air M1: read from the real one (ioreg). Mac mini M4: from a user's report (HDMI port). */
extern const struct sim_mac sim_macbook_air_m1, sim_macbook_air_m1_unplugged, sim_mac_mini_m4;

struct sim_link {
    double hz;                          /* the TV's refresh */
    int jitter_us;                      /* how late a waiting thread may wake after a refresh */
    bool dolby_vision;                  /* the TV is in its Dolby Vision mode: other modes refuse the tunnel */
};

void sim_start(const struct sim_mac *mac, struct sim_link link);
void sim_unplug(void);

struct sim_figures {
    int refreshes, shown;               /* since the first frame; swaps that reached the glass */
    int repeated, merged;               /* refreshes showing the same swap again; swaps lost under a later one */
    int controller;                     /* which controller was opened (-1: none) */
    int refused;
    int awake;                          /* requests to keep the screens on, held now */
    bool woken;                         /* screens asleep were woken */
};
struct sim_figures sim_read(void);
/* Called with each frame as it reaches the glass (its pixels, 3840x2160x4). */
void sim_on_glass(void (*fn)(void *ctx, const uint8_t *px, size_t stride), void *ctx);

/* Called before each swap, when set: the TV's mode may have changed since the last one. */
extern void (*sim_each_swap)(struct sim_link *link);

struct sim_tv_frame {
    int packets;                        /* metadata packets whose checksum is right */
    int bad;                            /* copies whose checksum is wrong */
    size_t metadata;                    /* bytes of Dolby Vision metadata announced */
};
/* Decodes a tunnel frame's metadata as the TV does. False: the TV wouldn't stay in Dolby Vision on it. */
bool sim_tv_decode(const uint8_t *px, size_t stride, struct sim_tv_frame *out);
#endif
