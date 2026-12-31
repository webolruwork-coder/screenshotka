import AppKit
import ScreenCaptureKit
import AVFoundation

/// Запись области экрана в видеофайл (.mp4) через ScreenCaptureKit + AVAssetWriter.
/// Поддерживает паузу/возобновление (через сдвиг таймстампов), рестарт и отмену.
final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate {

    enum State { case idle, starting, recording, paused, finishing }
    private var phase: State = .idle
    var state: State { queue.sync { phase } }

    var onError: ((String) -> Void)?
    var onStopped: ((URL?) -> Void)?
    /// Пик громкости микрофона (0…1) по каждому записанному буферу — для индикатора
    /// «звук пишется» на панели записи. Вызывается на очереди рекордера.
    private var micLevelHandler: ((Float) -> Void)?
    var onMicLevel: ((Float) -> Void)? {
        get { queue.sync { micLevelHandler } }
        set { queue.sync { micLevelHandler = newValue } }
    }
    var isMicEnabled: Bool { micEnabled }

    // Параметры текущей сессии (для рестарта).
    private var rect: CGRect = .zero
    private var screen: NSScreen?
    private var micEnabled = false
    private var systemAudioEnabled = true
    private var fps: Int = 60
    private var micDeviceID: String?
    private var exceptingWindowNumber: Int?

    private var stream: SCStream?
    private var configuration: SCStreamConfiguration?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var micInput: AVAssetWriterInput?
    private var url: URL?
    private var recordingName = ""

    private var sessionStarted = false
    private var timeOffset = CMTime.zero
    private var firstPTS = CMTime.zero
    private var firstHostTime = CMTime.zero
    private var pauseTime: CMTime?
    private var lastFrame: CMSampleBuffer?
    private var lastFrameTime = CMTime.zero
    private var hostTime: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }
    private var captureError: Error?
    private let queue = DispatchQueue(label: "screenshotka.recorder")

    // MARK: - Public

    @MainActor func start(rect: CGRect, screen: NSScreen, mic: Bool, systemAudio: Bool, fps: Int,
               micDeviceID: String? = nil, exceptingWindowNumber: Int? = nil) async throws {
        // Защита от двойного старта (например, повторный хоткей во время обратного отсчёта):
        // иначе второй start перезаписал бы writer/stream идущей записи.
        guard state == .idle else {
            throw NSError(domain: "rec", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("Запись уже идёт", comment: "")])
        }
        queue.sync { phase = .starting }
        defer {
            if state == .starting {
                queue.sync {
                    discardFile()
                    cleanup()
                    phase = .idle
                }
            }
        }
        self.rect = rect
        self.screen = screen
        self.micEnabled = mic
        self.systemAudioEnabled = systemAudio
        self.fps = fps
        self.micDeviceID = micDeviceID
        self.exceptingWindowNumber = exceptingWindowNumber
        resetTimingState()

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else {
            throw NSError(domain: "rec", code: 1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("Дисплей не найден", comment: "")])
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        // Retina→1x по настройке.
        let scale = Settings.shared.scaleRetinaTo1x ? 1.0 : screen.backingScaleFactor

        // Камеру (окно-пузырь) НЕ исключаем — она должна попасть в кадр.
        var excepting: [SCWindow] = []
        if let wn = exceptingWindowNumber,
           let w = content.windows.first(where: { $0.windowID == CGWindowID(wn) }) {
            excepting = [w]
        }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: excepting)
        let config = SCStreamConfiguration()
        // Регион в точках, origin сверху-слева относительно дисплея.
        config.sourceRect = CGRect(x: rect.minX - screen.frame.minX,
                                   y: screen.frame.maxY - rect.maxY,
                                   width: rect.width, height: rect.height)
        var pxW = Int((rect.width * scale).rounded()), pxH = Int((rect.height * scale).rounded())
        // Ограничение по макс. высоте (с сохранением пропорций).
        let maxH = Settings.shared.maxVideoHeight
        if maxH > 0, pxH > maxH {
            pxW = Int((Double(pxW) * Double(maxH) / Double(pxH)).rounded())
            pxH = maxH
        }
        pxW -= pxW % 2; pxH -= pxH % 2   // чётные размеры для H.264
        pxW = max(2, pxW); pxH = max(2, pxH)
        config.width = pxW
        config.height = pxH
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.queueDepth = 6
        config.showsCursor = Settings.shared.showCursorInVideo
        config.scalesToFit = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        if systemAudio { config.capturesAudio = true }
        if mic, #available(macOS 15.0, *) {
            config.captureMicrophone = true
            // Сохранённый микрофон мог отключиться (AirPods в кейсе, USB-микрофон вынут):
            // с ID несуществующего устройства SCK молча не отдаёт ни одного сэмпла —
            // файл выходит вовсе без звука. Нет устройства → nil → системный микрофон
            // по умолчанию (его же показывает и панель опций).
            if let id = micDeviceID, AVCaptureDevice(uniqueID: id) != nil {
                config.microphoneCaptureDeviceID = id
            }
        }

        try setupWriter(pxW: pxW, pxH: pxH, fps: fps, mic: mic, systemAudio: systemAudio)

        let s = SCStream(filter: filter, configuration: config, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if systemAudio { try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        if mic, #available(macOS 15.0, *) { try s.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
        queue.sync {
            self.stream = s
            self.configuration = config
        }
        try await s.startCapture()
        do {
            try queue.sync {
                if let captureError { throw captureError }
                phase = .recording
            }
        } catch {
            try? await s.stopCapture()
            throw error
        }
    }

    @MainActor func setCursorVisible(_ visible: Bool) async throws {
        guard let stream, let configuration, state == .recording || state == .paused else {
            throw CancellationError()
        }
        let previous = configuration.showsCursor
        configuration.showsCursor = visible
        do {
            try await stream.updateConfiguration(configuration)
        } catch {
            configuration.showsCursor = previous
            throw error
        }
        guard self.stream === stream else { throw CancellationError() }
    }

    func pause() {
        queue.sync {
            guard phase == .recording else { return }
            if sessionStarted { pauseTime = hostTime }
            phase = .paused
        }
    }

    func resume() {
        queue.sync {
            guard phase == .paused else { return }
            if let pauseTime { timeOffset = timeOffset + (hostTime - pauseTime) }
            pauseTime = nil
            phase = .recording
        }
    }

    @MainActor func stop() async { await finish(discard: false) }
    @MainActor func cancel() async { await finish(discard: true) }

    @MainActor private func finish(discard: Bool, restarting: Bool = false) async {
        guard state == .recording || state == .paused else { return }
        // Once the queue drains, no callback can append to this writer again.
        let endTime = queue.sync {
            phase = .finishing
            return firstPTS + ((pauseTime ?? hostTime) - firstHostTime) - timeOffset
        }
        try? await stream?.stopCapture()
        var result: URL?
        var error = queue.sync { captureError }
        if !discard, sessionStarted, let writer, writer.status == .writing {
            // A static screen can stop producing frames. Hold its final image until Stop.
            if let frame = lastFrame, let input = videoInput, endTime > lastFrameTime,
               input.isReadyForMoreMediaData,
               let tail = Self.adjustTiming(frame, by: CMSampleBufferGetPresentationTimeStamp(frame) - endTime),
               !input.append(tail) {
                error = writer.error ?? Self.fileError
            }
            if writer.status == .writing {
                writer.endSession(atSourceTime: max(endTime, lastFrameTime))
                videoInput?.markAsFinished()
                audioInput?.markAsFinished()
                micInput?.markAsFinished()
                await writer.finishWriting()
                if writer.status == .completed, let url {
                    do {
                        result = try ImageStore.finishFile(url, name: recordingName, ext: "mp4")
                    } catch let moveError {
                        // Файл уже целый. Передаём его редактору даже при ошибке переименования.
                        result = url
                        error = moveError
                    }
                }
            }
        }
        if result == nil {
            if !discard { error = error ?? writer?.error ?? Self.fileError }
            discardFile()
        }
        queue.sync { cleanup(); phase = .idle }
        if !restarting {
            onStopped?(result)
            if !discard, let error { onError?(error.localizedDescription) }
        }
    }

    @MainActor func restart() async throws {
        guard let screen, state == .recording || state == .paused else { return }
        await finish(discard: true, restarting: true)
        try await start(rect: rect, screen: screen, mic: micEnabled, systemAudio: systemAudioEnabled,
                        fps: fps, micDeviceID: micDeviceID, exceptingWindowNumber: exceptingWindowNumber)
    }

    private static var fileError: Error {
        NSError(domain: "rec", code: 3, userInfo: [
            NSLocalizedDescriptionKey: NSLocalizedString("Не удалось сохранить видеозапись", comment: "")
        ])
    }

    private func discardFile() {
        if writer?.status == .writing { writer?.cancelWriting() }
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: - Setup

    private func setupWriter(pxW: Int, pxH: Int, fps: Int, mic: Bool, systemAudio: Bool) throws {
        let name = String(format: NSLocalizedString("Запись %@.mp4", comment: ""), Self.timestamp())
        recordingName = (name as NSString).deletingPathExtension
        let outURL = Settings.shared.saveFolder.appendingPathComponent(".screenshotka-\(UUID().uuidString).mp4")
        let w = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
        url = outURL

        // Осознанный битрейт для экранного контента (много статики → хорошо сжимается).
        // HEVC + B-кадры + редкие опорные кадры дают визуально-без-потерь картинку,
        // но в разы меньший файл, чем дефолтный (неконтролируемый) битрейт AVAssetWriter.
        let bitsPerPixel = 0.07
        let f = max(1, fps)
        let rawBitrate = Double(pxW * pxH) * Double(f) * bitsPerPixel
        let targetBitrate = Int(min(45_000_000, max(1_500_000, rawBitrate)))

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,   // H.265 — современнее H.264, ~40–50% меньше при том же качестве
            AVVideoWidthKey: pxW,
            AVVideoHeightKey: pxH,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: targetBitrate,
                AVVideoExpectedSourceFrameRateKey: f,
                AVVideoMaxKeyFrameIntervalKey: f,            // keyframe раз в секунду: passthrough-трим в редакторе режет по ключевым кадрам, GOP 4с давал погрешность реза до 4с
                AVVideoAllowFrameReorderingKey: true,        // B-кадры — выше эффективность сжатия
            ],
        ]
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vIn.expectsMediaDataInRealTime = true
        guard w.canAdd(vIn) else { throw Self.fileError }
        w.add(vIn)
        videoInput = vIn

        let channels = Settings.shared.recordAudioMono ? 1 : 2
        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: channels,
            AVSampleRateKey: 48000,
        ]
        if systemAudio {
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aIn.expectsMediaDataInRealTime = true
            guard w.canAdd(aIn) else { throw Self.fileError }
            w.add(aIn)
            audioInput = aIn
        }
        if mic, #available(macOS 15.0, *) {
            let mIn = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            mIn.expectsMediaDataInRealTime = true
            guard w.canAdd(mIn) else { throw Self.fileError }
            w.add(mIn)
            micInput = mIn
        }

        writer = w
        guard w.startWriting() else { throw w.error ?? Self.fileError }
    }

    private func resetTimingState() {
        sessionStarted = false
        timeOffset = .zero
        firstPTS = .zero
        firstHostTime = .zero
        pauseTime = nil
        lastFrame = nil
        lastFrameTime = .zero
        captureError = nil
    }

    private func cleanup() {
        lastFrame = nil
        url = nil
        stream = nil
        configuration = nil
        writer = nil
        videoInput = nil
        audioInput = nil
        micInput = nil
    }

    private static func timestamp() -> String {
        let f = DateFormatter()
        f.dateFormat = NSLocalizedString("yyyy-MM-dd 'в' HH.mm.ss", comment: "")
        return f.string(from: Date())
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard self.stream === stream, phase == .recording || phase == .starting || phase == .paused,
              captureError == nil, let writer else { return }
        if writer.status == .failed {
            fail(stream, error: writer.error ?? Self.fileError)
            return
        }
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
        switch type {
        case .screen: handleVideo(sampleBuffer)
        case .audio: handleAudio(sampleBuffer, input: audioInput)
        default:
            if #available(macOS 15.0, *), type == .microphone { handleAudio(sampleBuffer, input: micInput) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async {
            guard self.stream === stream, self.phase != .finishing else { return }
            self.fail(stream, error: error)
        }
    }

    // Called only on the sample queue. A delayed callback belongs to its original stream.
    private func fail(_ stream: SCStream, error: Error) {
        guard captureError == nil else { return }
        captureError = error
        Task { @MainActor in
            guard self.stream === stream else { return }
            await self.stop()
        }
    }

    // MARK: - Sample handling (on `queue`)

    private func handleVideo(_ sb: CMSampleBuffer) {
        guard let writer = writer, let input = videoInput else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        guard phase != .paused else { return }
        var isComplete = true
        if let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = arr.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw), status != .complete {
            isComplete = false
        }

        if !sessionStarted {
            guard isComplete else { return }   // сессию начинаем только с полного кадра
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
            firstPTS = pts
            firstHostTime = hostTime
        }
        guard isComplete, input.isReadyForMoreMediaData else { return }
        let adjustedTime = pts - timeOffset
        guard lastFrame == nil || adjustedTime > lastFrameTime else { return }
        if append(sb, to: input) {
            lastFrame = sb
            lastFrameTime = adjustedTime
        }
    }

    private func handleAudio(_ sb: CMSampleBuffer, input: AVAssetWriterInput?) {
        guard sessionStarted, phase == .recording,
              let input = input, input.isReadyForMoreMediaData else { return }
        append(sb, to: input)
        if input === micInput, let cb = micLevelHandler { cb(Self.micPeak(sb)) }
    }

    @discardableResult
    private func append(_ buffer: CMSampleBuffer, to input: AVAssetWriterInput) -> Bool {
        guard let stream else { return false }
        guard let adjusted = Self.adjustTiming(buffer, by: timeOffset), input.append(adjusted) else {
            fail(stream, error: writer?.error ?? Self.fileError)
            return false
        }
        return true
    }

    /// Пиковая амплитуда буфера (0…1) по каналам. Только для индикатора:
    /// смотрим каждый 4-й сэмпл, Float32 и Int16 — форматы, которые отдаёт SCK/CoreAudio.
    static func micPeak(_ sb: CMSampleBuffer) -> Float {
        guard let fd = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee else { return 0 }
        // Размер списка буферов — ровно тот, что просит CoreMedia (список «с запасом»
        // он отвергает как ArrayTooSmall, проверено), поэтому в два шага.
        var needed = 0
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                sb, bufferListSizeNeededOut: &needed, bufferListOut: nil, bufferListSize: 0,
                blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
                blockBufferOut: nil) == noErr, needed > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: needed, alignment: 16)
        defer { raw.deallocate() }
        let abl = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                sb, bufferListSizeNeededOut: nil, bufferListOut: abl, bufferListSize: needed,
                blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
                blockBufferOut: &block) == noErr else { return 0 }
        defer { withExtendedLifetime(block) {} }
        var m: Float = 0
        for buf in UnsafeMutableAudioBufferListPointer(abl) {
            guard let data = buf.mData, buf.mNumberChannels > 0 else { continue }
            let channels = Int(buf.mNumberChannels)
            if asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0, asbd.mBitsPerChannel == 32 {
                let samples = data.assumingMemoryBound(to: Float.self)
                let count = Int(buf.mDataByteSize) / 4
                for frame in stride(from: 0, to: count / channels, by: 4) {
                    for channel in 0..<channels { m = max(m, abs(samples[frame * channels + channel])) }
                }
            } else if asbd.mBitsPerChannel == 16 {
                let samples = data.assumingMemoryBound(to: Int16.self)
                let count = Int(buf.mDataByteSize) / 2
                for frame in stride(from: 0, to: count / channels, by: 4) {
                    for channel in 0..<channels { m = max(m, abs(Float(samples[frame * channels + channel])) / 32768) }
                }
            }
        }
        return min(1, m)
    }

    /// Сдвиг всех таймингов буфера на offset (убирает паузы из таймлайна).
    static func adjustTiming(_ sb: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        if offset == .zero { return sb }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return sb }
        var info = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: count, arrayToFill: &info, entriesNeededOut: &count)
        for i in 0..<count {
            info[i].presentationTimeStamp = info[i].presentationTimeStamp - offset
            if info[i].decodeTimeStamp != .invalid {
                info[i].decodeTimeStamp = info[i].decodeTimeStamp - offset
            }
        }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sb,
                                              sampleTimingEntryCount: count, sampleTimingArray: &info,
                                              sampleBufferOut: &out)
        return out
    }
}
