import AppKit
import Carbon.HIToolbox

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

check(!HotkeyShortcut(keyCode: -1, modifiers: Int(cmdKey)).isUsable, "invalid shortcut also hidden in menu")
check(!HotkeyShortcut(keyCode: kVK_F19, modifiers: 0).isUsable, "disabled shortcut stays unregistered")
// Dispatch only to this test application's Carbon target. No system key presses.
func dispatchShortcut(signature: UInt32) {
    var event: EventRef?
    let created = CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
    precondition(created == noErr)
    defer { ReleaseEvent(event) }
    var key = EventHotKeyID(signature: signature, id: 1)
    precondition(SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    MemoryLayout<EventHotKeyID>.size, &key) == noErr)
    _ = SendEventToEventTarget(event, GetApplicationEventTarget())
}
let mods = Int(cmdKey | optionKey | shiftKey | controlKey)
var fired = 0
if manager.register(keyCode: kVK_F19, modifiers: mods, handler: { fired += 1 }) {
    dispatchShortcut(signature: 0x46414b45)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    check(fired == 0, "foreign Carbon event ignored")
    dispatchShortcut(signature: 0x53534b59)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    check(fired == 1, "registered Carbon event delivered once")
    dispatchShortcut(signature: 0x53534b59)
    manager.unregisterAll()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    check(fired == 1, "queued event cancelled on unregister")
} else {
    print("SKIP dedicated Carbon test shortcut unavailable")
}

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

// A browser's fixed header and footer can leave less overlap than a whole
// matching band. Its scrollbar also changes independently from the page.
func browserFrame(_ top: Int, _ count: Int) -> CGImage {
    var rows = Array(data[(top * width)..<((top + count) * width)])
    for y in 0..<count {
        if y < 22 || y >= count - 15 {
            rows.replaceSubrange((y * width)..<((y + 1) * width), with: repeatElement(240, count: width))
        }
        rows[y * width + width - 2] = UInt8((top + y) % 256)
    }
    return frame(0, count, pixels: rows)
}
let pages = [0, 72, 144, 145].map { browserFrame($0, height) }
let longPage = GrayBuf(join(pages))
let fullPage = GrayBuf(browserFrame(0, height + 145))
check(longPage.h == fullPage.h && longPage.px.indices.allSatisfy {
    $0 % width >= width - 2 || abs(Int(longPage.px[$0]) - Int(fullPage.px[$0])) <= 2
}, "browser header, footer and moving scrollbar with one-pixel tail")
let fineLine = data.enumerated().map { index, value in index % width == 19 ? 215 + value % 10 : 240 }
check(GrayBuf(frame(0, height, pixels: fineLine)).match(to: GrayBuf(frame(5, height, pixels: fineLine))).shift == 5,
      "one-pixel-wide content on an odd column")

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

// A new file may occupy the same history path, even with the same timestamp.
let replacement = folder.appendingPathComponent("replacement.tmp")
try Data("new image".utf8).write(to: replacement)
let firstEntry = entries[0]
try FileManager.default.setAttributes([.modificationDate: firstEntry.modDate], ofItemAtPath: replacement.path)
try FileManager.default.removeItem(at: firstEntry.url)
try FileManager.default.moveItem(at: replacement, to: firstEntry.url)
let newEntry = HistoryEntry.load(from: folder).first { $0.url == firstEntry.url }!
check(newEntry != firstEntry, "a replacement at the same path is a distinct history item")
let panel = HistoryPanel()
panel.reload(from: folder)
let endTime = Date(timeIntervalSinceNow: 3)
while panel.filtered().isEmpty && Date() < endTime {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
}
check(panel.filtered().count == 2, "asynchronous history load")
check(!firstEntry.isCurrent && newEntry.isCurrent, "stale history entry cannot act on replacement")
let otherFolder = folder.appendingPathComponent("folder.png")
panel.reload(from: otherFolder)
check(panel.filtered().isEmpty, "old folder hidden before asynchronous reload")
panel.reload(from: folder)
while panel.filtered().isEmpty && Date() < endTime {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
}
check(panel.filtered().count == 2, "most recent folder wins concurrent reloads")
panel.orderOut(nil)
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
// A desktop save dialog can be open longer than the six-second preview timer.
let saving = PreviewPanel(image: first, dragURL: folder.appendingPathComponent("new.PNG"))
let save = buttons(saving.contentView!).first { $0.toolTip == NSLocalizedString("Сохранить", comment: "") }!
var saveCompletions = [() -> Void]()
var dismissed = false
saving.onSave = { saveCompletions.append($0) }
saving.onClose = { dismissed = true }
save.performClick(nil)
save.performClick(nil)
check(saveCompletions.count == 1, "one save dialog per preview")
RunLoop.main.run(until: Date(timeIntervalSinceNow: 6.15))
check(!dismissed, "preview stays available through slow save or cancellation")
saveCompletions.first?()
saving.orderOut(nil)
if failures > 0 { throw NSError(domain: "CaptureTests", code: failures) }
