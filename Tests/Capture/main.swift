import AppKit

var failures = 0
func check(_ condition: Bool, _ name: String) {
    print(condition ? "PASS" : "FAIL", name)
    if !condition { failures += 1 }
}

func window(_ id: CGWindowID, _ pid: pid_t, _ x: Int) -> WindowInfo {
    let frame = CGRect(x: x, y: 0, width: 40, height: 40)
    return WindowInfo(id: id, pid: pid, frameCocoa: frame, area: 1600)
}

let rect = CGRect(x: 0, y: 0, width: 200, height: 50)
let front = window(1, 101, 0), other = window(2, 102, 120), back = window(3, 101, 125)
check(ScreenCapturer.activationWouldRaise(pid: 101, into: rect, windows: [front, other, back]), "background window would cover another app")
check(!ScreenCapturer.activationWouldRaise(pid: 101, into: rect, windows: [other, front]), "disjoint windows")
check(!ScreenCapturer.activationWouldRaise(pid: 101, into: rect, windows: [back, other]), "frontmost window")

let app = NSApplication.shared
let screen = NSScreen.screens.first!
let size = CGRect(x: 0, y: 0, width: 300, height: 200)
func selection(mode: SelectionView.Mode, down: CGPoint, drag: CGPoint?, up: CGPoint) -> SelectionResult? {
    let win = NSWindow(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: false)
    let view = SelectionView(frame: size, screen: screen, mode: mode)
    win.contentView = view
    var result: SelectionResult?
    view.onResult = { result = $0 }
    func mouse(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [],
                           timestamp: 0, windowNumber: win.windowNumber, context: nil,
                           eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    view.mouseDown(with: mouse(.leftMouseDown, down))
    if let drag { view.mouseDragged(with: mouse(.leftMouseDragged, drag)) }
    view.mouseUp(with: mouse(.leftMouseUp, up))
    return result
}
let start = CGPoint(x: 270, y: 150)
if case let .area(global, _) = selection(mode: .area, down: start, drag: nil, up: CGPoint(x: 290, y: 170)) {
    check(global.size == CGSize(width: 20, height: 20), "mouse-up supplies the final position")
} else { check(false, "mouse-up supplies the final position") }
if case let .videoArea(global, _) = selection(mode: .video, down: start, drag: CGPoint(x: 340, y: 230),
                                              up: CGPoint(x: 350, y: 240)) {
    check(global.size == CGSize(width: 30, height: 50), "selection clipped to originating display")
} else { check(false, "selection clipped to originating display") }
if case .cancelled = selection(mode: .area, down: start, drag: CGPoint(x: 290, y: 150),
                               up: CGPoint(x: 290, y: 150)) { check(true, "zero-height selection") } else { check(false, "zero-height selection") }
if case let .videoArea(global, _) = selection(mode: .video, down: start, drag: nil, up: start) {
    check(global == screen.frame, "video click selects the whole display")
} else { check(false, "video click selects the whole display") }

let manager = HotkeyManager()
check(!manager.register(keyCode: -1, modifiers: 512, handler: {}), "invalid persisted hotkey code")
check(!manager.register(keyCode: 20, modifiers: Int.max, handler: {}), "invalid persisted modifiers")

// Независимый синтетический документ с уникальным отпечатком каждой строки.
let width = 64, height = 120
var seed: UInt64 = 171
var data = [UInt8]()
for _ in 0..<(width * height * 3) {
    seed = seed &* 6364136223846793005 &+ 1
    data.append(UInt8(truncatingIfNeeded: seed >> 48))
}
func frame(_ top: Int, _ count: Int, pixels: [UInt8] = data, footer: Int = 0) -> CGImage {
    var rows = Array(pixels[(top * width)..<((top + count) * width)])
    rows.replaceSubrange(((count - footer) * width)..<rows.count, with: repeatElement(255, count: footer * width))
    let slice = Data(rows)
    return CGImage(width: width, height: count, bitsPerComponent: 8, bitsPerPixel: 8,
                   bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                   provider: CGDataProvider(data: slice as CFData)!, decode: nil, shouldInterpolate: false,
                   intent: .defaultIntent)!
}
let first = frame(0, height)
let gray = GrayBuf(first)
for shift in [0, 1, 5, 85] {
    check(gray.match(to: GrayBuf(frame(shift, height))).shift == shift, "scroll offset \(shift) px")
}
// Разреженная разметка: средняя разница кадра меньше одной градации серого.
let sparseData = data.enumerated().map { index, value in index % width == 18 ? 220 + (value % 20) : 240 }
check(GrayBuf(frame(0, height, pixels: sparseData)).match(to: GrayBuf(frame(5, height, pixels: sparseData))).shift == 5,
      "sparse low-contrast scroll")
let frames = [first, frame(85, height), frame(90, height)]
func join(_ frames: [CGImage]) -> CGImage {
    let matches = zip(frames, frames.dropFirst()).map { GrayBuf($0).match(to: GrayBuf($1)) }
    return ScrollingCapture.stitch(frames, matches: matches)
}
let joined = join(frames)
let grayJoined = GrayBuf(joined)
check(grayJoined.w == width && grayJoined.h == height + 90, "stitched dimensions")
let expected = GrayBuf(frame(0, height + 90))
check(zip(grayJoined.px, expected.px).allSatisfy { abs(Int($0) - Int($1)) <= 2 }, "stitched pixels including the last five rows")

let withFooter = [0, 85, 90].map { frame($0, height, footer: 17) }
let footerMatch = GrayBuf(withFooter[0]).match(to: GrayBuf(withFooter[1]))
check(footerMatch.shift == 85 && footerMatch.footer == 17, "scroll with stationary footer")
let joinedFooter = GrayBuf(join(withFooter))
let expectedFooter = GrayBuf(frame(0, height + 90, footer: 17))
check(joinedFooter.h == expectedFooter.h && zip(joinedFooter.px, expectedFooter.px).allSatisfy { abs(Int($0) - Int($1)) <= 2 },
      "stationary footer appears once, after the last source row")

let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: folder) }
for (n, name) in ["new.PNG", "old.mov", "notes.txt", ".hidden.jpg"].enumerated() {
    let file = folder.appendingPathComponent(name)
    try Data().write(to: file)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(100 - n))], ofItemAtPath: file.path)
}
try FileManager.default.createDirectory(at: folder.appendingPathComponent("folder.png"), withIntermediateDirectories: false)
let entries = HistoryEntry.load(from: folder)
check(entries.map(\.url.lastPathComponent) == ["new.PNG", "old.mov"], "history sorts supported regular files")
check(entries.map(\.kind) == [.screenshot, .video], "history image/video classification")

let preview = PreviewPanel(image: first, initiallyPinned: true, dragURL: folder.appendingPathComponent("new.PNG"))
func buttons(_ view: NSView) -> [HoverButton] {
    view.subviews.compactMap { $0 as? HoverButton } + view.subviews.flatMap(buttons)
}
let copyButton = buttons(preview.contentView!).first { $0.title == NSLocalizedString("Копировать", comment: "") }!
preview.onCopy = { false }
copyButton.onAction?()
check(copyButton.title == NSLocalizedString("Копировать", comment: ""), "failed copy keeps the preview action available")
preview.onCopy = { true }
copyButton.onAction?()
check(copyButton.accessibilityLabel() == NSLocalizedString("Скопировано", comment: ""), "successful copy confirms the result")
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.9))
check(copyButton.isEnabled && copyButton.title == NSLocalizedString("Копировать", comment: ""), "pinned preview supports a second copy")
preview.orderOut(nil)
if failures > 0 { throw NSError(domain: "CaptureTests", code: failures) }
