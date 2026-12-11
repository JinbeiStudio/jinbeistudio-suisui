// Reads back what macOS composited for the LG (ScreenCaptureKit, 8-bit BGRA, no colour conversion requested) and
// compares it byte by byte with the frame we drew, to see how macOS changes pixels in Dolby Vision mode.
// Usage: snap <expected.bgra> [out.raw] [space: none|pq|srgb]
import Foundation
import ScreenCaptureKit
import CoreMedia

let want = try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let out = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : nil
let space = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "none"
let done = DispatchSemaphore(value: 0)
Task {
  do {
    let content = try await SCShareableContent.current
    guard let lg = content.displays.first(where: { CGDisplayIsBuiltin($0.displayID) == 0 }) else { print("no external display"); exit(1) }
    let cfg = SCStreamConfiguration()
    cfg.width = 3840; cfg.height = 2160
    cfg.pixelFormat = kCVPixelFormatType_32BGRA
    cfg.showsCursor = false
    if space == "pq" { cfg.colorSpaceName = CGColorSpace.itur_2100_PQ } else if space == "srgb" { cfg.colorSpaceName = CGColorSpace.sRGB }
    let sb = try await SCScreenshotManager.captureSampleBuffer(contentFilter: SCContentFilter(display: lg, excludingWindows: []), configuration: cfg)
    let pb = CMSampleBufferGetImageBuffer(sb)!
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    let bpr = CVPixelBufferGetBytesPerRow(pb), W = CVPixelBufferGetWidth(pb), H = CVPixelBufferGetHeight(pb)
    let g = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
    let att = CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any] ?? [:]
    print("captured \(W)x\(H), bytes/row \(bpr), colour space \(att["CVImageBufferColorPrimaries"] ?? "?") / \(att["CVImageBufferTransferFunction"] ?? "?")")
    if let out { try Data(bytes: g, count: bpr * H).write(to: URL(fileURLWithPath: out)) }
    want.withUnsafeBytes { (w: UnsafeRawBufferPointer) in
      var diff = [0, 0, 0], maxd = 0, md = 0
      for y in 0..<H { for x in 0..<W { for c in 0..<3 {
        let a = Int(w[(y * W + x) * 4 + c]), b = Int(g[y * bpr + x * 4 + c]), d = abs(a - b)
        if d > 0 { diff[c] += 1; if y == 0 && x < 3072 { md += 1 } }
        maxd = max(maxd, d)
      } } }
      print("bytes differing: B \(diff[0]), G \(diff[1]), R \(diff[2]) of \(W * H) each; max \(maxd); in the metadata area \(md)")
      func hex(_ p: (Int) -> UInt8) -> String { (0..<4).map { String(format: "%02x%02x%02x", p($0 * 4 + 2), p($0 * 4 + 1), p($0 * 4)) }.joined(separator: " ") }
      print("first pixels drawn: \(hex { w[$0] })\n             macOS: \(hex { g[$0] })")
    }
  } catch { print("capture failed: \(error)") }
  done.signal()
}
done.wait()
