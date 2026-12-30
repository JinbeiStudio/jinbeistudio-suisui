/* SPDX-License-Identifier: GPL-2.0-or-later */
/* A stand-in engine for the session's unit tests: records what each pack call got. */
#include <stdlib.h>
#include <string.h>
#include "suisui_engine.h"
#include "fake.h"

enum { MAX_CALLS = 256 };
static struct fake_call calls[MAX_CALLS];
static int count, probe_x, probe_y, refuse_pts = -1;

struct suisui_engine { int unused; };

struct suisui_engine *suisui_create(const char **error) { return calloc(1, sizeof(struct suisui_engine)); }
void suisui_destroy(struct suisui_engine *e) { free(e); }

int suisui_pack(struct suisui_engine *e, const struct suisui_frame *f, unsigned char *out, size_t stride,
                const char **error)
{
    if (count < MAX_CALLS) {
        struct fake_call *c = &calls[count++];
        c->pts = f->pts;
        c->overlay = f->overlay != NULL;
        c->changed = f->overlay_changed;
        c->pointer = f->pointer != NULL;
        c->pointer_x = f->pointer_x;
        c->pointer_y = f->pointer_y;
        c->pointer_changed = f->pointer_changed;
        c->out = out;
        c->hold = f->overlay_hold;
        c->gui_nits = f->gui_nits;
        c->panes = f->glass ? f->glass_count : 0;
        c->pane_x = c->panes ? f->glass[0].x : 0;
        memcpy(c->dirty, f->overlay_dirty, sizeof(c->dirty));
        if (f->overlay) memcpy(c->probe, f->overlay + (size_t)probe_y * f->overlay_stride + (size_t)probe_x * 4, 4);
    }
    if ((int)f->pts == refuse_pts) { *error = "refused on purpose"; return -1; }
    return 0;
}

/* Test hooks. */
int fake_engine_count(void) { return count; }
const struct fake_call *fake_engine_call(int i) { return &calls[i]; }
void fake_engine_reset(int x, int y, int refuse) { count = 0; probe_x = x; probe_y = y; refuse_pts = refuse; }
