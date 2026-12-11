// Plays a Dolby Vision MP4 full screen on the LG through AVSampleBufferDisplayLayer, from Apple's decoded frames
// (which carry DolbyVisionRPUData), so macOS's compositor gets the film's Dolby Vision data with each frame.
import AppKit
import AVFoundation

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let seconds = Double(CommandLine.arguments.dropFirst(2).first ?? "25")!
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let screen = NSScreen.screens.first { $0.localizedName.contains("LG") } ?? NSScreen.screens[0]
let win = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
win.level = .screenSaver
win.backgroundColor = .black
let layer = AVSampleBufferDisplayLayer()
layer.videoGravity = .resizeAspect
layer.frame = CGRect(origin: .zero, size: screen.frame.size)
let view = NSView(frame: layer.frame)
view.wantsLayer = true
view.layer!.addSublayer(layer)
win.contentView = view
win.setFrame(screen.frame, display: true)
win.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)

let asset = AVURLAsset(url: url)
let track = asset.tracks(withMediaType: .video)[0]
let reader = try! AVAssetReader(asset: asset)
let start = CMTime(seconds: 20, preferredTimescale: 600)
reader.timeRange = CMTimeRange(start: start, duration: CMTime(seconds: seconds, preferredTimescale: 600))
let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
    kCVPixelBufferIOSurfacePropertiesKey as String: [:]])
reader.add(out)
reader.startReading()
var tb: CMTimebase?
CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &tb)
CMTimebaseSetTime(tb!, time: start)
CMTimebaseSetRate(tb!, rate: 1)
layer.controlTimebase = tb
let q = DispatchQueue(label: "feed")
layer.requestMediaDataWhenReady(on: q) {
    while layer.isReadyForMoreMediaData {
        guard let sb = out.copyNextSampleBuffer() else { layer.stopRequestingMediaData(); return }
        // The decoder leaves the RPU on the CVPixelBuffer only; the compositor sees just the IOSurface, so copy it there.
        if let pb = CMSampleBufferGetImageBuffer(sb), let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue(),
           let rpu = CVBufferCopyAttachment(pb, "DolbyVisionRPUData" as CFString, nil) {
            IOSurfaceSetValue(s, "DolbyVisionRPUData" as CFString, rpu)
            // HDRProcessing's Profile 8.1 policy looks at HDR10+ too; NOHDR10P drops it to test that branch.
            if ProcessInfo.processInfo.environment["NOHDR10P"] != nil {
                CVBufferRemoveAttachment(pb, "HDR10PlusData" as CFString)
                IOSurfaceRemoveValue(s, "HDR10PlusData" as CFString)
            }
        }
        layer.enqueue(sb)
    }
}
print("playing on \(screen.localizedName) for \(seconds) s"); fflush(stdout)
DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 1) { exit(0) }
app.run()
