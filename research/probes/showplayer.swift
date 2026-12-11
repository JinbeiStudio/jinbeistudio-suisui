// Plays a Dolby Vision file full screen on the LG through AVPlayerLayer (QuickTime's path), to see whether the
// compositor then treats it as Dolby Vision. Usage: showplayer <file> [seconds] [start] [pause]
import AppKit
import AVFoundation

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let seconds = Double(CommandLine.arguments.dropFirst(2).first ?? "20")!
let start = Double(CommandLine.arguments.dropFirst(3).first ?? "20")!
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let screen = NSScreen.screens.first { $0.localizedName.contains("LG") } ?? NSScreen.screens[0]
let win = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
win.level = .screenSaver
win.backgroundColor = .black
let item = AVPlayerItem(url: url)
item.appliesPerFrameHDRDisplayMetadata = true
let player = AVPlayer(playerItem: item)
player.isMuted = true
let layer = AVPlayerLayer(player: player)
layer.videoGravity = .resizeAspect
layer.frame = CGRect(origin: .zero, size: screen.frame.size)
let view = NSView(frame: layer.frame)
view.wantsLayer = true
view.layer!.addSublayer(layer)
win.contentView = view
win.setFrame(screen.frame, display: true)
win.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
let pause = CommandLine.arguments.dropFirst(4).first == "pause"
// A paused AVPlayer draws nothing until it has played, so "pause" plays from 1 s before `start` and stops on it,
// holding the same frame for captures from different sources.
var observers: [Any] = []
let ready = item.observe(\.status, options: [.initial, .new]) { it, _ in
    guard it.status == .readyToPlay, observers.isEmpty else { return }
    let target = CMTime(seconds: start, preferredTimescale: 600)
    if pause {
        observers.append(player.addBoundaryTimeObserver(forTimes: [NSValue(time: target)], queue: .main) { player.pause() })
    }
    player.seek(to: CMTime(seconds: max(0, start - (pause ? 1 : 0)), preferredTimescale: 600),
                toleranceBefore: .zero, toleranceAfter: .zero) { _ in player.play() }
}
// Reports load failures and where playback is, for debugging captures that come out black.
let reportStatus = item.observe(\.status, options: [.new]) { it, _ in
    print("item status \(it.status.rawValue) \(it.error?.localizedDescription ?? "")"); fflush(stdout)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
    print("at \(player.currentTime().seconds) s, rate \(player.rate), \(item.error?.localizedDescription ?? "no error")"); fflush(stdout)
}
print("playing on \(screen.localizedName) for \(seconds) s"); fflush(stdout)
DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 1) { exit(0) }
app.run()
