/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Suisui display: shows Dolby Vision tunnel frames (3840x2160, 8-bit RGB carrier) on the Mac's external display by
 * swapping them straight to its display chip as a DCP passthrough layer ('===1'), bypassing WindowServer, so the TV's
 * own Dolby Vision engine decodes them. The Mac must already be in a 3840x2160 DolbyVision mode.
 *
 * The player packs frames into the display's surfaces ("slots") and queues them; a real-time presenter thread shows
 * exactly one queued frame per refresh of the link. A full-screen cover window keeps WindowServer from swapping on
 * that display (each of its swaps would take a refresh from ours).
 *
 * Plain C, no player types. */
#ifndef SUISUI_DISPLAY_H
#define SUISUI_DISPLAY_H
#include <stddef.h>
#include <stdint.h>
#include "suisui_common.h"

#define SUISUI_DISPLAY_API 3


struct suisui_display_opts {
    int internal;               /* 1: dry run on the built-in screen (normal ARGB layer, scaled; shows raw carrier) */
    const char *cover_path;     /* cover program (suisui-cover); NULL or "" = none */
    const char *cover_screen;   /* part of the TV's screen name; NULL or "" = the first external screen */
    int queue_depth;            /* frames queued ahead of the screen, 1-4; 0 = default (1) */
    void (*log)(void *ctx, int level, const char *msg);   /* optional */
    void *log_ctx;
    int headless;               /* 1 (tests): no screen at all; a simulated one takes a queued frame each refresh */
    double refresh_hz;          /* the link's expected refresh (the film's rate once switched); 0 = 24. Measured
                                 * on a real screen from the first frames on; the simulated screen's rate */
    const char *const *restore_argv;  /* program and arguments (NULL-terminated) the cover runs if this process dies
                                       * without closing: puts the TV back in its mode. NULL = none */
};

struct suisui_display_stats {
    int swaps, held;            /* held: a swap shown more than ~1.3 refreshes after its submission */
    int repeats;                /* refreshes that showed the previous frame again (nothing queued) */
    uint64_t skipped;
    int late_gaps;              /* shown swaps more than 1.5 refreshes apart */
    double max_gap_ms, refresh_hz;
};

struct suisui_display;

/* Opens the display, creates the surfaces, starts the cover and the presenter. NULL on failure (*error set). */
struct suisui_display *suisui_display_open(const struct suisui_display_opts *opts, const char **error);

/* Number of slots. Slots queued or on screen must not be written: with queue depth q, a player may pack at most
 * slots - 2 - q frames ahead of the one it queues next. */
int suisui_display_slots(const struct suisui_display *d);
int suisui_display_queue_depth(const struct suisui_display *d);

/* 1 while the display uses that slot: queued, being shown, or still on the glass until the next frame's swap
 * completes. Never write into a busy slot. */
int suisui_display_slot_busy(struct suisui_display *d, int slot);

/* Write access to a slot's pixels (BGRA bytes, *stride bytes per row). Unlock when done. */
uint8_t *suisui_display_lock_slot(struct suisui_display *d, int slot, size_t *stride);
void suisui_display_unlock_slot(struct suisui_display *d, int slot);

/* Queues a packed slot for the next free refresh; blocks while the queue is full. 0 = ok, <0 = display failed. */
int suisui_display_queue(struct suisui_display *d, int slot);

/* Refresh of the link in Hz: measured once frames show, until then the expected refresh_hz (0 if none). */
double suisui_display_refresh_hz(struct suisui_display *d);

void suisui_display_get_stats(struct suisui_display *d, struct suisui_display_stats *out);

/* When the last queued frame will show, in nanoseconds of the Mac's clock (mach_absolute_time, converted), and the
 * refresh period; both 0 until frames show. For players that compensate for the display's latency (lip sync). */
void suisui_display_timing(struct suisui_display *d, uint64_t *next_shown_ns, uint64_t *period_ns);

/* Stops the presenter, closes the cover, frees the surfaces. */
void suisui_display_close(struct suisui_display *d);

#endif
