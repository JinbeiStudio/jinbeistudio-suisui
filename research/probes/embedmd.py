# Writes Dolby display-management metadata into a tunnel frame's pixels, as ETSI GS CCM 001 clause 6.4 says: a
# 128-byte packet (3-byte header, 121-byte body, CRC-32/MPEG-2), each bit in the LSB of a 12-bit chroma sample from
# pixel 0 on, scrambled with parity(chroma[11:1]) ^ parity(next luma[11:0]), sent three times (pixels 0..3071).
# Tunnel layout (HDMI 12-bit 4:2:2 in 8-bit BGRA, as untunnel.m reads): G = Y[11:4], B[3:0] = Y[3:0],
# R = C[11:4], B[7:4] = C[3:0]; even pixels carry Cb (P), odd pixels Cr (T).
# Usage: python3 embedmd.py <in.bgra> <out.bgra> [--check]   (--check decodes it back like a TV and verifies CRC)
import struct, sys

def crc32_mpeg(data):
    c = 0xFFFFFFFF
    for b in data:
        c ^= b << 24
        for _ in range(8):
            c = ((c << 1) ^ 0x04C11DB7) & 0xFFFFFFFF if c & 0x80000000 else (c << 1) & 0xFFFFFFFF
    return c

def dm_metadata():
    # The 71-byte metadata structure hdmidata.swift built (clause 6.2): IPT matrices, PQ source 62..3079, L1 block.
    p = bytearray(71)
    ycc = [9574, 0, 13802, 9574, -1540, -5348, 9574, 17610, 0]
    lms = [7222, 8771, 390, 2654, 12430, 1300, 0, 422, 15962]
    p[1] = 1
    for e in range(9):
        struct.pack_into('>H', p, 2 + e * 2, ycc[e] & 0xFFFF)
        struct.pack_into('>H', p, 32 + e * 2, lms[e])
    struct.pack_into('>III', p, 20, 16777216, 134217728, 134217728)
    struct.pack_into('>H', p, 50, 65535)
    p[60], p[61], p[62], p[63] = 12, 0, 1, 1
    struct.pack_into('>HHH', p, 64, 62, 3079, 42)
    l1 = bytearray(6); struct.pack_into('>HH', l1, 2, 2700, 1500)
    blk = struct.pack('>I', 6)
    return bytes(p) + blk + bytes([1]) + bytes(l1)  # p[70] was set to 1 after concatenation in the Swift code

def packet():
    md = bytearray(dm_metadata()); md[70] = 1
    pk = bytearray(128)
    # Header: packet_type 0b00 (single), metadata_type 0, version 0, no_md 0; ids 0/0; EOS 0.
    struct.pack_into('>H', pk, 3, len(md))           # body bytes 0-1: metadata_length
    pk[5:5 + len(md)] = md                            # body bytes 2..: the structure, then 0x00 trailing bytes
    struct.pack_into('>I', pk, 124, crc32_mpeg(pk[:124]))
    return bytes(pk)

def parity(v): return bin(v).count('1') & 1

def unpack(px, i):
    b, g, r = px[i * 4], px[i * 4 + 1], px[i * 4 + 2]
    return (g << 4) | (b & 15), (r << 4) | (b >> 4)    # luma, chroma (12-bit)

def embed(px, pk):
    bits = [(pk[n] >> (7 - m)) & 1 for n in range(128) for m in range(8)]
    for copy in range(3):
        for k, bit in enumerate(bits):
            i = copy * 1024 + k
            y, c = unpack(px, i)
            lsb = bit ^ parity(c >> 1) ^ parity(y)
            c = (c & ~1) | lsb
            px[i * 4] = ((c & 15) << 4) | (y & 15)
            px[i * 4 + 2] = c >> 4

def extract(px):
    out = []
    for copy in range(3):
        bits = []
        for k in range(1024):
            y, c = unpack(px, copy * 1024 + k)
            bits.append((c & 1) ^ parity(c >> 1) ^ parity(y))
        data = bytes(int(''.join(map(str, bits[n * 8:n * 8 + 8])), 2) for n in range(128))
        out.append((copy, crc32_mpeg(data) == 0, data))
    return out

px = bytearray(open(sys.argv[1], 'rb').read())
if '--check' in sys.argv:
    for copy, ok, data in extract(px):
        print(f'copy {copy}: CRC {"ok" if ok else "FAIL"}, header {data[:3].hex()}, length {struct.unpack(">H", data[3:5])[0]}')
else:
    pk = packet()
    embed(px, pk)
    open(sys.argv[2], 'wb').write(px)
    print('packet', pk[:8].hex(), '... crc', pk[124:].hex())
