/* SPDX-License-Identifier: GPL-2.0-or-later */
// CB1's player-led (LLDV) render on the Mac: CB1's exact Dolby Vision rebuild (cb1_master_reconstruct) with CB1's
// own player-led hook, extracted verbatim at build time. Mirrors render_player_led() in CB1's dvbridge_render.c
// without its Linux-only parts: no GUI overlay, no L5 letterbox mask, no CMv4.0 append options (CB1's defaults).
#include "../gen/cb1_player_led_extract.c"
#include "cb1_master_reference.h"
#include <libavutil/dovi_meta.h>

enum cb1_master_status cb1_mac_render_player_led(pl_renderer renderer, const struct dvbridge_policy *policy,
    const struct pl_frame *source, const void *metadata, size_t bytes, double pts, pl_tex target,
    pl_shader_obj *state, struct cb1_hdr10_expert_plan *plan_out)
{
    struct player_led_render render = {.state = state};
    if (!cb1_player_led_prepare(&render.plan, &render.cm4, policy, metadata, bytes, false))
        return CB1_MASTER_INVALID;
    render.depth = av_dovi_get_header(metadata)->vdr_bit_depth;
    const struct pl_hook hook = {.stages = PL_HOOK_OUTPUT, .input = PL_HOOK_SIG_COLOR,
        .priv = &render, .hook = player_led_map, .signature = 0x4342314d4c4c44ull};
    enum cb1_master_status status = cb1_master_reconstruct(renderer, source, metadata, bytes, pts, pts,
                                                           target, &hook, NULL, NULL);
    if (status != CB1_MASTER_READY) return status;
    if (plan_out) *plan_out = render.plan;
    return render.rendered ? CB1_MASTER_READY : CB1_MASTER_FAILED;
}
