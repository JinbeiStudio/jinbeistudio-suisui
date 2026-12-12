/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Which of the TV's modes to switch to for a video, as Kodi's "adjust refresh rate" and its HDR switching do: only
 * modes the TV offers, its current resolution kept. Plain C, so it is tested without a TV. */
#ifndef SUISUI_MODE_PICK_H
#define SUISUI_MODE_PICK_H
#include <math.h>
#include <string.h>

enum { SUISUI_RANGE_KEEP = -1, SUISUI_RANGE_SDR = 0, SUISUI_RANGE_HDR = 1, SUISUI_RANGE_DV = 2, SUISUI_RANGE_LLDV = 3 };

struct suisui_mode {
    const char *color;              /* macOS's colour mode name: "RGBFullRange", "HDR10_RGBFullRange", "DolbyVision"... */
    int width;
    double rate;
    int depth;
};

/* By family rather than exact name: TVs differ in chroma and range variants (RGB, 4:2:2, limited...). */
static inline int suisui_range_of(const char *color)
{
    if (!color) return SUISUI_RANGE_SDR;
    if (strstr(color, "DolbyVisionLowLatency")) return SUISUI_RANGE_LLDV;
    if (strstr(color, "DolbyVision")) return SUISUI_RANGE_DV;
    if (strstr(color, "HDR") || strstr(color, "HLG")) return SUISUI_RANGE_HDR;
    return SUISUI_RANGE_SDR;
}

/* The mode for a video of that range (SUISUI_RANGE_KEEP: the current one) at fps (<= 0: keep the rate), or -1 when
 * the TV has none. strict: the range is required (Dolby Vision); otherwise a TV without it still gets the rate, as
 * Kodi matches the refresh rate of HDR videos on an SDR TV. The rate: the video's own, else its smallest multiple
 * (25 -> 50 Hz), else the current rate, else 60 Hz. Ties keep the current colour variant, then the deepest colour. */
static inline int suisui_mode_pick(const struct suisui_mode *m, int n, int current, int want, double fps, int strict)
{
    if (current < 0 || current >= n) return -1;
    const struct suisui_mode *cur = &m[current];
    int family = want == SUISUI_RANGE_KEEP ? suisui_range_of(cur->color) : want;
    int any = 0;
    for (int i = 0; i < n; i++) any |= m[i].width == cur->width && suisui_range_of(m[i].color) == family;
    if (!any) {
        if (strict) return -1;
        family = suisui_range_of(cur->color);
    }
    int best = -1;
    double best_score = 1e18;
    for (int i = 0; i < n; i++) {
        if (m[i].width != cur->width || suisui_range_of(m[i].color) != family) continue;
        double score = 1e6;
        for (int k = 1; k <= 5 && fps > 1; k++)
            if (fabs(m[i].rate - fps * k) < 0.02) { score = k; break; }
        if (score == 1e6 && fabs(m[i].rate - cur->rate) < 0.01) score = 50;
        else if (score == 1e6 && fabs(m[i].rate - 60) < 0.01) score = 100;
        if (m[i].color && cur->color && !strcmp(m[i].color, cur->color)) score -= 0.5;
        score -= m[i].depth / 100.0;
        if (score < best_score) { best = i; best_score = score; }
    }
    return best;
}

#endif
