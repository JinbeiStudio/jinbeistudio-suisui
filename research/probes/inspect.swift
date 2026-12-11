// Decodes a few frames of a Dolby Vision MP4 with Apple's decoder and lists what each frame carries,
// looking for the film's Dolby Vision data (DolbyVisionRPUData) on the frame or its IOSurface.
import AVFoundation
import CoreVideo

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let asset = AVURLAsset(url: url)
let sem = DispatchSemaphore(value: 0)
Task {
    let track = try await asset.loadTracks(withMediaType: .video)[0]
    for desc in try await track.load(.formatDescriptions) {
        let ext = CMFormatDescriptionGetExtensions(desc) as? [String: Any] ?? [:]
        print("format extensions:", ext.keys.sorted().joined(separator: ", "))
    }
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(start: CMTime(seconds: 20, preferredTimescale: 600), duration: CMTime(seconds: 1, preferredTimescale: 600))
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:]])
    reader.add(out)
    reader.startReading()
    var n = 0
    while let sb = out.copyNextSampleBuffer(), n < 3 {
        n += 1
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
        let att = CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any] ?? [:]
        print("frame \(n) attachments:", att.keys.sorted().joined(separator: ", "))
        if let rpu = att["DolbyVisionRPUData"] as? Data { print("  DolbyVisionRPUData:", rpu.count, "bytes") }
        if let s = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() {
            if let v = IOSurfaceCopyValue(s, "DolbyVisionRPUData" as CFString) { print("  IOSurface DolbyVisionRPUData:", (v as? Data)?.count ?? -1, "bytes") }
            else { print("  IOSurface: no DolbyVisionRPUData") }
        }
        let sa = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[String: Any]])?.first ?? [:]
        if !sa.isEmpty { print("  sample attachments:", sa.keys.sorted().joined(separator: ", ")) }
    }
    sem.signal()
}
sem.wait()
