#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# End to end: picture subtitles reach the picture at their own levels. An HDR disc's hold PQ levels (white 141, shadow
# 58); SDR ones paired with an HDR film (white 235) go up to the interface's white. Usage: mpv_image_subs.sh <mpv> <clip>.
set -uo pipefail
mpv=$1 clip=$2
[[ -x $mpv ]] || { echo "mpv not built (players/mpv/build.sh)"; exit 77; }
[[ -f $clip ]] || { echo "no clip at $clip"; exit 77; }
dir=$(mktemp -d)
trap 'rm -rf $dir' EXIT
python3 - $dir <<'PY'
import struct, sys
def seg(t, kind, d): return b'PG' + struct.pack('>IIBH', t, 0, kind, len(d)) + d
def sup(levels):  # two plain blocks, 200x100 each, side by side on a 1920x1080 screen
    w, h, x, y = 400, 100, 760, 500
    rle = (b''.join(bytes([0, 0xC0, 200, i + 1]) for i in range(2)) + b'\0\0') * h
    out = seg(0, 0x16, struct.pack('>HHBHBBBBHBBHH', 1920, 1080, 0x10, 1, 0x80, 0, 0, 1, 0, 0, 0, x, y))
    out += seg(0, 0x17, struct.pack('>BBHHHH', 1, 0, x, y, w, h))
    out += seg(0, 0x14, bytes([0, 0]) + b''.join(bytes([i + 1, v, 128, 128, 255]) for i, v in enumerate(levels)))
    out += seg(0, 0x15, struct.pack('>HBB', 0, 0, 0xC0) + (len(rle) + 4).to_bytes(3, 'big') + struct.pack('>HH', w, h) + rle)
    return out + seg(0, 0x80, b'')
for name, levels in ('hdr', (141, 58)), ('sdr', (235, 58)):
    open(f'{sys.argv[1]}/{name}.sup', 'wb').write(sup(levels))
PY
for n in hdr sdr; do
  $mpv --no-config --vo=dvtunnel --dvtunnel-headless --dvtunnel-dump=$dir/$n.raw --hwdec=no --ao=null --length=0.5 \
    --sub-file=$dir/$n.sup --sid=1 $clip >/dev/null 2>&1 &
done
wait
python3 - $dir <<'PY'
import sys
def pq(nits):
    y = (nits / 10000) ** (2610 / 16384)
    return ((3424 / 4096 + 2413 / 128 * y) / (1 + 2392 / 128 * y)) ** (2523 / 32)
def level(name, x):  # the tunnel's brightness, 12 bits from 256 to 3760
    f = open(f'{sys.argv[1]}/{name}.raw', 'rb'); f.seek((1100 * 3840 + x) * 4); p = f.read(4)
    return (((p[1] << 4) | (p[0] & 15)) - 256) / 3504
white, shadow = (141 - 16) / 219, (58 - 16) / 219
want = {('hdr', 1720): white, ('hdr', 2120): shadow, ('sdr', 1720): pq(203)}
got = {k: level(*k) for k in want}
for k in want: print(f'{k[0]} block at {k[1]}: PQ {got[k]:.3f}, expected {want[k]:.3f}')
sys.exit(any(abs(got[k] - want[k]) > 0.02 for k in want))
PY
