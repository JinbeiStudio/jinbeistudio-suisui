/* SPDX-License-Identifier: GPL-2.0-or-later */
// Probe: asks Apple's HDRProcessor to convert one decoded Dolby Vision frame for a Dolby Vision TV (IPT 4:2:2 12-bit),
// trying a few output pixel formats, and prints its return codes and what it attached to the output.
#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <objc/message.h>

typedef struct { uint32_t a, b, c, d, e; CFStringRef s; uint32_t f, g; } HDRConfig;

static CFStringRef key(const char *n) { CFStringRef *p = dlsym(RTLD_DEFAULT, n); return p ? *p : NULL; }

// Logs each key HDRProcessor reads from the metadata, to learn its expected layout.
@interface LogDict : NSDictionary @property NSDictionary *d; @property NSString *name; @end
@implementation LogDict
- (NSUInteger)count { printf("  [%s] count\n", _name.UTF8String); return _d.count; }
- (id)objectForKey:(id)k { id v = _d[k]; printf("  [%s] read %s -> %s\n", _name.UTF8String, [k description].UTF8String, v ? "set" : "nil"); return v; }
- (NSEnumerator *)keyEnumerator { printf("  [%s] enumerated\n", _name.UTF8String); return _d.keyEnumerator; }
@end

int main(int argc, char **argv) { @autoreleasepool {
  setvbuf(stdout, NULL, _IONBF, 0);
  dlopen("/System/Library/PrivateFrameworks/HDRProcessing.framework/HDRProcessing", RTLD_NOW);
  AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:@(argv[1])] options:nil];
  AVAssetTrack *track = [asset tracksWithMediaType:AVMediaTypeVideo][0];
  AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
  reader.timeRange = CMTimeRangeMake(CMTimeMake(55 * 600, 600), CMTimeMake(600, 600));
  AVAssetReaderTrackOutput *out = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:@{
    (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange), (id)kCVPixelBufferIOSurfacePropertiesKey: @{}}];
  [reader addOutput:out]; [reader startReading];
  CMSampleBufferRef sb = [out copyNextSampleBuffer];
  CVPixelBufferRef in = CMSampleBufferGetImageBuffer(sb);
  printf("input %zux%zu has RPU: %s\n", CVPixelBufferGetWidth(in), CVPixelBufferGetHeight(in),
         CVBufferCopyAttachment(in, CFSTR("DolbyVisionRPUData"), NULL) ? "yes" : "no");

  id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
  id<MTLCommandQueue> queue = [dev newCommandQueue];
  NSDictionary *meta = @{
    (__bridge id)key("kHDRProcessingDestinationDisplayTypeKey"): (__bridge id)key("kHDRProcessingDestinationDisplayTypeDolbyVisionTV"),
    (__bridge id)key("kHDRProcessingDisplayColorFormatKey"): (__bridge id)key("kHDRProcessingDisplayColorFormat_IPT422_12BITS"),
    (__bridge id)key("kHDRProcessingSourceContentTypeKey"): (__bridge id)key("kHDRProcessingSourceContentTypeDolbyVision"),
    (__bridge id)key("kHDRProcessingDisplayMaximumBrightnessInNitsKey"): @1037,
    (__bridge id)key("kHDRProcessingDisplayMinimumBrightnessInNitsKey"): @0,
  };
  OSType formats[] = { 'x422' };
  for (int op = 0; op < (argc > 2 ? atoi(argv[2]) : 1); op++)
  for (int f = 0; f < 1; f++) {
    HDRConfig cfg = { 3840, 2160, (uint32_t)op, 1037, 0, key("kHDRProcessingDestinationDisplayTypeDolbyVisionTV"), 0, 0 };
    printf("op %d fmt %.4s: init...\n", op, (char *)&formats[f]);
    id proc = [NSClassFromString(@"HDRProcessor") alloc];
    proc = ((id (*)(id, SEL, id, const HDRConfig *))objc_msgSend)(proc, NSSelectorFromString(@"initWithDevice:config:"), nil, &cfg);
    CVPixelBufferRef o = NULL;
    CVPixelBufferCreate(NULL, 3840, 2160, formats[f], (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &o);
    if (!proc || !o) { printf("op %d fmt %.4s: no processor or buffer\n", op, (char *)&formats[f]); continue; }
    printf("  processing...\n");
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    // The call returns -17000 at once (queued); the real status comes back through this callback.
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block long cbA = 0, cbB = 0; __block NSString *cbDesc = @"-";
    id callback = ^(id a, long b) { cbA = (long)(__bridge void *)a; cbB = b; cbDesc = [NSString stringWithFormat:@"%@ %@", NSStringFromClass([a class]), a]; dispatch_semaphore_signal(done); };
    LogDict *lm = [LogDict new]; lm.d = meta; lm.name = @"meta";
    long rc = ((long (*)(id, SEL, CVPixelBufferRef, CVPixelBufferRef, CVPixelBufferRef, id, id, id))objc_msgSend)(
      proc, NSSelectorFromString(@"processFrameWithLayer0:layer1:output:metadata:commandbuffer:callback:"), in, NULL, o, lm, cb, callback);
    // The queued block encodes into our buffer and adds its own completion handler (which fires the callback),
    // so the buffer is committed by us once that encoding has had time to run.
    usleep(1500000);
    printf("  rc=%ld, committing (status %ld)\n", rc, (long)cb.status);
    if (cb.status == MTLCommandBufferStatusNotEnqueued) [cb commit];
    [cb waitUntilCompleted];
    long waited = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC));
    printf("  callback %s: b=0x%lx a=%s\n", waited ? "TIMED OUT" : "came", cbB, cbDesc.UTF8String);
    CVPixelBufferLockBaseAddress(o, kCVPixelBufferLock_ReadOnly);
    // Count non-zero bytes in a middle row and print a few, to see whether anything was written.
    size_t bpr = CVPixelBufferGetBytesPerRowOfPlane(o, 0) ?: CVPixelBufferGetBytesPerRow(o);
    uint8_t *row = (uint8_t *)(CVPixelBufferGetBaseAddressOfPlane(o, 0) ?: CVPixelBufferGetBaseAddress(o)) + bpr * 1080;
    size_t nz = 0; for (size_t i = 0; i < bpr; i++) nz += row[i] != 0;
    printf("  output row 1080: %zu/%zu non-zero bytes, first: ", nz, bpr);
    for (int i = 0; i < 16; i++) printf("%02x", row[1920 * 4 + i]); printf("\n");
    CVPixelBufferUnlockBaseAddress(o, kCVPixelBufferLock_ReadOnly);
    printf("  command buffer done, status %ld error %s\n", (long)cb.status, cb.error ? cb.error.description.UTF8String : "-");
    CFTypeRef hd = CVBufferCopyAttachment(o, CFSTR("DolbyVisionHDMIData"), NULL);
    IOSurfaceRef s = CVPixelBufferGetIOSurface(o);
    CFTypeRef shd = s ? IOSurfaceCopyValue(s, CFSTR("DolbyVisionHDMIData")) : NULL;
    printf("op %d fmt %.4s: rc=%ld hdmiData(buf)=%s hdmiData(surface)=%s\n", op, (char *)&formats[f], rc,
           hd ? [[(__bridge id)hd description] substringToIndex:MIN(60u, [[(__bridge id)hd description] length])].UTF8String : "-",
           shd ? "yes" : "-");
    CVPixelBufferRelease(o);
  }
}}
