/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Suisui engine interface: one decoded Dolby Vision frame in, one 3840x2160 BGRA tunnel frame out.
 * Plain C types only, so a player loads an engine with dlopen and never shares its FFmpeg/libplacebo. */
#ifndef SUISUI_ENGINE_H
#define SUISUI_ENGINE_H
#include <stddef.h>
#include <stdint.h>
#include "suisui_common.h"

#define SUISUI_ENGINE_API 8

struct suisui_frame {
    int w, h;                       /* picture size; w must be 3840, h <= 2160 */
    int p010;                       /* 1: y + interleaved uv (P010, 10 bits in the top); 0: planar yuv420p10 */
    const uint8_t *y, *u, *v, *uv;
    size_t y_stride, c_stride;
    const void *dovi;               /* FFmpeg AVDOVIMetadata of this frame, as decoded; see also rpu */
    size_t dovi_size;
    double pts;
    /* Base layer signal (zero = PQ, BT.2020, limited range): profiles 8.2 (SDR) and 8.4 (HLG) differ. */
    int transfer;                   /* SUISUI_TRANSFER_* */
    int primaries;                  /* SUISUI_PRIMARIES_* */
    int full_range;
    /* Optional interface drawn over the film (subtitles, player controls): BGRA bytes, premultiplied alpha, same
     * size as the tunnel (3840x2160). The engine blends it in the film's own code space, so it keeps its colour
     * after the TV's Dolby processing, and sends a full-frame L5 while it is shown. NULL = nothing to draw. */
    const uint8_t *overlay;
    size_t overlay_stride;
    int overlay_changed;            /* 1 when its pixels differ from the previous frame's overlay */
    /* Profile 7: this frame's enhancement layer, decoded (planar 10-bit 4:2:0, usually half size). NULL = none. */
    const uint8_t *el_y, *el_u, *el_v;
    size_t el_y_stride, el_c_stride;
    int el_w, el_h;
    /* With overlay_changed: the part (x0, y0, x1, y1) that differs from the previous overlay, so only that part is
     * uploaded. All zero = the whole overlay. */
    int overlay_dirty[4];
    /* Profile 7 from a hardware decoder: the enhancement layer as P010 (el_y + interleaved el_uv, el_c_stride). */
    int el_p010;
    const uint8_t *el_uv;
    /* Where chroma samples sit, as FFmpeg's AVChromaLocation (0 unknown = left, 1 left, 3 top-left, …). */
    int chroma_location;
    /* 1 while a subtitle track is on: the full-frame active area stays even between subtitle lines (as Kodi and
     * CoreELEC), so the TV doesn't re-adjust at each one. */
    int overlay_hold;
    /* White level of the overlay in nits; 0 = 203 (BT.2408 graphics white). */
    double gui_nits;
    /* A pointer drawn over everything, its top-left corner at (pointer_x, pointer_y) in the tunnel raster: premultiplied
     * BGRA, pointer_w x pointer_h, pointer_stride bytes per row; uploaded when pointer_changed. Small, and kept apart
     * from the overlay, so it follows the mouse without the overlay being rebuilt (as Kodi draws its own pointer into
     * its interface at each frame). NULL = none. */
    const uint8_t *pointer;
    size_t pointer_stride;
    int pointer_w, pointer_h, pointer_x, pointer_y, pointer_changed;
    /* This frame's raw RPU, as FFmpeg's AV_FRAME_DATA_DOVI_RPU_BUFFER (HEVC). The engine parses it itself when dovi is
     * NULL or comes from an FFmpeg with another layout, so the player can use any FFmpeg. NULL = dovi only. */
    const uint8_t *rpu;
    size_t rpu_size;
    /* The overlay's panes of glass (at most SUISUI_MAX_GLASS); ignored without an overlay. */
    const struct suisui_glass *glass;
    int glass_count;
};

enum { SUISUI_TRANSFER_PQ = 0, SUISUI_TRANSFER_HLG = 1, SUISUI_TRANSFER_SDR = 2 };
enum { SUISUI_PRIMARIES_BT2020 = 0, SUISUI_PRIMARIES_BT709 = 1 };

struct suisui_engine;
/* Returns NULL on failure; *error (optional) gets a static message. */
typedef struct suisui_engine *(*suisui_create_fn)(const char **error);
/* Packs into out (3840x2160, 4 bytes per pixel, out_stride bytes per row). 0 = ok, <0 = refused (see error). */
typedef int (*suisui_pack_fn)(struct suisui_engine *, const struct suisui_frame *, uint8_t *out, size_t out_stride,
                             const char **error);
typedef void (*suisui_destroy_fn)(struct suisui_engine *);

#endif
