/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Suisui overlay plug-ins: a source of interface pixels drawn over the film (an app's own player controls, for
 * example), loaded at run time like engines. A plug-in is a dylib exporting the functions below; the session combines
 * its image with the player's subtitles and hands the result to the engine.
 * Plain C. */
#ifndef SUISUI_OVERLAY_H
#define SUISUI_OVERLAY_H
#include <stddef.h>
#include <stdint.h>
#include "suisui_common.h"

#define SUISUI_OVERLAY_API 2

struct suisui_overlay;

/* Starts the source. log is optional (levels as SUISUI_LOG_*). NULL when the source can't run here. */
typedef struct suisui_overlay *(*suisui_overlay_start_fn)(void (*log)(void *ctx, int level, const char *msg),
                                                          void *log_ctx);
/* The latest image (premultiplied BGRA, 3840x2160, *stride bytes per row), or NULL when it shows nothing. *gen changes
 * whenever its pixels change. Valid until unlock; the source doesn't change it meanwhile. */
typedef const uint8_t *(*suisui_overlay_lock_fn)(struct suisui_overlay *o, size_t *stride, uint64_t *gen);
/* Between lock and unlock: the part (x0, y0, x1, y1) that changed since generation since; all of the image when since
 * is 0 or too old to tell. */
typedef void (*suisui_overlay_changed_fn)(struct suisui_overlay *o, uint64_t since, int rect[4]);
/* Optional, between lock and unlock: the image's panes of glass, over which the film is to be blurred; how many. A pane
 * that moves makes a new generation. */
typedef int (*suisui_overlay_glass_fn)(struct suisui_overlay *o, struct suisui_glass out[SUISUI_MAX_GLASS]);
typedef void (*suisui_overlay_unlock_fn)(struct suisui_overlay *o);
/* Stops the source; it may finish freeing itself later, on its own thread. */
typedef void (*suisui_overlay_stop_fn)(struct suisui_overlay *o);

/* Exported names: suisui_overlay_start, suisui_overlay_lock, suisui_overlay_changed, suisui_overlay_unlock,
 * suisui_overlay_stop; optional: suisui_overlay_glass. */

#endif
