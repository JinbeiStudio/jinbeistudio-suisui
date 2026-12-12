/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Match content's mode choice (core/mode_pick.h) on TVs built in memory: an LG-like one with every range and rate, an
 * SDR-only TV, a TV that only does 60 Hz, and one whose colour modes have other names. */
#include <assert.h>
#include <stdio.h>
#include "mode_pick.h"

#define N(a) ((int)(sizeof(a) / sizeof(*(a))))

static const struct suisui_mode lg[] = {
    {"RGBFullRange", 3840, 120, 8},          {"RGBFullRange", 3840, 60, 8},  {"RGBFullRange", 3840, 50, 8},
    {"RGBFullRange", 3840, 24, 8},           {"RGBFullRange", 3840, 23.976, 8}, {"RGBFullRange", 3840, 25, 8},
    {"HDR10_RGBFullRange", 3840, 120, 12},   {"HDR10_RGBFullRange", 3840, 60, 10}, {"HDR10_RGBFullRange", 3840, 60, 12},
    {"HDR10_RGBFullRange", 3840, 50, 12},    {"HDR10_RGBFullRange", 3840, 24, 12}, {"HDR10_RGBFullRange", 3840, 23.976, 12},
    {"DolbyVision", 3840, 24, 12},           {"DolbyVision", 3840, 60, 12},  {"DolbyVisionLowLatency", 3840, 24, 12},
    {"RGBFullRange", 1920, 24, 8},
};

static void test_families(void)
{
    assert(suisui_range_of("RGBFullRange") == SUISUI_RANGE_SDR);
    assert(suisui_range_of("YCbCr422LimitedRange") == SUISUI_RANGE_SDR);
    assert(suisui_range_of("HDR10_YCbCr420") == SUISUI_RANGE_HDR);
    assert(suisui_range_of("DolbyVision") == SUISUI_RANGE_DV);
    assert(suisui_range_of("DolbyVisionLowLatency") == SUISUI_RANGE_LLDV);
    assert(suisui_range_of(NULL) == SUISUI_RANGE_SDR);
}

static void test_lg(void)
{
    int cur = 6;                                                  /* the desktop: HDR10 at 120 Hz */
    assert(suisui_mode_pick(lg, N(lg), cur, SUISUI_RANGE_HDR, 23.976, 0) == 11);   /* exact rate, 4K kept */
    assert(suisui_mode_pick(lg, N(lg), cur, SUISUI_RANGE_SDR, 24, 0) == 3);
    assert(suisui_mode_pick(lg, N(lg), cur, SUISUI_RANGE_HDR, 25, 0) == 9);        /* no 25 in HDR10: 50 Hz */
    assert(suisui_mode_pick(lg, N(lg), cur, SUISUI_RANGE_SDR, 25, 0) == 5);        /* SDR has 25 */
    assert(suisui_mode_pick(lg, N(lg), cur, SUISUI_RANGE_HDR, 59.94, 0) == 6);     /* no 59.94: current 120 Hz kept */
    assert(suisui_mode_pick(lg, N(lg), cur, SUISUI_RANGE_HDR, 60, 0) == 8);        /* the deepest colour at 60 */
    assert(suisui_mode_pick(lg, N(lg), cur, SUISUI_RANGE_HDR, 0, 0) == 6);         /* rate unknown: kept */
    assert(suisui_mode_pick(lg, N(lg), cur, SUISUI_RANGE_KEEP, 24, 0) == 10);      /* rate only: HDR10 stays */
    assert(suisui_mode_pick(lg, N(lg), cur, SUISUI_RANGE_DV, 24, 1) == 12);
    assert(suisui_mode_pick(lg, N(lg), cur, SUISUI_RANGE_LLDV, 24, 1) == 14);
    assert(suisui_mode_pick(lg, N(lg), 15, SUISUI_RANGE_SDR, 24, 0) == 15);        /* a 1080p desktop stays 1080p */
}

static void test_sdr_only_tv(void)
{
    static const struct suisui_mode tv[] = {{"RGBFullRange", 1920, 60, 8}, {"RGBFullRange", 1920, 50, 8},
                                            {"RGBFullRange", 1920, 24, 8}};
    assert(suisui_mode_pick(tv, N(tv), 0, SUISUI_RANGE_HDR, 24, 0) == 2);          /* no HDR10: the rate still */
    assert(suisui_mode_pick(tv, N(tv), 0, SUISUI_RANGE_HDR, 25, 0) == 1);
    assert(suisui_mode_pick(tv, N(tv), 0, SUISUI_RANGE_DV, 24, 1) == -1);          /* Dolby Vision required */
    assert(suisui_mode_pick(tv, N(tv), 0, SUISUI_RANGE_LLDV, 24, 1) == -1);
}

static void test_60_hz_only_tv(void)
{
    static const struct suisui_mode tv[] = {{"RGBFullRange", 3840, 60, 8}, {"HDR10_RGBFullRange", 3840, 60, 10},
                                            {"RGBFullRange", 3840, 30, 8}};
    assert(suisui_mode_pick(tv, N(tv), 0, SUISUI_RANGE_HDR, 24, 0) == 1);          /* HDR10, 60 Hz kept */
    assert(suisui_mode_pick(tv, N(tv), 1, SUISUI_RANGE_SDR, 30, 0) == 2);          /* exact 30 */
    assert(suisui_mode_pick(tv, N(tv), 1, SUISUI_RANGE_SDR, 23.976, 0) == 0);      /* none: current 60 */
}

static void test_other_names(void)
{
    static const struct suisui_mode tv[] = {{"YCbCr422LimitedRange", 3840, 60, 10}, {"YCbCr422LimitedRange", 3840, 24, 10},
                                            {"HDR10_YCbCr422LimitedRange", 3840, 24, 10}, {"RGBLimitedRange", 3840, 24, 8},
                                            {"HDR10_YCbCr420", 3840, 24, 12}};
    assert(suisui_mode_pick(tv, N(tv), 0, SUISUI_RANGE_SDR, 24, 0) == 1);          /* the current colour variant */
    assert(suisui_mode_pick(tv, N(tv), 0, SUISUI_RANGE_HDR, 24, 0) == 4);          /* deepest HDR at 24 */
    assert(suisui_mode_pick(tv, N(tv), -1, SUISUI_RANGE_SDR, 24, 0) == -1);        /* no current mode: nothing */
    assert(suisui_mode_pick(tv, 0, 0, SUISUI_RANGE_SDR, 24, 0) == -1);
}

int main(void)
{
    test_families();
    test_lg();
    test_sdr_only_tv();
    test_60_hz_only_tv();
    test_other_names();
    puts("mode choice: exact rate, multiple, current or 60 Hz; range families; any TV");
    return 0;
}
