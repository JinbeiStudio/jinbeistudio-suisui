/* SPDX-License-Identifier: GPL-2.0-or-later */
// Probe: calls HDRProcessor's synchronous encodeToCommandBuffer on one decoded Dolby Vision frame, for each
// "usage" value and output format, printing the status and whether pixels were written.
#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <objc/message.h>

typedef struct { uint32_t width, height, usage, targetNits, outputPixelFormat; CFStringRef targetColorPrimaries;
                 uint32_t outputMetaDataFormat, hardwareType; } HDRConfig;
static CFStringRef key(const char *n) { CFStringRef *p = dlsym(RTLD_DEFAULT, n); return p ? *p : NULL; }

// Logs each key HDRProcessor reads from a metadata dictionary, to learn its expected layout.
@interface LogDict : NSDictionary @property NSDictionary *d; @property NSString *name; @end
@implementation LogDict
- (NSUInteger)count { return _d.count; }
- (id)objectForKey:(id)k { id v = _d[k]; printf("  [%s] read %s -> %s\n", _name.UTF8String, [k description].UTF8String, v ? "set" : "nil"); return v; }
- (NSEnumerator *)keyEnumerator { printf("  [%s] enumerated\n", _name.UTF8String); return _d.keyEnumerator; }
@end

int main(int argc, char **argv) { @autoreleasepool {
  setvbuf(stdout, NULL, _IONBF, 0);
  dlopen("/System/Library/PrivateFrameworks/HDRProcessing.framework/HDRProcessing", RTLD_NOW);
  AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:@(argv[1])] options:nil];
  AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
  reader.timeRange = CMTimeRangeMake(CMTimeMake((getenv("START") ? atoi(getenv("START")) : 55) * 600, 600), CMTimeMake(600, 600));
  AVAssetReaderTrackOutput *out = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:[asset tracksWithMediaType:AVMediaTypeVideo][0]
    outputSettings:@{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange), (id)kCVPixelBufferIOSurfacePropertiesKey: @{}}];
  [reader addOutput:out]; [reader startReading];
  CMSampleBufferRef sb = [out copyNextSampleBuffer];
  CVPixelBufferRef in = CMSampleBufferGetImageBuffer(sb);
  // HDRProcessor reads the RPU and colour tags from the IOSurface, which the decoder leaves on the CVPixelBuffer only.
  NSDictionary *att = CFBridgingRelease(CVBufferCopyAttachments(in, kCVAttachmentMode_ShouldPropagate));
  for (NSString *k in att) IOSurfaceSetValue(CVPixelBufferGetIOSurface(in), (__bridge CFStringRef)k, (__bridge CFTypeRef)att[k]);
  printf("propagated: %s\n", [[att.allKeys componentsJoinedByString:@" "] UTF8String]);
  CFTypeRef rpu = CVBufferCopyAttachment(in, CFSTR("DolbyVisionRPUData"), NULL);
  IOSurfaceSetValue(CVPixelBufferGetIOSurface(in), CFSTR("DolbyVisionRPUData"), rpu);
  LogDict *src = [LogDict new]; src.name = @"source"; src.d = @{
    (__bridge id)key("kHDRProcessingSourceContentTypeKey"): (__bridge id)key("kHDRProcessingSourceContentTypeDolbyVision"),
  };
  LogDict *disp = [LogDict new]; disp.name = @"display"; disp.d = @{
    (__bridge id)key("kHDRProcessingDestinationDisplayTypeKey"): (__bridge id)key(getenv("DEST") ?: "kHDRProcessingDestinationDisplayTypeDolbyVisionTV"),
    (__bridge id)key("kHDRProcessingDisplayColorFormatKey"): (__bridge id)key("kHDRProcessingDisplayColorFormat_IPT422_12BITS"),
    (__bridge id)key("kHDRProcessingDisplayMaximumBrightnessInNitsKey"): @1037,
    (__bridge id)key("kHDRProcessingDisplayMinimumBrightnessInNitsKey"): @0,
  };
  NSMutableDictionary *meta = [@{
    (__bridge id)key("kHDRProcessingDolbyVisionRPUDataKey"): (__bridge id)rpu,
    (__bridge id)key("kHDRProcessingSourceContentKey"): src,
    (__bridge id)key("kHDRProcessingDisplayKey"): disp,
  } mutableCopy];
  // NOSRC / NORPU drop what a caller like the compositor might not pass, to see what HDRProcessor infers alone.
  if (getenv("NOSRC")) [meta removeObjectForKey:(__bridge id)key("kHDRProcessingSourceContentKey")];
  if (getenv("NORPU")) [meta removeObjectForKey:(__bridge id)key("kHDRProcessingDolbyVisionRPUDataKey")];

  id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
  id<MTLCommandQueue> queue = [dev newCommandQueue];
  int maxUsage = argc > 2 ? atoi(argv[2]) : 8;
  OSType formats[] = { 'RGhA' };
  for (uint32_t usage = 0; usage < maxUsage; usage++)
  for (int f = 0; f < 1; f++) {
    uint32_t mdf = getenv("MDF") ? atoi(getenv("MDF")) : 0, hw = getenv("HW") ? atoi(getenv("HW")) : 0;
    HDRConfig cfg = { 3840, 2160, usage, 1037, formats[f], kCVImageBufferColorPrimaries_ITU_R_2020, mdf, hw };
    id proc = ((id (*)(id, SEL, id, const HDRConfig *))objc_msgSend)([NSClassFromString(@"HDRProcessor") alloc],
      NSSelectorFromString(@"initWithDevice:config:"), nil, &cfg);
    CVPixelBufferRef o = NULL;
    CVPixelBufferCreate(NULL, 3840, 2160, formats[f], (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &o);
    if (!proc) { printf("usage %u %.4s: init failed\n", usage, (char *)&formats[f]); continue; }
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    LogDict *lm = [LogDict new]; lm.d = meta; lm.name = @"meta";
    long rc = ((long (*)(id, SEL, id, IOSurfaceRef, IOSurfaceRef, IOSurfaceRef, id))objc_msgSend)(proc,
      NSSelectorFromString(@"encodeToCommandBuffer:inputSurfaceLayer0:inputSurfacelayer1:outputSurface:metadata:"),
      cb, CVPixelBufferGetIOSurface(in), NULL, CVPixelBufferGetIOSurface(o), lm);
    [cb commit]; [cb waitUntilCompleted];
    CVPixelBufferLockBaseAddress(o, kCVPixelBufferLock_ReadOnly);
    size_t bpr = CVPixelBufferGetBytesPerRowOfPlane(o, 0) ?: CVPixelBufferGetBytesPerRow(o);
    uint8_t *row = (uint8_t *)(CVPixelBufferGetBaseAddressOfPlane(o, 0) ?: CVPixelBufferGetBaseAddress(o)) + bpr * 1080;
    size_t nz = 0; for (size_t i = 0; i < bpr; i++) nz += row[i] != 0;
    printf("usage %u %.4s: rc=%ld gpu=%ld nonzero=%zu/%zu px:", usage, (char *)&formats[f], rc, (long)cb.status, nz, bpr);
    for (int i = 0; i < 16; i++) printf("%02x", row[bpr / 2 + i]);
    CFTypeRef hd = IOSurfaceCopyValue(CVPixelBufferGetIOSurface(o), CFSTR("DolbyVisionHDMIData"));
    printf(" hdmiData=%ld bytes\n", hd ? (long)[(__bridge NSData *)hd length] : 0L);
    if (hd) { const uint8_t *b = [(__bridge NSData *)hd bytes]; for (NSUInteger i = 0; i < [(__bridge NSData *)hd length]; i++) printf("%02x%s", b[i], i % 32 == 31 ? "\n" : ""); printf("\n"); }
    if (formats[f] == 'RGhA') { // Half-float RGBA samples across the middle row, to see what kind of values come out.
      __fp16 *h = (__fp16 *)row; for (int x = 0; x < 3840; x += 640) printf("  x=%d: %.4f %.4f %.4f %.4f\n", x, (float)h[x*4], (float)h[x*4+1], (float)h[x*4+2], (float)h[x*4+3]); }
    if (argc > 3 && hd) { // Keep the output for the display test.
      NSData *px = [NSData dataWithBytes:CVPixelBufferGetBaseAddress(o) length:CVPixelBufferGetDataSize(o)];
      [px writeToFile:@(argv[3]) atomically:NO]; [(__bridge NSData *)hd writeToFile:[@(argv[3]) stringByAppendingString:@".hdmi"] atomically:NO];
      printf("  saved %zu bytes, bpr %zu\n", (size_t)px.length, CVPixelBufferGetBytesPerRow(o)); }
    CVPixelBufferUnlockBaseAddress(o, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferRelease(o);
  }
}}
