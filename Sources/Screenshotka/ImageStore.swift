import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Сохранение, копирование и подготовка снимков.
enum ImageStore {

    static func nsImage(from cg: CGImage) -> NSImage {
        NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    static func pngData(from cg: CGImage) -> Data? {
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = NSSize(width: cg.width, height: cg.height)
        return rep.representation(using: .png, properties: [:])
    }

    /// Кодирует снимок в выбранный пользователем формат (PNG/JPEG/HEIF) с сохранением
    /// цветового профиля изображения. Учитывает качество и опцию даунскейла до 1×.
    /// `scale` — реальный backingScaleFactor экрана, с которого снят кадр: на 1×-мониторах
    /// даунскейл не выполняется (иначе портили бы качество уже-1× снимков).
    /// Возвращает данные и фактическое расширение файла. PNG — без потерь.
    static func encodedData(from cg: CGImage, scale: CGFloat = 2) -> (data: Data, ext: String)? {
        let fmt = Settings.shared.screenshotFormat
        var image = cg
        if Settings.shared.screenshotScaleTo1x, scale > 1.01 {
            image = downscaled(cg, factor: 1.0 / scale)
        }
        // JPEG не умеет прозрачность: без подложки прозрачные углы/тень окна станут
        // чёрными. Композитим на белый. (HEIF и PNG сохраняют альфу как есть.)
        if fmt == .jpeg { image = flattenedOnWhite(image) }

        let type: CFString
        switch fmt {
        case .png:  type = UTType.png.identifier as CFString
        case .jpeg: type = UTType.jpeg.identifier as CFString
        case .heif: type = UTType.heic.identifier as CFString
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type, 1, nil) else {
            return pngData(from: image).map { ($0, "png") }   // откат
        }
        var props: [CFString: Any] = [:]
        if fmt.isLossy { props[kCGImageDestinationLossyCompressionQuality] = Settings.shared.screenshotQuality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            // HEIC может быть недоступен на части машин — откатываемся на PNG.
            return pngData(from: image).map { ($0, "png") }
        }
        return (out as Data, fmt.ext)
    }

    /// Пропорциональное уменьшение (factor < 1) с качественной интерполяцией.
    private static func downscaled(_ cg: CGImage, factor: CGFloat) -> CGImage {
        guard factor < 0.999 else { return cg }
        let w = max(1, Int((CGFloat(cg.width) * factor).rounded()))
        let h = max(1, Int((CGFloat(cg.height) * factor).rounded()))
        let rgb = cg.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: rgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return cg }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? cg
    }

    /// Композит на белую подложку (для JPEG). Если альфы нет — возвращает как есть.
    private static func flattenedOnWhite(_ cg: CGImage) -> CGImage {
        switch cg.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return cg
        default: break
        }
        let cs = cg.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: nil, width: cg.width, height: cg.height,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: info) else { return cg }
        let rect = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        ctx.draw(cg, in: rect)
        return ctx.makeImage() ?? cg
    }

    /// Декодирование изображения в нативном пиксельном разрешении (потокобезопасно,
    /// без привязки к AppKit/NSImage — можно вызывать из фоновой задачи).
    static func cgImage(from url: URL) -> CGImage? {
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
            // История применяет EXIF при создании миниатюры. Для редактора и буфера
            // используем тот же поворот и отражение в исходном разрешении.
            if let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
               let orientation = properties[kCGImagePropertyOrientation] as? Int, (2...8).contains(orientation),
               let width = properties[kCGImagePropertyPixelWidth] as? Int,
               let height = properties[kCGImagePropertyPixelHeight] as? Int {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                    kCGImageSourceShouldCacheImmediately: true,
                ]
                return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
            }
            if let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
                return cg
            }
        }
        guard let image = NSImage(contentsOf: url) else { return nil }
        var rect = NSRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    private static var pendingImage: ClipboardImage?

    @discardableResult
    static func copyToClipboard(_ cg: CGImage, to board: NSPasteboard = .general) -> Bool {
        let image = ClipboardImage(cg)
        let item = NSPasteboardItem()
        guard item.setDataProvider(image, forTypes: [.png, .tiff]) else { return false }
        board.clearContents()
        guard board.writeObjects([item]) else { return false }
        pendingImage = image
        let revision = board.changeCount
        image.prepare {
            guard pendingImage === image else { return }
            defer { pendingImage = nil }
            if board.changeCount == revision { image.publish(to: board) }
        }
        return true
    }

    static func finishClipboardCopy() {
        pendingImage?.finishBeforeExit()
    }

    @discardableResult
    static func copyFileToClipboard(_ url: URL, to pb: NSPasteboard = .general) -> Bool {
        guard url.isFileURL, FileManager.default.isReadableFile(atPath: url.path),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return false }
        pb.clearContents()
        return pb.writeObjects([url as NSURL])
    }

    /// Имя файла без расширения. Используем исторический ключ локализации
    /// «Снимок %@.png» (переводы уже есть в en/es) и срезаем «.png».
    static func nameStem() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = NSLocalizedString("yyyy-MM-dd 'в' HH.mm.ss", comment: "")
        let localized = String(format: NSLocalizedString("Снимок %@.png", comment: ""), fmt.string(from: Date()))
        return (localized as NSString).deletingPathExtension
    }

    static func defaultName(ext: String = "png") -> String {
        nameStem() + ".\(ext)"
    }

    /// Файлы в процессе записи скрыты от истории. Итоговое имя занимаем только
    /// после записи, чтобы два окна не могли выбрать один и тот же путь заранее.
    static func finishFile(_ staged: URL, name: String, ext: String) throws -> URL {
        let folder = staged.deletingLastPathComponent()
        for index in 1...1000 {
            let stem = index == 1 ? name : "\(name) (\(index))"
            let destination = folder.appendingPathComponent(stem + "." + ext)
            if renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
            let code = errno
            if code == EEXIST { continue }
            // Сетевые и съёмные тома могут не поддерживать renamex_np.
            if code == ENOTSUP || code == EINVAL {
                do {
                    try FileManager.default.moveItem(at: staged, to: destination)
                    return destination
                } catch CocoaError.fileWriteFileExists { continue }
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        throw CocoaError(.fileWriteFileExists)
    }

    static func writeUniquely(_ data: Data, in folder: URL, name: String, ext: String) -> URL? {
        let staged = folder.appendingPathComponent(".screenshotka-\(UUID().uuidString).tmp")
        do {
            try data.write(to: staged, options: .withoutOverwriting)
            do { return try finishFile(staged, name: name, ext: ext) }
            catch {
                try? FileManager.default.removeItem(at: staged)
                throw error
            }
        } catch {
            NSLog("Не удалось сохранить: \(error)")
            return nil
        }
    }

    /// Временный PNG для drag-and-drop из превью в другие приложения.
    /// Не удаляем сразу после drag: некоторые приложения читают файл уже после завершения drop.
    static func dragFile(for cg: CGImage, in folder: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("ScreenshotkaDrag", isDirectory: true)) -> URL? {
        guard let data = pngData(from: cg) else { return nil }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            pruneDragFolder(folder)
            return writeUniquely(data, in: folder, name: nameStem(), ext: "png")
        } catch {
            NSLog("Не удалось подготовить файл для drag-and-drop: \(error)")
            return nil
        }
    }

    private static func pruneDragFolder(_ folder: URL) {
        let cutoff = Date(timeIntervalSinceNow: -24 * 60 * 60)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                                 options: [.skipsHiddenFiles])) ?? []
        for url in urls where url.pathExtension == "png" {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let date = values.contentModificationDate, date < cutoff else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Тихое сохранение в папку по умолчанию. Возвращает URL.
    @discardableResult
    static func saveToDefaultFolder(_ cg: CGImage, scale: CGFloat = 2) -> URL? {
        guard let (data, ext) = encodedData(from: cg, scale: scale) else { return nil }
        return writeUniquely(data, in: Settings.shared.saveFolder, name: nameStem(), ext: ext)
    }

    /// Диалог «Сохранить как…». completion(true) — файл записан, completion(false) — отмена/ошибка.
    static func saveWithDialog(_ cg: CGImage, scale: CGFloat = 2, suggested: String? = nil,
                               in window: NSWindow? = nil, completion: ((Bool) -> Void)? = nil) {
        guard let (data, ext) = encodedData(from: cg, scale: scale),
              let contentType = UTType(filenameExtension: ext) else {
            completion?(false)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [contentType]
        panel.nameFieldStringValue = suggested ?? defaultName(ext: ext)
        panel.directoryURL = Settings.shared.saveFolder
        let handler: (NSApplication.ModalResponse) -> Void = { resp in
            guard resp == .OK, let url = panel.url else { completion?(false); return }
            do { try data.write(to: url, options: .atomic); completion?(true) }
            catch {
                NSApp.presentError(error)
                completion?(false)
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }

    /// Диалог «Сохранить видео как…» — копирует записанный файл в выбранное место.
    static func saveVideoWithDialog(_ url: URL, completion: @escaping () -> Void) {
        let panel = NSSavePanel()
        if let mov = UTType(filenameExtension: url.pathExtension) { panel.allowedContentTypes = [mov] }
        panel.nameFieldStringValue = url.lastPathComponent
        panel.directoryURL = Settings.shared.saveFolder
        panel.begin { resp in
            defer { completion() }
            guard resp == .OK, let dest = panel.url else { return }
            do {
                try copyVideo(from: url, to: dest)
            } catch { NSApp.presentError(error) }
        }
    }
    /// Копируем рядом с выбранным файлом: rename заменяет его только после полной записи.
    static func copyVideo(from source: URL, to destination: URL) throws {
        if source.standardizedFileURL.resolvingSymlinksInPath() == destination.standardizedFileURL.resolvingSymlinksInPath() {
            return
        }
        let files = FileManager.default
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: staging) }
        let copy = staging.appendingPathComponent("recording")
        try files.copyItem(at: source, to: copy)
        guard rename(copy.path, destination.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

}

// Both representations are advertised immediately. A paste before encoding finishes
// waits for this image. Later copies keep ownership of their own pasteboard item.
private final class ClipboardImage: NSObject, NSPasteboardItemDataProvider {
    private let queue = DispatchQueue(label: "screenshotka.clipboard", qos: .userInitiated)
    private var png: Data?
    private var tiff: Data?
    private var finish: (() -> Void)?

    init(_ image: CGImage) {
        super.init()
        queue.async {
            self.png = ImageStore.pngData(from: image)
            self.tiff = ImageStore.nsImage(from: image).tiffRepresentation
        }
    }

    func prepare(_ completion: @escaping () -> Void) {
        finish = completion
        queue.async { DispatchQueue.main.async { self.finishBeforeExit() } }
    }

    func finishBeforeExit() {
        let completion = finish
        finish = nil
        completion?()
    }

    func publish(to board: NSPasteboard) {
        let (png, tiff) = queue.sync { (self.png, self.tiff) }
        if let png { board.setData(png, forType: .png) }
        if let tiff { board.setData(tiff, forType: .tiff) }
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if let data = queue.sync(execute: { type == .png ? png : tiff }) {
            item.setData(data, forType: type)
        }
    }
}
