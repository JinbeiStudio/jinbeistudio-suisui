/* SPDX-License-Identifier: GPL-2.0-or-later */
// Unpacks a Dolby Vision tunnel frame (8-bit BGRA carrying 12-bit IPT-PQ-c2 4:2:2, CB1/ETSI layout) back to RGB and
// writes a 960x540 PNG, to check by eye whether a packer produced the right picture.
// Usage: untunnel <frame.bgra> <out.png> [--swap] (swap P/T order)
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <CoreGraphics/CoreGraphics.h>
#include <math.h>

static double pq_eotf(double e) {  // PQ code (0..1) to linear nits / 10000
  const double m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875;
  double p = pow(fmax(e, 0), 1 / m2);
  return pow(fmax(p - c1, 0) / (c2 - c3 * p), 1 / m1);
}

int main(int argc, char **argv) { @autoreleasepool {
  const int W = 3840, H = 2160, OW = 960, OH = 540;
  NSData *d = [NSData dataWithContentsOfFile:@(argv[1])];
  const uint8_t *px = d.bytes;
  BOOL swap = argc > 3 && !strcmp(argv[3], "--swap");
  uint8_t *out = calloc(OW * OH * 4, 1);
  for (int oy = 0; oy < OH; oy++) for (int ox = 0; ox < OW; ox++) {
    int x = ox * 4 & ~1, y = oy * 4;
    const uint8_t *a = px + (y * W + x) * 4, *b = a + 4;  // even pixel: I + P, odd pixel: I + T
    int i0 = (a[1] << 4) | (a[0] & 15), c0 = (a[2] << 4) | (a[0] >> 4);
    int c1 = (b[2] << 4) | (b[0] >> 4);
    double I = i0 / 4095.0, P = ((swap ? c1 : c0) - 2048) / 4095.0, T = ((swap ? c0 : c1) - 2048) / 4095.0;
    // IPT-PQ-c2 -> L'M'S' (the matrix macOS sent in the metadata: 8192/799/1681, 8192/-933/1091, 8192/267/-5545)
    double Lp = I + 0.0975 * P + 0.2052 * T, Mp = I - 0.1139 * P + 0.1332 * T, Sp = I + 0.0326 * P - 0.6769 * T;
    double L = pq_eotf(Lp), M = pq_eotf(Mp), S = pq_eotf(Sp);
    // LMS (with 2% crosstalk) -> linear BT.2020 RGB, then to BT.709 for viewing.
    double r20 = 3.06441879 * L - 2.16597676 * M + 0.10155818 * S;
    double g20 = -0.65612108 * L + 1.78554118 * M - 0.12943749 * S;
    double b20 = 0.01736321 * L - 0.04725154 * M + 1.03004253 * S;
    double r = 1.6605 * r20 - 0.5876 * g20 - 0.0728 * b20, g = -0.1246 * r20 + 1.1329 * g20 - 0.0083 * b20, bl = -0.0182 * r20 - 0.1006 * g20 + 1.1187 * b20;
    double rgb[3] = { r, g, bl };
    for (int k = 0; k < 3; k++) {
      double v = rgb[k] * 10000 / (getenv("WHITE") ? atof(getenv("WHITE")) : 300);  // ~300 nits to white, Reinhard, sRGB-ish gamma
      v = v / (1 + v); out[(oy * OW + ox) * 4 + k] = (uint8_t)lround(255 * pow(fmin(fmax(v, 0), 1), 1 / 2.2));
    }
    out[(oy * OW + ox) * 4 + 3] = 255;
  }
  CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(out, OW, OH, 8, OW * 4, cs, kCGImageAlphaNoneSkipLast);
  CGImageRef img = CGBitmapContextCreateImage(ctx);
  CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:@(argv[2])], CFSTR("public.png"), 1, NULL);
  CGImageDestinationAddImage(dst, img, NULL); CGImageDestinationFinalize(dst);
  const uint8_t *c = out + (OH / 2 * OW + OW / 2) * 4;
  printf("centre pixel sRGB %d %d %d\n", c[0], c[1], c[2]);
}}
