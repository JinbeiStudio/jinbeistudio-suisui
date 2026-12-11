# Packs a colour chart (grey ramp, primaries and secondaries, in BT.2020 PQ) into a 3840x2160 Dolby Vision tunnel
# frame (8-bit BGRA carrying 12-bit IPT-PQ-c2 4:2:2, the layout untunnel.m reads), for dvscan's bit-exact test.
# Usage: python3 mkchart.py <out.bgra>   Check it with: untunnel <out.bgra> <out.png>
import sys

W, H = 3840, 2160
def pq(nits):  # linear nits -> PQ code 0..1
    m1, m2, c1, c2, c3 = 0.1593017578125, 78.84375, 0.8359375, 18.8515625, 18.6875
    y = (max(nits, 0) / 10000) ** m1
    return ((c1 + c2 * y) / (1 + c3 * y)) ** m2
def inv3(m):
    a, b, c = m[0]; d, e, f = m[1]; g, h, i = m[2]
    det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
    return [[(e * i - f * h) / det, (c * h - b * i) / det, (b * f - c * e) / det],
            [(f * g - d * i) / det, (a * i - c * g) / det, (c * d - a * f) / det],
            [(d * h - e * g) / det, (b * g - a * h) / det, (a * e - b * d) / det]]
def mul(m, v): return [sum(m[r][k] * v[k] for k in range(3)) for r in range(3)]
# The inverses of untunnel.m's matrices, so the chart unpacks to exactly what we asked for.
LMS_TO_RGB = [[3.06441879, -2.16597676, 0.10155818], [-0.65612108, 1.78554118, -0.12943749], [0.01736321, -0.04725154, 1.03004253]]
IPT_TO_LMSP = [[1, 0.0975, 0.2052], [1, -0.1139, 0.1332], [1, 0.0326, -0.6769]]
RGB_TO_LMS, LMSP_TO_IPT = inv3(LMS_TO_RGB), inv3(IPT_TO_LMSP)

def codes(rgb_nits):
    lms = mul(RGB_TO_LMS, rgb_nits)
    i, p, t = mul(LMSP_TO_IPT, [pq(v) for v in lms])
    clamp = lambda v: max(0, min(4095, round(v)))
    return clamp(i * 4095), clamp(p * 4095 + 2048), clamp(t * 4095 + 2048)

def pair(rgb):  # two pixels: even carries I + P, odd carries I + T (B, G, R, A byte order)
    i, p, t = codes(rgb)
    even = bytes([((p & 15) << 4) | (i & 15), i >> 4, p >> 4, 255])
    odd = bytes([((t & 15) << 4) | (i & 15), i >> 4, t >> 4, 255])
    return even + odd

N = 100  # nits of "white" for the colour patches
rows = [
    [(v, v, v) for v in (0, 1, 5, 20, 50, 100, 200, 400)],                       # grey ramp
    [(N, 0, 0), (0, N, 0), (0, 0, N), (0, N, N), (N, 0, N), (N, N, 0), (N, N, N), (0, 0, 0)],  # primaries, secondaries
    [(v, 0, 0) for v in (5, 20, 50, 100, 200, 300, 400, 600)],                   # red ramp
]
band = H // len(rows)
out = bytearray()
for r, patches in enumerate(rows):
    w = W // len(patches)
    line = b''.join(pair(c) * (w // 2) for c in patches)
    out += line * (band if r < len(rows) - 1 else H - band * (len(rows) - 1))
open(sys.argv[1], 'wb').write(out)
print(len(out), 'bytes; grey 100 nits codes', codes((100, 100, 100)))
