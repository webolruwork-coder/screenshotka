import AppKit
import ImageIO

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

let a = ImageStore.dragFile(for: first, in: folder)!
defer { try? FileManager.default.removeItem(at: a) }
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
print("PASS Storage: drag files, video save, export formats and scales, pasteboard ownership")
