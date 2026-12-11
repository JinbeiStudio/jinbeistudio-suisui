/* SPDX-License-Identifier: GPL-2.0-or-later */
/* The TV's low-latency Dolby Vision target from its EDID: the LG C4's (PQ 3095, 1037 nits), an older block without a
 * target, a TV without Dolby Vision, and broken EDIDs that must not be misread. */
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include "edid_dv.h"

static uint8_t edid[256];

// A base block, then a CTA-861 extension holding the given data blocks.
static void make(const uint8_t *blocks, size_t n)
{
    memset(edid, 0, sizeof(edid));
    edid[126] = 1;
    uint8_t *x = edid + 128;
    x[0] = 0x02; x[1] = 0x03; x[2] = (uint8_t)(4 + n);
    memcpy(x + 4, blocks, n);
}

int main(void)
{
    // Version 2 block as the LG C4 sends it: max PQ 2055 + 65 x 16 = 3095, min PQ 20 x 0.
    const uint8_t lg[] = {0xEB, 0x01, 0x46, 0xD0, 0x00, 0x40 | 0x08, 0x00, (16 << 3) | 0x02, 0x00, 0x00, 0x00, 0x00};
    make(lg, sizeof(lg));
    struct suisui_edid_dv r = suisui_edid_dolby(edid, sizeof(edid));
    assert(r.found && r.version == 2 && r.has_target && r.max_pq == 3095 && r.min_pq == 0);
    assert(fabs(suisui_pq_nits(r.max_pq) - 1037.1) < 0.1);
    // Found after another data block (an audio block) too.
    uint8_t two[3 + sizeof(lg)] = {0x22, 0x09, 0x07};
    memcpy(two + 3, lg, sizeof(lg));
    make(two, sizeof(two));
    assert(suisui_edid_dolby(edid, sizeof(edid)).max_pq == 3095);
    // Version 1: Dolby Vision, but no target this reader knows.
    uint8_t v1[sizeof(lg)];
    memcpy(v1, lg, sizeof(lg)); v1[5] = 0x20;
    make(v1, sizeof(v1));
    r = suisui_edid_dolby(edid, sizeof(edid));
    assert(r.found && r.version == 1 && !r.has_target);
    // Another vendor's video block (HDR10+, OUI 90-84-8B): no Dolby Vision.
    const uint8_t hdr10p[] = {0xE5, 0x01, 0x8B, 0x84, 0x90, 0x01};
    make(hdr10p, sizeof(hdr10p));
    assert(!suisui_edid_dolby(edid, sizeof(edid)).found);
    // A block claiming more bytes than the extension holds: ignored, nothing read past it.
    make(lg, sizeof(lg));
    edid[128 + 2] = 10;
    assert(!suisui_edid_dolby(edid, sizeof(edid)).found);
    // A Dolby block too short for a version 2 target.
    const uint8_t short2[] = {0xE6, 0x01, 0x46, 0xD0, 0x00, 0x40, 0x00};
    make(short2, sizeof(short2));
    r = suisui_edid_dolby(edid, sizeof(edid));
    assert(r.found && r.version == 2 && !r.has_target);
    // No extension, too short, or nothing at all.
    assert(!suisui_edid_dolby(edid, 128).found);
    assert(!suisui_edid_dolby(edid, 100).found);
    assert(!suisui_edid_dolby(NULL, 0).found);
    puts("EDID Dolby Vision target: LG C4 1037 nits, older block, other vendor, broken blocks");
    return 0;
}
