import AppKit
import AVFoundation

@main
struct MediaChecks {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let asset = AVURLAsset(url: folder.appendingPathComponent("portrait.mp4"))
        let range = CMTimeRange(start: CMTime(value: 15, timescale: 30),
                                duration: CMTime(value: 30, timescale: 30))
        for mute in [false, true] {
            let out = folder.appendingPathComponent("trim-\(mute).mp4")
            guard await VideoEditorWindowController.exportPassthrough(asset: asset, to: out, range: range, mute: mute)
            else { throw Failure("Trim failed") }
            let trimmed = AVURLAsset(url: out)
            let tracks = try await trimmed.loadTracks(withMediaType: .audio)
            let duration = try await trimmed.load(.duration)
            guard tracks.isEmpty == mute, abs(duration.seconds - 1) < 0.035 else { throw Failure("Trim duration or audio") }
            print("PASS trim, mute=\(mute), duration=\(duration.seconds), audio tracks=\(tracks.count)")
        }

        let source = try await asset.loadTracks(withMediaType: .audio)[0]
        let reader = try AVAssetReader(asset: asset)
        let stream = AVAssetReaderTrackOutput(track: source, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false])
        reader.add(stream)
        guard reader.startReading(), let sample = stream.copyNextSampleBuffer() else { throw Failure("PCM fixture unreadable") }
        let peak = ScreenRecorder.micPeak(sample)
        let shift = CMTime(value: 2, timescale: 1)
        guard peak > 0.02, peak <= 1, let shifted = ScreenRecorder.adjustTiming(sample, by: shift),
              shifted.presentationTimeStamp == sample.presentationTimeStamp - shift,
              shifted.duration == sample.duration else { throw Failure("Microphone peak or pause timing") }
        reader.cancelReading()
        for rect in [CGRect(x: -1600, y: -400, width: 900, height: 600),
                     CGRect(x: 0, y: 0, width: 90, height: 60),
                     CGRect(x: 320, y: 150, width: 140, height: 800)] {
            let frame = CameraBubble.initialFrame(in: rect)
            guard rect.contains(frame), frame.width == frame.height, frame.width <= 150 else {
                throw Failure("Camera extends outside the recording")
            }
        }
        guard CameraBubble.initialFrame(in: CGRect(x: 0, y: 0, width: 900, height: 600)) ==
                CGRect(x: 16, y: 16, width: 150, height: 150) else { throw Failure("Camera placement changed") }
        print("PASS camera framing for small and external-display selections")
        let recorder = ScreenRecorder()
        recorder.pause()
        recorder.resume()
        await recorder.cancel()
        await recorder.stop()
        guard recorder.state == .idle else { throw Failure("Idle recorder transition") }
        print("PASS synthetic PCM meter and pause offset, idle stop and cancel")

        let recoded = folder.appendingPathComponent("recoded.mp4")
        guard await VideoEditorWindowController.exportVideo(asset: asset, to: recoded, range: range,
            renderSize: CGSize(width: 48, height: 64), mute: false, fileLengthLimit: 0, frameRate: 24)
        else { throw Failure("HEVC export failed") }
        let output = AVURLAsset(url: recoded)
        let video = try await output.loadTracks(withMediaType: .video)[0]
        let size = try await video.load(.naturalSize)
        let fps = try await video.load(.nominalFrameRate)
        guard size == CGSize(width: 48, height: 64), abs(fps - 24) < 0.01,
              try await !output.loadTracks(withMediaType: .audio).isEmpty,
              abs(try await output.load(.duration).seconds - 1) < 0.05 else { throw Failure("Wrong transcoded dimensions, duration, audio or fps") }
        print("PASS HEVC 48×64, 24 fps, audio and duration")

        let silent = folder.appendingPathComponent("silent.mp4")
        guard await VideoEditorWindowController.exportVideo(asset: asset, to: silent, range: range,
            renderSize: CGSize(width: 48, height: 64), mute: true, fileLengthLimit: 0, frameRate: 30_000.0 / 1001)
        else { throw Failure("Muted HEVC export failed") }
        let mutedAsset = AVURLAsset(url: silent)
        guard try await mutedAsset.loadTracks(withMediaType: .audio).isEmpty,
              let silentVideo = try await mutedAsset.loadTracks(withMediaType: .video).first else {
            throw Failure("Mute must remove audio tracks in both modes")
        }
        let mutedFPS = try await silentVideo.load(.nominalFrameRate)
        guard abs(mutedFPS - 30_000 / 1001) < 0.01 else { throw Failure("Fractional frame rate rounded") }
        print("PASS muted HEVC without audio tracks, fractional fps")

        let controller = VideoEditorWindowController(url: asset.url)
        func popups(_ view: NSView) -> [NSPopUpButton] {
            (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap(popups)
        }
        let content = controller.window!.contentView!
        var loadedPortrait = false
        for _ in 0..<100 {
            if popups(content).contains(where: { $0.itemTitles.contains(where: { $0.hasPrefix("96 × 128") }) }) { loadedPortrait = true; break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let fields = content.subviewsRecursive.compactMap { $0 as? NSTextField }.filter { $0.isEditable }
        guard fields.count == 2 else { throw Failure("Expected resolution inputs") }
        for field in fields { field.stringValue = String(Int.max) }
        guard let action = fields[0].action else { throw Failure("Missing size update action") }
        _ = fields[0].sendAction(action, to: fields[0].target)
        controller.close()
        guard loadedPortrait else { throw Failure("Portrait editor presented encoded dimensions") }
        print("PASS portrait editor uses displayed dimensions")
        let audioOnly = VideoEditorWindowController(url: folder.appendingPathComponent("no-video.mp4"))
        let invalidContent = audioOnly.window!.contentView!
        var rejected = false
        for _ in 0..<100 {
            if invalidContent.subviewsRecursive.compactMap({ $0 as? NSTextField }).contains(where: {
                $0.stringValue == NSLocalizedString("Не удалось экспортировать видео", comment: "")
            }) { rejected = true; break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        audioOnly.close()
        guard rejected else { throw Failure("Audio-only asset accepted by video editor") }
        print("PASS extreme dimension text and audio-only asset")

        let timeline = TrimTimelineView(frame: NSRect(x: 0, y: 0, width: 400, height: 48))
        let window = NSWindow(contentRect: timeline.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = timeline
        timeline.configure(asset: asset, duration: try await asset.load(.duration))
        var pauses = 0
        var position = CMTime.invalid
        timeline.onBeginInteraction = { pauses += 1 }
        timeline.onScrub = { position = $0 }
        func event(_ type: NSEvent.EventType, _ x: Int) -> NSEvent {
            let p = timeline.convert(CGPoint(x: x, y: 24), to: nil)
            return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        timeline.mouseDown(with: event(.leftMouseDown, 399))
        timeline.mouseDragged(with: event(.leftMouseDragged, 9))
        timeline.mouseUp(with: event(.leftMouseUp, 9))
        timeline.mouseDown(with: event(.leftMouseDown, 9))
        timeline.mouseDragged(with: event(.leftMouseDragged, 210))
        timeline.mouseUp(with: event(.leftMouseUp, 210))
        guard timeline.startFrac == 0, abs(timeline.endFrac - 0.525) < 0.001,
              pauses == 2, position == timeline.endTime else { throw Failure("Trim handles overlap") }
        print("PASS scrub position, pause callback and moving overlapping handles")
        timeline.mouseDown(with: event(.leftMouseDown, 210))
        timeline.mouseDragged(with: event(.leftMouseDragged, 232))
        timeline.mouseUp(with: event(.leftMouseUp, 250))
        guard timeline.endFrac == 0.625, position == timeline.endTime else { throw Failure("Lost release coordinate") }
        timeline.mouseDown(with: event(.leftMouseDown, 246))
        timeline.mouseUp(with: event(.leftMouseUp, 246))
        guard timeline.endFrac == 0.625 else { throw Failure("Click near handle moved it") }
        timeline.mouseDown(with: event(.leftMouseDown, 110))
        timeline.mouseUp(with: event(.leftMouseUp, 145))
        guard abs(position.seconds - 0.725) < 0.002 else { throw Failure("Lost scrub endpoint") }
        print("PASS release coordinates for trimming and scrubbing, stationary click")
        let occupied = folder.appendingPathComponent("occupied.mp4")
        let marker = Data("existing file".utf8)
        try marker.write(to: occupied)
        let conflict = await VideoEditorWindowController.exportPassthrough(asset: asset, to: occupied, range: range, mute: true)
        guard !conflict, try Data(contentsOf: occupied) == marker else { throw Failure("Passthrough overwrote pre-existing output") }
        let failed = await VideoEditorWindowController.exportVideo(asset: asset, to: occupied, range: .zero,
            renderSize: CGSize(width: 96, height: 128), mute: true, fileLengthLimit: 0)
        guard !failed, try Data(contentsOf: occupied) == marker else { throw Failure("Failed export deleted existing file") }
        let first = try ImageStore.finishFile(recoded, name: "shared", ext: "mp4")
        let second = try ImageStore.finishFile(occupied, name: "shared", ext: "mp4")
        guard first != second,
              try Data(contentsOf: second) == marker,
              try await !AVURLAsset(url: first).loadTracks(withMediaType: .video).isEmpty else { throw Failure("Simultaneous export names") }
        print("PASS pre-existing destinations retained, same-name completed exports coexist")
    }
}

private extension NSView {
    var subviewsRecursive: [NSView] { subviews + subviews.flatMap(\.subviewsRecursive) }
}
