/* SPDX-License-Identifier: GPL-2.0-or-later */
// Probe: drives HDRBackwardDisplayManagement (the pipeline that builds a Dolby Vision TV frame with metadata packed
// into its pixels) on one decoded Dolby Vision frame, logging every property it reads.
// Usage: bdm <video> [outFormat fourcc] [save path]
#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <objc/message.h>

static CFStringRef key(const char *n) { CFStringRef *p = dlsym(RTLD_DEFAULT, n); return p ? *p : NULL; }

@interface LogDict : NSDictionary @property NSDictionary *d; @property NSString *name; @end
@implementation LogDict
- (NSUInteger)count { return _d.count; }
- (id)objectForKey:(id)k { id v = _d[k]; printf("  [%s] read %s -> %s\n", _name.UTF8String, [k description].UTF8String, v ? "set" : "nil"); return v; }
- (NSEnumerator *)keyEnumerator { printf("  [%s] enumerated\n", _name.UTF8String); return _d.keyEnumerator; }
@end
static LogDict *logged(NSString *name, NSDictionary *d) { LogDict *l = [LogDict new]; l.name = name; l.d = d; return l; }

int main(int argc, char **argv) { @autoreleasepool {
  setvbuf(stdout, NULL, _IONBF, 0);
  dlopen("/System/Library/PrivateFrameworks/HDRProcessing.framework/HDRProcessing", RTLD_NOW);
  AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:@(argv[1])] options:nil];
  AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
  reader.timeRange = CMTimeRangeMake(CMTimeMake(55 * 600, 600), CMTimeMake(600, 600));
  AVAssetReaderTrackOutput *out = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:[asset tracksWithMediaType:AVMediaTypeVideo][0]
    outputSettings:@{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange), (id)kCVPixelBufferIOSurfacePropertiesKey: @{}}];
  [reader addOutput:out]; [reader startReading];
  CMSampleBufferRef sb = [out copyNextSampleBuffer];
  CVPixelBufferRef in = CMSampleBufferGetImageBuffer(sb);
  IOSurfaceRef ins = CVPixelBufferGetIOSurface(in);
  // The decoder leaves these on the CVPixelBuffer only; HDRProcessing reads the IOSurface.
  NSDictionary *att = CFBridgingRelease(CVBufferCopyAttachments(in, kCVAttachmentMode_ShouldPropagate));
  for (NSString *k in att) IOSurfaceSetValue(ins, (__bridge CFStringRef)k, (__bridge CFTypeRef)att[k]);
  CFTypeRef rpu = CVBufferCopyAttachment(in, CFSTR("DolbyVisionRPUData"), NULL);
  IOSurfaceSetValue(ins, CFSTR("DolbyVisionRPUData"), rpu);

  // With RGHA=<file>, the input is HDRProcessor's converted frame (linear BT.2020 half floats) instead of the decoded one.
  if (getenv("RGHA")) {
    NSData *lin = [NSData dataWithContentsOfFile:@(getenv("RGHA"))];
    ins = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @3840, (id)kIOSurfaceHeight: @2160,
      (id)kIOSurfaceBytesPerElement: @8, (id)kIOSurfaceBytesPerRow: @30720, (id)kIOSurfacePixelFormat: @('RGhA')});
    IOSurfaceLock(ins, 0, NULL); memcpy(IOSurfaceGetBaseAddress(ins), lin.bytes, MIN(lin.length, IOSurfaceGetAllocSize(ins))); IOSurfaceUnlock(ins, 0, NULL);
    IOSurfaceSetValue(ins, CFSTR("IOSurfaceColorSpace"), CGColorSpaceCopyPropertyList(CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearITUR_2020)));
    IOSurfaceSetValue(ins, CFSTR("DolbyVisionRPUData"), rpu);
    printf("input: converted RGhA frame\n");
  }
  id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
  NSString *colorFormat = getenv("FMT") ? @(getenv("FMT")) : @"IPT422_12BITS";
  NSDictionary *displayProps = @{
    (__bridge id)key("kHDRProcessingDestinationDisplayTypeKey"): (__bridge id)key("kHDRProcessingDestinationDisplayTypeDolbyVisionTV"),
    (__bridge id)key("kHDRProcessingDisplayColorFormatKey"): (__bridge id)key([@"kHDRProcessingDisplayColorFormat_" stringByAppendingString:colorFormat].UTF8String),
    (__bridge id)key("kHDRProcessingDisplayMaximumBrightnessInNitsKey"): @1037,
    (__bridge id)key("kHDRProcessingDisplayMinimumBrightnessInNitsKey"): @0,
  };
  printf("display colour format %s\n", colorFormat.UTF8String);
  id bdm = ((id (*)(id, SEL, id, id))objc_msgSend)([NSClassFromString(@"HDRBackwardDisplayManagement") alloc],
    NSSelectorFromString(@"initWithDevice:displayProperties:"), dev, logged(@"display", displayProps));
  printf("bdm %s\n", bdm ? "created" : "nil");
  if (!bdm) return 1;

  OSType fmt = argc > 2 ? (OSType)((argv[2][0] << 24) | (argv[2][1] << 16) | (argv[2][2] << 8) | argv[2][3]) : 'BGRA';
  CVPixelBufferRef o = NULL;
  CVPixelBufferCreate(NULL, 3840, 2160, fmt, (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &o);
  if (!o) { printf("no output buffer for %.4s\n", argv[2]); return 1; }
  NSDictionary *frameProps = @{
    (__bridge id)key("kHDRProcessingDolbyVisionRPUDataKey"): (__bridge id)rpu,
    (__bridge id)key("kHDRProcessingSourceContentKey"): logged(@"source", @{
      (__bridge id)key("kHDRProcessingSourceContentTypeKey"): (__bridge id)key("kHDRProcessingSourceContentTypeDolbyVision")}),
    (__bridge id)key("kHDRProcessingDisplayKey"): logged(@"fdisplay", displayProps),
  };
  id<MTLCommandBuffer> cb = [[dev newCommandQueue] commandBuffer];
  long rc = ((long (*)(id, SEL, id, IOSurfaceRef, IOSurfaceRef, id))objc_msgSend)(bdm,
    NSSelectorFromString(@"encodeToCommandBuffer:inputSurface:outputSurface:frameProperties:"), cb, ins, CVPixelBufferGetIOSurface(o), logged(@"frame", frameProps));
  [cb commit]; [cb waitUntilCompleted];
  printf("rc=%ld gpu=%ld %s\n", rc, (long)cb.status, cb.error ? cb.error.description.UTF8String : "");

  CVPixelBufferLockBaseAddress(o, kCVPixelBufferLock_ReadOnly);
  size_t bpr = CVPixelBufferGetBytesPerRowOfPlane(o, 0) ?: CVPixelBufferGetBytesPerRow(o);
  uint8_t *base = (uint8_t *)(CVPixelBufferGetBaseAddressOfPlane(o, 0) ?: CVPixelBufferGetBaseAddress(o));
  for (int y = 0; y < 2160; y += 1079) {
    size_t nz = 0; for (size_t i = 0; i < bpr; i++) nz += base[y * bpr + i] != 0;
    printf("row %d: %zu/%zu non-zero, start:", y, nz, bpr);
    for (int i = 0; i < 24; i++) printf("%02x", base[y * bpr + i]);
    printf(" mid:"); for (int i = 0; i < 12; i++) printf("%02x", base[y * bpr + bpr / 2 + i]); printf("\n");
  }
  NSDictionary *oatt = CFBridgingRelease(IOSurfaceCopyAllValues(CVPixelBufferGetIOSurface(o)));
  for (NSString *k in oatt) if (![k isEqual:@"CreationProperties"]) printf("value %s = %.600s\n", k.UTF8String, [[oatt[k] description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
  if (argc > 3) {
    [[NSData dataWithBytes:base length:CVPixelBufferGetDataSize(o)] writeToFile:@(argv[3]) atomically:NO];
    printf("saved %zu bytes, bpr %zu\n", CVPixelBufferGetDataSize(o), bpr);
  }
  CVPixelBufferUnlockBaseAddress(o, kCVPixelBufferLock_ReadOnly);
}}
