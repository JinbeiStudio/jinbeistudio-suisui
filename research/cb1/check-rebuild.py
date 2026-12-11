# Checks the Mac's two Dolby Vision rebuilds (CB1 exact, libplacebo's own) against CB1's independent ETSI reference
# (CB1/tests/reference/dovi_master_reference.py, run unchanged), on sampled pixels of a frame dumped by dump-rebuild.
# Luma is compared on its own grid; chroma at its rows after the reference's 4:2:0 rebuild and Annex B upsampling.
# Usage: python3 check-rebuild.py <prefix> [samples]
import json, random, sys
from pathlib import Path
HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE / 'pydeps')); sys.path.insert(0, str(HERE / 'CB1/tests/reference'))
import numpy as np
import dovi_master_reference as ref

prefix = sys.argv[1]; n = int(sys.argv[2]) if len(sys.argv) > 2 else 3000
data = json.load(open(prefix + '.json'))
cb1 = np.fromfile(prefix + '.cb1', np.float32)
H = len(np.fromfile(prefix + '.y', '<u2')) // 3840 if cb1.size == 3840 * 2160 * 4 else None
W = 3840; H = cb1.size // (W * 4)
Y = np.fromfile(prefix + '.y', '<u2').reshape(H, W).tolist()
U = np.fromfile(prefix + '.u', '<u2').reshape(H // 2, W // 2).tolist()
V = np.fromfile(prefix + '.v', '<u2').reshape(H // 2, W // 2).tolist()
cb1 = cb1.reshape(H, W, 4); lp = np.fromfile(prefix + '.lp', np.float32).reshape(H, W, 4)
depth = data['output_depth']; top = (1 << depth) - 1

def rebuilt_chroma(c, xc, yc):  # the reference rebuild of chroma component c at a chroma site
    yc = min(max(yc, 0), H // 2 - 1)
    bl = [ref.reduce_mmr_luma(Y, xc, yc), U[yc][xc], V[yc][xc]]
    return ref.reconstruct(ref.reshape_component(data, c, bl), 0, depth)

def reference(c, x, y):
    if c == 0:
        return ref.reconstruct(ref.reshape_component(data, 0, [Y[y][x], U[y // 2][x // 2], V[y // 2][x // 2]]), 0, depth)
    # Left chroma: vertical Annex B 6-tap enlargement of the rebuilt column, horizontal samples on the even grid.
    xc, yc = x // 2, y // 2
    column = [[rebuilt_chroma(c, xc, r)] for r in range(yc - 4, yc + 5)]
    up = ref.resample_plane(column, 'bl-v')
    return up[y - 2 * (yc - 4)][0]

random.seed(1)
pts = [(random.randrange(16, W - 16) & ~1, random.randrange(16, H - 16)) for _ in range(n)]
for name, img in (('CB1 exact', cb1), ('libplacebo (mpv today)', lp)):
    for c, label in ((0, 'luma'), (1, 'chroma 1'), (2, 'chroma 2')):
        r = np.array([reference(c, x, y) for x, y in pts], float)
        best = None
        for scale in (top, 1 << depth):  # storage convention: code/(2^D-1) or code/2^D
            m = np.array([img[y, x, c] * scale for x, y in pts])
            d = np.abs(m - r)
            if best is None or d.mean() < best[0]: best = (d.mean(), d.max(), (np.round(d) == 0).mean() * 100, scale)
        print(f'{name:<24} {label:<9} mean diff {best[0]:7.3f} codes, max {best[1]:7.1f}, exact {best[2]:5.1f}% '
              f'(of {n} samples, /{best[3]})')
