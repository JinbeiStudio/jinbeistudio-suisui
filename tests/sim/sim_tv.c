/* SPDX-License-Identifier: GPL-2.0-or-later */
/* The TV's end of the HDMI Dolby Vision tunnel: 12-bit luma and chroma from 8-bit RGB, metadata packets in the chroma's
 * low bits (three copies each, CRC-32/MPEG-2), as research/probes/checktunnel.py checked on frames an LG C4 accepted. */
#include "sim.h"

enum { W = 3840, PACKET_BITS = 1024, COPIES = 3, MAX_PACKETS = 5 };

static uint32_t crc32_mpeg(const uint8_t *p, int n)
{
    uint32_t c = 0xffffffff;
    while (n--) {
        c ^= (uint32_t)*p++ << 24;
        for (int i = 0; i < 8; i++) c = c & 0x80000000 ? (c << 1) ^ 0x04c11db7 : c << 1;
    }
    return c;
}

bool sim_tv_decode(const uint8_t *px, size_t stride, struct sim_tv_frame *out)
{
    *out = (struct sim_tv_frame){0};
    for (int p = 0; p < MAX_PACKETS; p++) {
        uint8_t good[PACKET_BITS / 8];
        int ok = 0;
        for (int k = 0; k < COPIES; k++) {
            uint8_t pk[PACKET_BITS / 8] = {0};
            for (int b = 0; b < PACKET_BITS; b++) {
                int i = (p * COPIES + k) * PACKET_BITS + b;
                const uint8_t *q = px + (size_t)(i / W) * stride + (size_t)(i % W) * 4;
                unsigned y = (unsigned)q[1] << 4 | (q[0] & 15), c = (unsigned)q[2] << 4 | q[0] >> 4;
                unsigned bit = (c & 1) ^ (unsigned)__builtin_parity((c >> 1) ^ y);
                pk[b / 8] |= (uint8_t)(bit << (7 - b % 8));
            }
            if (crc32_mpeg(pk, sizeof(pk))) { out->bad++; continue; }
            if (!ok++) for (size_t i = 0; i < sizeof(pk); i++) good[i] = pk[i];
        }
        if (!ok) { out->bad -= COPIES; break; }              // no packet here: the picture's own noise
        if (!p) out->metadata = (size_t)good[3] << 8 | good[4];
        out->packets++;
        if (good[0] >> 6 == 0 || good[0] >> 6 == 3) break;   // a single packet, or the last of several
    }
    return out->packets > 0 && !out->bad && out->metadata;
}
