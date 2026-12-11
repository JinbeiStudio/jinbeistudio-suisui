# Offline test of a Mac low-latency Dolby Vision mapping against the LG's own player, with no TV: renders the
# reference frames with libplacebo (bin/render-frame), learns how the LG shows the Mac's pixels from today's
# renders and their real TV captures (BT.2390), checks that on a setting it wasn't fitted on (ST 2094-10), then
# predicts and scores the other mappings with score.sh's metric (mean absolute RGB difference).
# Usage: python3 offline-compare.py   (writes work/, predicted PNGs and a report)
import os, subprocess, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'pydeps'))
import numpy as np

HERE = Path(__file__).resolve().parents[1]
MEDIA = Path.home() / 'Movies/dv-test'
CAPS = MEDIA / 'comparisons/captures'
WORK = HERE / 'work'; WORK.mkdir(exist_ok=True)
FILMS = [  # file, times, Mac capture prefix, TV-player reference prefix
    ('sol/sol-P5-apple.mp4', [30, 90, 150], 'c-', 'tv-P5'),
    ('source.mkv', [15, 45, 55], 'c-L-', 'tv-L'),
    ('lake/lake-P8.1.mp4', [7, 33, 84], 'c-K-', 'tv-K'),
]
MODES = {'bt2390': 'bt2390', 'st10': 'st2094-10', 'cb1': 'cb1', 'cb1x': 'cb1exact'}
PEAK = '1037'
env = dict(os.environ, VK_ICD_FILENAMES=subprocess.run(['brew', '--prefix', 'molten-vk'], capture_output=True,
           text=True).stdout.strip() + '/etc/vulkan/icd.d/MoltenVK_icd.json')

def render(film, t, mode):
    out = WORK / f'{Path(film).stem}-{t}-{mode}.rgb48'
    if not out.exists():
        r = subprocess.run([str(HERE / 'bin/render-frame'), str(MEDIA / film), str(t), MODES[mode], PEAK, str(out)],
                           env=env, capture_output=True, text=True)
        if r.returncode:
            if mode == 'cb1x': return None  # CB1's exact path refuses some streams (synthetic tests)
            sys.exit(f'render failed {film} {t} {mode}: {r.stderr}')
        if r.stderr.strip(): print(f'  {Path(film).stem} {t}s {r.stderr.strip()}')
    a = np.fromfile(out, dtype='<u2').reshape(2160, 3840, 3).astype(np.float32) / 65535
    return a

def shrink(a, w, h):  # area average, exact integer factors
    H, W = a.shape[:2]
    return a.reshape(h, H // h, w, W // w, 3).mean(axis=(1, 3))

def capture(name, w, h):
    p = CAPS / f'{name}.png'
    if not p.exists(): return None
    raw = subprocess.run(['ffmpeg', '-v', 'error', '-i', str(p), '-vf', f'scale={w}:{h}:flags=area',
                          '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-'], capture_output=True).stdout
    return np.frombuffer(raw, np.uint8).reshape(h, w, 3).astype(np.float32)

# 1. The LG's response to the Mac's pixels, per channel, from today's setting (BT.2390) and its real captures.
BINS = 256
xs, ys = [], []
for film, times, cap, _ in FILMS:
    for t in times:
        c = capture(f'{cap}bt2390-{t}', 240, 135)
        if c is None: continue
        xs.append(shrink(render(film, t, 'bt2390'), 240, 135)); ys.append(c)
X, Y = np.concatenate([x.reshape(-1, 3) for x in xs]), np.concatenate([y.reshape(-1, 3) for y in ys])
curve = np.zeros((3, BINS))
for ch in range(3):
    idx = np.clip((X[:, ch] * (BINS - 1)).round().astype(int), 0, BINS - 1)
    med = np.full(BINS, np.nan)
    for b in range(BINS):
        v = Y[idx == b, ch]
        if v.size: med[b] = np.median(v)
    known = ~np.isnan(med)
    med = np.interp(np.arange(BINS), np.flatnonzero(known), med[known])
    curve[ch] = np.maximum.accumulate(med)  # the TV's response only rises with the signal

def predict(a):
    out = np.empty_like(a)
    for ch in range(3):
        out[..., ch] = np.interp(a[..., ch] * (BINS - 1), np.arange(BINS), curve[ch])
    return out

def score(a, b): return float(np.abs(a - b).mean())

# 2. Check the prediction on a setting it was not fitted on, then 3. score each mapping against the LG's player.
print(f'response fitted on {len(xs)} BT.2390 frames ({X.shape[0]} samples)\n')
rows = []
for film, times, cap, ref in FILMS:
    for t in times:
        tv = capture(f'{ref}-{t}', 240, 135)
        if tv is None: continue
        row = {'frame': f'{Path(film).stem} {t}s'}
        real = capture(f'{cap}bt2390-{t}', 240, 135)
        row['today real'] = score(real, tv) if real is not None else None
        row['today predicted'] = score(predict(shrink(render(film, t, 'bt2390'), 240, 135)), tv)
        st_real = capture(f'{cap}st10-{t}', 240, 135)
        st_pred = predict(shrink(render(film, t, 'st10'), 240, 135))
        row['st10 real'] = score(st_real, tv) if st_real is not None else None
        row['st10 predicted'] = score(st_pred, tv)
        row['st10 pred vs real'] = score(st_pred, st_real) if st_real is not None else None
        row['cb1 predicted'] = score(predict(shrink(render(film, t, 'cb1'), 240, 135)), tv)
        exact = render(film, t, 'cb1x')
        row['cb1 exact pred'] = score(predict(shrink(exact, 240, 135)), tv) if exact is not None else None
        if exact is not None:
            d = np.abs(exact - render(film, t, 'cb1')) * 4095
            row['rebuild diff (codes)'] = float(d.mean())
            row['rebuild diff max'] = float(d.max())
        else:
            row['rebuild diff (codes)'] = row['rebuild diff max'] = None
        rows.append(row)
        # Full-size predicted picture for the side-by-side.
        big = predict(shrink(render(film, t, 'cb1'), 960, 540)).clip(0, 255).astype(np.uint8)
        subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s', '960x540', '-i', '-',
                        str(WORK / f'pred-cb1-{Path(film).stem}-{t}.png')], input=big.tobytes())

cols = ['today real', 'today predicted', 'st10 pred vs real', 'cb1 predicted', 'cb1 exact pred', 'rebuild diff (codes)', 'rebuild diff max']
fmt = lambda v: '   -  ' if v is None else f'{v:6.2f}'
print('frame              ' + '  '.join(f'{c:>17}' for c in cols))
for r in rows: print(f"{r['frame']:<18} " + '  '.join(f'{fmt(r[c]):>17}' for c in cols))
for film, _, _, _ in FILMS:
    sel = [r for r in rows if r['frame'].startswith(Path(film).stem)]
    print(f"{Path(film).stem:<18} " + '  '.join(f"{fmt(np.mean([r[c] for r in sel if r[c] is not None]) if any(r[c] is not None for r in sel) else None):>17}" for c in cols))
