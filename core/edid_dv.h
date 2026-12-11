/* SPDX-License-Identifier: GPL-2.0-or-later */
/* The low-latency Dolby Vision target a TV declares in its EDID: the Dolby vendor-specific video data block (OUI
 * 00-D0-46) of a CTA-861 extension. Version 2 blocks (what current TVs send) carry the target as PQ codes; older
 * versions are reported as found but without a target. Kept apart from macOS so it can be tested. */
#pragma once
#include <math.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct suisui_edid_dv {
    bool found;        // the TV has a Dolby Vision block
    int version;       // its version (0, 1 or 2)
    bool has_target;   // max_pq and min_pq are known (version 2)
    int max_pq, min_pq;  // 12-bit PQ codes
};

/* SMPTE ST 2084: 12-bit PQ code to cd/m². */
static inline double suisui_pq_nits(int code)
{
    const double m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875;
    double e = pow(code / 4095.0, 1 / m2);
    double num = e - c1 > 0 ? e - c1 : 0;
    return 10000 * pow(num / (c2 - c3 * e), 1 / m1);
}

static inline struct suisui_edid_dv suisui_edid_dolby(const uint8_t *edid, size_t size)
{
    struct suisui_edid_dv r = {0};
    if (!edid || size < 128)
        return r;
    for (size_t b = 128; b + 128 <= size; b += 128) {
        const uint8_t *x = edid + b;
        if (x[0] != 0x02)       // CTA-861 extension
            continue;
        size_t end = x[2] < 4 || x[2] > 127 ? 4 : x[2];   // data blocks sit between byte 4 and byte d
        for (size_t i = 4; i < end;) {
            int tag = x[i] >> 5, len = x[i] & 31;
            if (i + 1 + len > end)
                break;
            const uint8_t *p = x + i + 1;
            // Extended tag 1: vendor-specific video data block; OUI stored least significant byte first.
            if (tag == 7 && len >= 5 && p[0] == 0x01 && p[1] == 0x46 && p[2] == 0xD0 && p[3] == 0x00) {
                const uint8_t *d = p + 4;
                r.found = true;
                r.version = d[0] >> 5;
                if (r.version == 2 && len >= 4 + 7) {
                    r.has_target = true;
                    r.min_pq = 20 * (d[1] >> 3);
                    r.max_pq = 2055 + 65 * (d[2] >> 3);
                }
                return r;
            }
            i += 1 + len;
        }
    }
    return r;
}
