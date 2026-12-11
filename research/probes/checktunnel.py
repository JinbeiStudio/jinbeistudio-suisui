# Decodes tunnel frames like a TV: unpacks 12-bit Y/C from BGRA, reads every metadata packet copy from the chroma
# LSBs (CB1 rule: bit XOR parity(C[11:1] ^ Y) of the same pixel), checks each copy's CRC-32/MPEG-2.
# Optional: compares the unpacked luma with the source frame (10-bit, from ffmpeg) to prove the pixels are the film's.
# Usage: python3 checktunnel.py <frames.bgra> [frame indexes, default 0,last] [--source <file> <start s>]
import sys, struct, subprocess
import numpy as np
W, H = 3840, 2160; FB = W * H * 4

def crc32_mpeg(data):
    c = 0xFFFFFFFF
    for b in data:
        c ^= b << 24
        for _ in range(8):
            c = ((c << 1) ^ 0x04C11DB7) & 0xFFFFFFFF if c & 0x80000000 else (c << 1) & 0xFFFFFFFF
    return c

def unpack(buf):
    a = np.frombuffer(buf, np.uint8).reshape(-1, 4).astype(np.uint32)
    y = (a[:, 1] << 4) | (a[:, 0] & 15)
    c = (a[:, 2] << 4) | (a[:, 0] >> 4)
    return y, c

def packets(y, c):
    out = []
    for p in range(5):
        copies = []
        for k in range(3):
            i = np.arange(p * 3072 + k * 1024, p * 3072 + (k + 1) * 1024)
            par = ((c[i] >> 1) ^ y[i]).astype(np.uint32)
            par = np.array([bin(int(v)).count('1') & 1 for v in par], np.uint32)
            bits = (c[i] & 1) ^ par
            pk = np.packbits(bits.astype(np.uint8)).tobytes()
            copies.append(pk)
        ok = [crc32_mpeg(pk) == 0 for pk in copies]
        if not any(ok): break
        out.append((copies, ok))
    return out

path = sys.argv[1]
n = (len(open(path, 'rb').read(0)) or 0)
import os
total = os.path.getsize(path) // FB
args = sys.argv[2:]
src = None
if '--source' in args:
    j = args.index('--source'); src = (args[j + 1], float(args[j + 2])); args = args[:j]
idx = [int(x) for x in args[0].split(',')] if args else [0, total - 1]
with open(path, 'rb') as f:
    for n in idx:
        f.seek(n * FB); y, c = unpack(f.read(FB))
        pk = packets(y, c)
        desc = []
        for copies, ok in pk:
            h = copies[0]
            desc.append(f"type {h[0] >> 6} id {h[1] & 15} CRC {''.join('ok ' if o else 'BAD ' for o in ok).strip()}")
        size = struct.unpack('>H', pk[0][0][0][3:5])[0] if pk else 0
        print(f"frame {n}: {len(pk)} packet(s), metadata {size} bytes; " + '; '.join(desc))
        if src:
            t = src[1] + n / 24
            raw = subprocess.run(['ffmpeg', '-v', 'error', '-ss', f'{t:.4f}', '-i', src[0], '-frames:v', '1',
                                  '-f', 'rawvideo', '-pix_fmt', 'yuv420p10le', '-'], capture_output=True).stdout
            y10 = np.frombuffer(raw[:W * H * 2], np.uint16).astype(np.uint32)
            diff = np.count_nonzero((y >> 2) != y10)
            print(f"  luma vs source at {t:.3f} s: {diff} pixels differ (of {W * H})")
