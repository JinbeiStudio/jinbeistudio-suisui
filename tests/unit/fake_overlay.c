/* SPDX-License-Identifier: GPL-2.0-or-later */
/* A stand-in overlay plug-in for the session's unit tests: an image the test fills and marks as changed. */
#include <stdlib.h>
#include <string.h>
#include "suisui_overlay.h"

enum { W = SUISUI_TUNNEL_W, H = SUISUI_TUNNEL_H };
struct suisui_overlay { uint8_t *px; uint64_t gen; int rect[4]; int visible; float pane_x; };
static struct suisui_overlay *the;

struct suisui_overlay *suisui_overlay_start(void (*log)(void *, int, const char *), void *log_ctx)
{
    the = calloc(1, sizeof(*the));
    the->px = calloc((size_t)W * H, 4);
    return the;
}
const uint8_t *suisui_overlay_lock(struct suisui_overlay *o, size_t *stride, uint64_t *gen)
{
    *stride = (size_t)W * 4;
    *gen = o->gen;
    return o->visible ? o->px : NULL;
}
void suisui_overlay_changed(struct suisui_overlay *o, uint64_t since, int rect[4])
{
    if (since + 1 == o->gen) memcpy(rect, o->rect, sizeof(o->rect));
    else { rect[0] = rect[1] = 0; rect[2] = W; rect[3] = H; }
}
int suisui_overlay_glass(struct suisui_overlay *o, struct suisui_glass out[SUISUI_MAX_GLASS])
{
    if (o->pane_x <= 0) return 0;
    out[0] = (struct suisui_glass){.x = o->pane_x, .w = 100, .h = 100, .blur = 48, .saturation = 1, .opacity = 1};
    return 1;
}
void suisui_overlay_unlock(struct suisui_overlay *o) {}
void suisui_overlay_stop(struct suisui_overlay *o) { free(o->px); free(o); the = NULL; }

/* Test hook: paints a premultiplied BGRA colour into a rectangle, as one new generation. */
void fake_overlay_paint(int x0, int y0, int x1, int y1, const uint8_t bgra[4])
{
    for (int y = y0; y < y1; y++)
        for (int x = x0; x < x1; x++) memcpy(the->px + ((size_t)y * W + x) * 4, bgra, 4);
    the->rect[0] = x0; the->rect[1] = y0; the->rect[2] = x1; the->rect[3] = y1;
    the->visible = 1;
    the->gen++;
}
/* Test hook: a pane of glass there from the next painting on (0 = none). */
void fake_overlay_glass(float x) { the->pane_x = x; }
