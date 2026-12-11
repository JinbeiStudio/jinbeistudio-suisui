# Compares the Mac's Dolby Vision rebuilds (CB1 exact, libplacebo) with a fel12bit reference picture (djnice/fel12bit,
# CC BY 4.0): every pixel of luma, and chroma at its 4:2:0 sites, in 12-bit codes, overall and per test band.
# Usage: python3 check-fel12bit.py <dump prefix> <reference yuv420p12le raw>
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'pydeps'))
import numpy as np

prefix, refpath = sys.argv[1], sys.argv[2]
W, H = 3840, 2160
ref = np.fromfile(refpath, '<u2')
rY = ref[:W * H].reshape(H, W).astype(np.float64)
rU = ref[W * H:W * H * 5 // 4].reshape(H // 2, W // 2).astype(np.float64)
rV = ref[W * H * 5 // 4:].reshape(H // 2, W // 2).astype(np.float64)
BANDS = [('A ramp 1600-1659', slice(0, 540), slice(0, W)), ('B "12 bit" squares', slice(540, 1080), slice(0, W)),
         ('C EL blocks', slice(1080, 1620), slice(0, W)), ('D left dark ramp', slice(1620, 2160), slice(0, 1920)),
         ('D right 2000-4000 nits', slice(1620, 2160), slice(1920, W))]

for name, ext in (('CB1 exact', 'cb1'), ('libplacebo (mpv today)', 'lp')):
    p = Path(f'{prefix}.{ext}')
    if not p.exists(): print(f'{name}: no output'); continue
    img = np.fromfile(p, np.float32).reshape(H, W, 4).astype(np.float64)
    for scale in (4095.0,):
        y = img[..., 0] * scale
        d = y - rY
        print(f'\n{name}: luma, every pixel: mean |diff| {np.abs(d).mean():.3f} codes, max {np.abs(d).max():.1f}, '
              f'exact {np.mean(np.round(d) == 0) * 100:.2f}%')
        for bname, rs, cs in BANDS:
            db = d[rs, cs]
            print(f'   {bname:<24} mean |diff| {np.abs(db).mean():6.3f}  max {np.abs(db).max():6.1f}  '
                  f'exact {np.mean(np.round(db) == 0) * 100:6.2f}%  bias {db.mean():+.3f}')
        # Chroma at the 4:2:0 sites: even columns (co-sited), the average of the two output rows of each site.
        for ci, (rc, label) in enumerate(((rU, 'chroma Cb'), (rV, 'chroma Cr')), start=1):
            c = img[0::2, 0::2, ci] * scale * 0.5 + img[1::2, 0::2, ci] * scale * 0.5
            dc = c - rc
            print(f'   {label:<24} mean |diff| {np.abs(dc).mean():6.3f}  max {np.abs(dc).max():6.1f}  '
                  f'exact {np.mean(np.round(dc) == 0) * 100:6.2f}%')
