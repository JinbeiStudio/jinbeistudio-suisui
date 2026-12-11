/* SPDX-License-Identifier: GPL-2.0-or-later */
// What CB1's extracted player-led hook needs outside its GLES renderer. The Mac renders without CB1's GUI overlay,
// so that path is a stub that is never taken (render->gui stays NULL).
#ifndef CB1_PLAYER_LED_MAC_H
#define CB1_PLAYER_LED_MAC_H
#include <math.h>
#include <string.h>
#include <libplacebo/renderer.h>
#include <libplacebo/shaders/colorspace.h>
#include <libplacebo/shaders/custom.h>
#include "cb1_hdr10_expert.h"

struct dvbridge_native_overlay;
struct player_led_render;
static inline bool player_led_gui(pl_shader sh, const struct player_led_render *render)
{
    (void)sh; (void)render;
    return false;
}
bool dvbridge_creative_cm4_shader(pl_shader sh, const struct dvbridge_cm4_coefficients *c);
#endif
