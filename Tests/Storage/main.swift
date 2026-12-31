import AppKit
import ImageIO
import UniformTypeIdentifiers

func image(_ color: CGColor) -> CGImage {
    let context = CGContext(data: nil, width: 40, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.displayP3)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(color)
    context.fill(CGRect(x: 0, y: 0, width: 40, height: 24))
    return context.makeImage()!
}

let first = image(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
let second = image(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: folder) }

let staleFile = folder.appendingPathComponent("scoped.png")
let directory = folder.appendingPathComponent("unrelated.png")
try Data().write(to: staleFile)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
for path in [directory, staleFile] {
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -90_000)], ofItemAtPath: path.path)
}
let a = ImageStore.dragFile(for: first, in: folder)!
defer { try? FileManager.default.removeItem(at: a) }
precondition(FileManager.default.fileExists(atPath: directory.path))
precondition(!FileManager.default.fileExists(atPath: staleFile.path))
let original = try Data(contentsOf: a)
let b = ImageStore.dragFile(for: second, in: folder)!
defer { try? FileManager.default.removeItem(at: b) }
let retained = try Data(contentsOf: a)
precondition(a != b && original == retained, "A later drag replaced the previous image")
let output = folder.appendingPathComponent("copy.mp4")
let input = folder.appendingPathComponent("source.mp4")
let previous = Data("previous destination".utf8)
try original.write(to: input)
try previous.write(to: output)
try ImageStore.copyVideo(from: input, to: input)
let selfCopy = try Data(contentsOf: input)
precondition(selfCopy == original)
do {
    try ImageStore.copyVideo(from: folder.appendingPathComponent("missing"), to: output)
    fatalError("Missing video source accepted")
} catch {
    let untouched = try Data(contentsOf: output)
    precondition(untouched == previous)
}
try ImageStore.copyVideo(from: input, to: output)
let replacement = try Data(contentsOf: output)
precondition(replacement == original)
try ImageStore.copyVideo(from: input, to: folder.appendingPathComponent("new.mp4"))

for format in ScreenshotFormat.allCases {
    Settings.shared.screenshotFormat = format
    for (enabled, scale, width) in [(false, 2.0, 40), (true, 2.0, 20), (true, 1.0, 40)] {
        Settings.shared.screenshotScaleTo1x = enabled
        let result = ImageStore.encodedData(from: first, scale: scale)!
        let source = CGImageSourceCreateWithData(result.data as CFData, nil)!
        let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        precondition(decoded.width == width && decoded.height == width * 3 / 5)
        precondition(result.ext == format.ext)
    }
}
// Paletted PNGs can be opened from history; Quartz cannot create an indexed drawing context.
let indexedSpace = CGColorSpace(indexedBaseSpace: CGColorSpaceCreateDeviceRGB(), last: 1,
                                colorTable: [0, 0, 0, 255, 0, 0])!
let indexed = CGImage(width: 40, height: 24, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 40,
                      space: indexedSpace, bitmapInfo: [], provider: CGDataProvider(data: Data(repeating: 1, count: 40 * 24) as CFData)!,
                      decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
Settings.shared.screenshotFormat = .png
Settings.shared.screenshotScaleTo1x = true
let indexedResult = ImageStore.encodedData(from: indexed, scale: 2)!
let indexedSource = CGImageSourceCreateWithData(indexedResult.data as CFData, nil)!
let resized = CGImageSourceCreateImageAtIndex(indexedSource, 0, nil)!
precondition(resized.width == 20 && resized.height == 12, "Indexed PNG scaling failed")
// A history thumbnail and the full-size image must agree for every EXIF transform.
let pattern = CGContext(data: nil, width: 80, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
for (index, color) in [NSColor.red, .green, .blue, .white].enumerated() {
    pattern.setFillColor(color.cgColor)
    pattern.fill(CGRect(x: (index % 2) * 40, y: (index / 2) * 24, width: 40, height: 24))
}
let quadrantImage = pattern.makeImage()!
for orientation in 1...8 {
    let path = folder.appendingPathComponent("rotated-\(orientation).jpg")
    let dest = CGImageDestinationCreateWithURL(path as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, quadrantImage, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    precondition(CGImageDestinationFinalize(dest))
    let source = CGImageSourceCreateWithURL(path as CFURL, nil)!
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                    kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceThumbnailMaxPixelSize: 40]
    let preview = NSBitmapImageRep(cgImage: CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)!)
    let full = NSBitmapImageRep(cgImage: ImageStore.cgImage(from: path)!)
    precondition(full.pixelsWide == preview.pixelsWide * 2 && full.pixelsHigh == preview.pixelsHigh * 2)
    for x in [5, preview.pixelsWide - 5] {
        for y in [5, preview.pixelsHigh - 5] {
            let lhs = full.colorAt(x: x * 2, y: y * 2)!.usingColorSpace(.sRGB)!
            let rhs = preview.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
            precondition(abs(lhs.redComponent - rhs.redComponent) < 0.1 &&
                         abs(lhs.greenComponent - rhs.greenComponent) < 0.1 &&
                         abs(lhs.blueComponent - rhs.blueComponent) < 0.1, "EXIF orientation \(orientation)")
        }
    }
}
print("PASS all eight EXIF orientations match history at native resolution")
let pb = NSPasteboard.withUniqueName()
defer { pb.releaseGlobally() }
precondition(ImageStore.copyToClipboard(first, to: pb))
precondition(ImageStore.copyToClipboard(second, to: pb))
ImageStore.finishClipboardCopy()
precondition(pb.data(forType: .png) == ImageStore.pngData(from: second))
precondition(pb.data(forType: .tiff) != nil)
precondition(ImageStore.copyToClipboard(first, to: pb))
pb.clearContents()
pb.setString("new owner", forType: .string)
ImageStore.finishClipboardCopy()
precondition(pb.string(forType: .string) == "new owner" && pb.data(forType: .png) == nil)
precondition(!ImageStore.copyFileToClipboard(folder.appendingPathComponent("missing.mp4"), to: pb))
precondition(!ImageStore.copyFileToClipboard(directory, to: pb))
precondition(pb.string(forType: .string) == "new owner")
precondition(ImageStore.copyFileToClipboard(input, to: pb))
precondition(pb.string(forType: .fileURL) == input.absoluteString)
print("PASS Storage: drag files, video save, export formats and scales, pasteboard ownership")

// Several captures and exports may complete during the same clock tick.
let parallel = folder.appendingPathComponent("parallel")
try FileManager.default.createDirectory(at: parallel, withIntermediateDirectories: false)
DispatchQueue.concurrentPerform(iterations: 32) { index in
    let bytes = Data(repeating: UInt8(index), count: 4096)
    precondition(ImageStore.writeUniquely(bytes, in: parallel, name: "one-second", ext: "png") != nil)
}
let written = try FileManager.default.contentsOfDirectory(at: parallel, includingPropertiesForKeys: nil)
let payloads = try written.map { try Data(contentsOf: $0) }
precondition(written.count == 32 && written.allSatisfy { $0.pathExtension == "png" && !$0.lastPathComponent.hasPrefix(".") })
precondition(Set(payloads) == Set((0..<32).map { Data(repeating: UInt8($0), count: 4096) }))
print("PASS concurrent saves, 32 unique files and 32 intact payloads")
