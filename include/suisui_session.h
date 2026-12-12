/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Suisui session: everything a player needs for TV-led Dolby Vision on a Mac, behind a few calls. It loads an engine,
 * opens the display (with its cover), switches the display's mode, packs frames ahead on its own queue, blends the
 * player's subtitles and an optional overlay plug-in (the app's controls) into them, and shows one per refresh.
 *
 * A player adapter only turns its decoded frames into struct suisui_frame:
 *   open → for each frame: submit and wait for the current one, then submit the ones ahead → show → … → close
 * Waiting gives back the frames before the current one (ones the player dropped included), so the frames ahead find
 * surfaces: always wait for the current frame before submitting more.
 *
 * Plain C, no player types. */
#ifndef SUISUI_SESSION_H
#define SUISUI_SESSION_H
#include <stddef.h>
#include <stdint.h>
#include "suisui_engine.h"

#define SUISUI_SESSION_API 5

struct suisui_session_opts {
    const char *engine;         /* engine dylib; NULL or "" = libsuisui-cb1.dylib next to libsuisui */
    const char *overlay;        /* overlay plug-in: a dylib path, or a name ("webkit" = libsuisui-webkit.dylib next to
                                 * libsuisui); NULL or "" = none */
    const char *cover;          /* cover program hiding the desktop on that display; NULL or "" = suisui-cover next to
                                 * libsuisui; "none" = no cover */
    const char *cover_screen;   /* name of the TV's screen, as macOS shows it (e.g. "LG") */
    const char *mode_switch;    /* program run once the cover is up, before the first frame (puts the display in its
                                 * Dolby Vision mode), e.g. "suisui-mode" (a bare name is looked for next to
                                 * libsuisui); NULL or "" = none */
    const char *const *mode_switch_args;  /* its arguments, NULL-terminated (e.g. "dolbytv", "23.976"); may be NULL */
    const char *const *mode_restore_args; /* run with the same program when the session closes (e.g. "back");
                                           * NULL = leave the display as it is */
    int internal;               /* 1: dry run on the built-in screen (shows the raw carrier) */
    void (*log)(void *ctx, int level, const char *msg);   /* optional; levels SUISUI_LOG_* (suisui_common.h) */
    void *log_ctx;
    double refresh_hz;          /* the refresh the mode switch asks for (the film's rate); 0 = measured only */
    int headless;               /* 1 (tests): no screen, no cover; a simulated screen at refresh_hz (24 if 0) */
    const char *dump;           /* tests: file to write the first packed frame carrying an overlay to; NULL = none */
    /* Called (from a session thread) when the overlay plug-in's image changed, so a paused or still player redraws
     * its current frame with suisui_session_redraw. Optional. */
    void (*redraw_needed)(void *ctx);
    /* White level of subtitles and controls in nits; 0 = 203 (BT.2408). CoreELEC uses 300. */
    double gui_nits;
    /* 1: once subtitles have shown, the TV keeps the full-frame active area for the rest of the session instead of
     * switching at every subtitle line (Kodi's and CoreELEC's default). */
    int subtitle_hold;
    /* 1: the mouse's pointer is drawn on the TV while it moves there. macOS's own is hidden on the TV during the film
     * (each of its redraws would drop the TV out of Dolby Vision), so this is the only one players get; clicks still
     * go to whatever is under it. */
    int pointer;
    /* Tests: where the pointer is, in tunnel pixels; returns 0 when it isn't on the TV. NULL = the mouse's. */
    int (*pointer_position)(void *ctx, int *x, int *y);
};

/* Subtitles (or any player-drawn layer) over the whole 3840x2160 raster: premultiplied BGRA, visible only inside
 * rects. Pass changed = 1 when its pixels differ from the previous call's; NULL = no subtitles. */
struct suisui_layer {
    const uint8_t *pixels;
    size_t stride;
    const int (*rects)[4];      /* x0, y0, x1, y1 */
    int count;
    int changed;
    /* Optional, with changed: where it differs from the previous call (areas cleared included), so only that is
     * uploaded. NULL = the old and new rects. */
    const int (*changed_rects)[4];
    int changed_count;
};

struct suisui_session;

/* NULL on failure (*error gets a static message). */
struct suisui_session *suisui_session_open(const struct suisui_session_opts *opts, const char **error);

/* How many frames, counting the current one, to submit ahead: more for smoothness, 1 while the overlay or the pointer
 * changes (so a click or a move shows at once). It changes during playback; ask before each frame. */
int suisui_session_ahead(struct suisui_session *s);

/* 1 when frame id was already submitted and is still held for showing. */
int suisui_session_has(struct suisui_session *s, uint64_t id);

/* Hands frame id (increasing, from 1) in, with the subtitles at its time. Its planes must stay valid until the session
 * calls release(release_ctx), from any thread. Packing starts at once, in the background. */
void suisui_session_submit(struct suisui_session *s, uint64_t id, const struct suisui_frame *frame,
                           const struct suisui_layer *subtitles, void (*release)(void *ctx), void *release_ctx);

/* Waits until frame id is packed (again, if the overlay changed since), and makes it the one show() puts up.
 * 0 = ready, <0 = the engine refused it (*error, optional, says why). */
int suisui_session_wait(struct suisui_session *s, uint64_t id, const char **error);

/* For a frame already waited for and shown again (a redraw, a paused picture): takes the subtitles as they are now
 * and packs the frame again when they or the overlay changed, without touching the picture on screen. Then show().
 * Same return as wait(). */
int suisui_session_redraw(struct suisui_session *s, uint64_t id, const struct suisui_layer *subtitles,
                          const char **error);

/* Shows the frame wait() readied at the next free refresh; blocks while the display's queue is full, so the player
 * runs at the link's real refresh. */
void suisui_session_show(struct suisui_session *s);

/* Refresh of the link in Hz: measured once frames show, until then the expected refresh_hz (0 if none). */
double suisui_session_refresh_hz(struct suisui_session *s);

/* After show(): when that frame will be on screen (nanoseconds of the Mac's clock, mach_absolute_time converted) and
 * the refresh period; 0 until known. Players use it for lip sync, as Kodi subtracts its display latency. */
void suisui_session_timing(struct suisui_session *s, uint64_t *shown_ns, uint64_t *period_ns);

/* Logs the session's figures (swaps held, engine time), stops everything and frees it. */
void suisui_session_close(struct suisui_session *s);

#endif
