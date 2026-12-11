// Plays Apple-decoded Dolby Vision frames full screen on the LG, each also tagged with DolbyVisionHDMIData
// (our ETSI GS CCM 001 metadata packet: L1 2700/1500, source max 3079), to see whether macOS forwards it to the TV.
import AppKit
import AVFoundation

func wb16(_ a: inout [UInt8], _ o: Int, _ v: Int) { a[o] = UInt8((v >> 8) & 255); a[o + 1] = UInt8(v & 255) }
func wb32(_ a: inout [UInt8], _ o: Int, _ v: UInt32) { for i in 0..<4 { a[o + i] = UInt8((v >> (24 - 8 * UInt32(i))) & 255) } }
var p = [UInt8](repeating: 0, count: 71)
let ycc = [9574, 0, 13802, 9574, -1540, -5348, 9574, 17610, 0], lms = [7222, 8771, 390, 2654, 12430, 1300, 0, 422, 15962]
p[1] = 1
for e in 0..<9 { wb16(&p, 2 + e * 2, ycc[e] & 0xffff); wb16(&p, 32 + e * 2, lms[e]) }
wb32(&p, 20, 16777216); wb32(&p, 24, 134217728); wb32(&p, 28, 134217728)
wb16(&p, 50, 65535); p[60] = 12; p[61] = 0; p[62] = 1; p[63] = 1
wb16(&p, 64, 62); wb16(&p, 66, 3079); wb16(&p, 68, 42)
var l1 = [UInt8](repeating: 0, count: 6); wb16(&l1, 2, 2700); wb16(&l1, 4, 1500)
var blk = [UInt8](repeating: 0, count: 4); wb32(&blk, 0, 6)
p += blk + [1] + l1; p[70] = 1
func crc(_ d: ArraySlice<UInt8>) -> UInt32 {
    var c: UInt32 = 0xffffffff
    for b in d { c ^= UInt32(b) << 24; for _ in 0..<8 { c = c & 0x80000000 != 0 ? (c << 1) ^ 0x04C11DB7 : c << 1 } }
    return c
}
var packet = [UInt8](repeating: 0, count: 128)
wb16(&packet, 3, p.count)
for (i, b) in p.enumerated() { packet[5 + i] = b }
wb32(&packet, 124, crc(packet[0..<124]))
// Which form to attach: the whole 128-byte packet (default) or the bare payload.
let form = CommandLine.arguments.contains("--payload") ? Data(p) : Data(packet)
// --no-tag plays the same frames untagged, as the baseline.
let noTag = CommandLine.arguments.contains("--no-tag")
print(noTag ? "baseline: no DolbyVisionHDMIData" : "attaching DolbyVisionHDMIData: \(form.count) bytes")

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let seconds = Double(CommandLine.arguments[2])!
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let screen = NSScreen.screens.first { $0.localizedName.contains("LG") } ?? NSScreen.screens[0]
let win = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
win.level = .screenSaver
win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
win.backgroundColor = .black
let layer = AVSampleBufferDisplayLayer()
layer.videoGravity = .resizeAspect
layer.frame = CGRect(origin: .zero, size: screen.frame.size)
let view = NSView(frame: layer.frame); view.wantsLayer = true; view.layer!.addSublayer(layer)
win.contentView = view; win.setFrame(screen.frame, display: true); win.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)

let asset = AVURLAsset(url: url)
let track = asset.tracks(withMediaType: .video)[0]
let reader = try! AVAssetReader(asset: asset)
let start = CMTime(seconds: 55, preferredTimescale: 600)   // the lava scene
reader.timeRange = CMTimeRange(start: start, duration: CMTime(seconds: seconds, preferredTimescale: 600))
let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
    kCVPixelBufferIOSurfacePropertiesKey as String: [:]])
reader.add(out); reader.startReading()
var tb: CMTimebase?
CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &tb)
CMTimebaseSetTime(tb!, time: start); CMTimebaseSetRate(tb!, rate: 1)
layer.controlTimebase = tb
var tagged = 0
layer.requestMediaDataWhenReady(on: DispatchQueue(label: "feed")) {
    while layer.isReadyForMoreMediaData {
        guard let sb = out.copyNextSampleBuffer(), let pb = CMSampleBufferGetImageBuffer(sb) else { layer.stopRequestingMediaData(); return }
        if !noTag {
            CVBufferSetAttachment(pb, "DolbyVisionHDMIData" as CFString, form as CFData, .shouldPropagate)
            if let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() { IOSurfaceSetValue(s, "DolbyVisionHDMIData" as CFString, form as CFData) }
        }
        var fd: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb, formatDescriptionOut: &fd)
        var timing = CMSampleTimingInfo(duration: CMSampleBufferGetDuration(sb), presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sb), decodeTimeStamp: .invalid)
        var nsb: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb, formatDescription: fd!, sampleTiming: &timing, sampleBufferOut: &nsb)
        if let nsb { layer.enqueue(nsb); tagged += 1 }
    }
}
print("playing on \(screen.localizedName) for \(seconds) s"); fflush(stdout)
// Reports the layer's state every 2 s, to see when and why it stops taking frames.
Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
    print(String(format: "t=%.0f tagged=%d status=%d failed=%@ reader=%d", CMTimebaseGetTime(tb!).seconds, tagged, layer.status.rawValue,
                 layer.error.map { "\($0)" } ?? "-", reader.status.rawValue)); fflush(stdout)
}
DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 1) { print("frames tagged: \(tagged)"); exit(0) }
app.run()
