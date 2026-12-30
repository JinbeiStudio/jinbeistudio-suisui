/* SPDX-License-Identifier: GPL-2.0-or-later */
/* What every part of Suisui shares: the tunnel raster's size, log levels, and two small helpers (logging through an
 * optional callback, and merging changed areas). Plain C. */
#ifndef SUISUI_COMMON_H
#define SUISUI_COMMON_H
#include <stdarg.h>
#include <stdio.h>

/* The HDMI Dolby Vision tunnel's raster: every packed frame and overlay is this size. */
enum { SUISUI_TUNNEL_W = 3840, SUISUI_TUNNEL_H = 2160 };
enum { SUISUI_LOG_ERROR = 0, SUISUI_LOG_WARN = 1, SUISUI_LOG_INFO = 2, SUISUI_LOG_VERBOSE = 3 };

/* A pane of glass in an overlay, in tunnel pixels: the film under it is blurred before the overlay goes on top. */
enum { SUISUI_MAX_GLASS = 32 };
struct suisui_glass {
    float x, y, w, h, radius;       /* a rounded rectangle */
    float blur;                     /* standard deviation, as CSS's blur() */
    float saturation;               /* 1 = as it is */
    float opacity;                  /* 0..1: a pane fading in */
};

typedef void (*suisui_log_fn)(void *ctx, int level, const char *msg);

static inline void suisui_log(suisui_log_fn log, void *ctx, int level, const char *fmt, ...)
    __attribute__((format(printf, 4, 5)));
static inline void suisui_log(suisui_log_fn log, void *ctx, int level, const char *fmt, ...)
{
    if (!log) return;
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    log(ctx, level, buf);
}

/* Changed areas are x0, y0, x1, y1; an empty one (x1 <= x0) means "nothing". Grows r to cover add as well. */
static inline void suisui_rect_union(int r[4], const int add[4])
{
    if (add[2] <= add[0] || add[3] <= add[1]) return;
    if (r[2] <= r[0] || r[3] <= r[1]) {
        for (int i = 0; i < 4; i++) r[i] = add[i];
        return;
    }
    if (add[0] < r[0]) r[0] = add[0];
    if (add[1] < r[1]) r[1] = add[1];
    if (add[2] > r[2]) r[2] = add[2];
    if (add[3] > r[3]) r[3] = add[3];
}

#endif
