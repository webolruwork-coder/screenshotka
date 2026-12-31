import AppKit
import AVFoundation

@main
struct LiveRecording {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    @MainActor static func main() async throws {
        guard CGPreflightScreenCaptureAccess() else {
            print("SKIP screen access unavailable")
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        Settings.shared.setSaveFolder(folder)
        Settings.shared.showCursorInVideo = false
        Settings.shared.scaleRetinaTo1x = true
        Settings.shared.maxVideoHeight = 0
        guard Settings.shared.saveFolder.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path else { throw Failure("Destination") }
        let screen = NSScreen.screens.first!
        let rect = CGRect(x: screen.visibleFrame.minX + 80, y: screen.visibleFrame.minY + 100, width: 240, height: 160)
        let panel = NSPanel(contentRect: rect.insetBy(dx: -16, dy: -16), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.backgroundColor = .red
        panel.hasShadow = false
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        defer { panel.orderOut(nil) }
        guard panel.frame.contains(rect) else { throw Failure("Fixture does not cover test area") }
        try await Task.sleep(nanoseconds: 300_000_000)
        let recorder = ScreenRecorder()
        var stopped = [URL?]()
        var errors = [String]()
        recorder.onStopped = { stopped.append($0) }
        recorder.onError = { errors.append($0) }
        @MainActor func start() async throws {
            try await recorder.start(rect: rect, screen: screen, mic: false, systemAudio: false, fps: 30, exceptingWindowNumber: panel.windowNumber)
            guard recorder.state == .recording else { throw Failure("Not recording") }
        }
        try await start()
        do { try await start(); throw Failure("Duplicate start allowed") }
        catch let e as NSError where e.domain == "rec" && e.code == 2 {}
        try await Task.sleep(nanoseconds: 850_000_000)
        let interim = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                    options: .skipsHiddenFiles)
        guard !interim.contains(where: { $0.pathExtension == "mp4" }) else {
            throw Failure("An unfinished MP4 is visible to History and can be trashed")
        }
        recorder.pause()
        guard recorder.state == .paused else { throw Failure("Not paused") }
        panel.backgroundColor = .green
        try await Task.sleep(nanoseconds: 1_000_000_000)
        recorder.resume()
        panel.backgroundColor = .blue
        try await Task.sleep(nanoseconds: 850_000_000)
        await recorder.stop()
        await recorder.stop()
        guard stopped.count == 1, let url = stopped[0], recorder.state == .idle, errors.isEmpty else { throw Failure("Stop: \(errors)") }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let video = try await asset.loadTracks(withMediaType: .video).first!
        let size = try await video.load(.naturalSize)
        print("Recorded", duration.seconds, "s at", size)
        guard size == rect.size, (1.3...2.1).contains(duration.seconds),
              try await asset.loadTracks(withMediaType: .audio).isEmpty else { throw Failure("Unexpected video timing/size/audio") }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for second in [0.2, 1.3] {
            let frame = try await generator.image(at: CMTime(seconds: second, preferredTimescale: 600)).image
            let sample = NSBitmapImageRep(cgImage: frame).colorAt(x: 120, y: 80)!.usingColorSpace(.sRGB)!
            guard second < 1 ? sample.redComponent > 0.75 && sample.blueComponent < 0.35 :
                    sample.blueComponent > 0.75 && sample.redComponent < 0.35 else { throw Failure("Unexpected resume frame at \(second)") }
        }
        print("PASS live pause/resume, static tail, duplicate start and stop")
        try await start()
        try await recorder.setCursorVisible(true)
        try await Task.sleep(nanoseconds: 350_000_000)
        recorder.pause()
        try await recorder.setCursorVisible(false)
        print("PASS ScreenCaptureKit cursor update while recording and paused")
        try await recorder.restart()
        try await Task.sleep(nanoseconds: 350_000_000)
        await recorder.cancel()
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "mp4" }
        guard files.map(\.lastPathComponent) == [url.lastPathComponent], stopped.count == 2, stopped.last! == nil,
              errors.isEmpty, recorder.state == .idle else { throw Failure("Leftover files, duplicate completion or recorder error") }
        print("PASS live restart from pause and cancel, one completed recording retained")
    }
}
