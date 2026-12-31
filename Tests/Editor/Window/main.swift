import AppKit

let app = NSApplication.shared
let tmp = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let settings = Settings.shared
settings.setSaveFolder(tmp)
settings.copyToClipboard = false
settings.screenshotScaleTo1x = false
settings.screenshotFormat = .png
settings.lastTool = .text
settings.lastColor = .red

func expect(_ condition: @autoclosure () -> Bool, _ label: String) {
    if !condition() { print("FAIL: \(label)"); exit(1) }
}
func waitFor(_ predicate: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(6)
    while !predicate() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    return predicate()
}
func descendants(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(descendants)
}
let width = 800, height = 400
let bounds = CGRect(x: 0, y: 0, width: width, height: height)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func context() -> CGContext {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
              bytesPerRow: width*4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
func rgba(_ cg: CGImage) -> [UInt8] {
    let c = context()
    c.draw(cg, in: bounds)
    return Array(UnsafeBufferPointer(start: c.data!.assumingMemoryBound(to: UInt8.self), count: width*height*4))
}
let c = context()
c.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
c.fill(bounds)
c.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
c.fill(CGRect(x: 0, y: 0, width: width, height: 40))
let image = c.makeImage()!
let controller = EditorWindowController(image: image, scale: 2)
controller.present()
let window = controller.window!
window.contentView!.layoutSubtreeIfNeeded()
let views = descendants(window.contentView!)
let editor = views.compactMap { $0 as? EditorView }.first!
let done = views.compactMap { $0 as? HoverButton }.first { $0.toolTip == NSLocalizedString("Готово", comment: "") }!
// The previous floating buttons used to cover the last words of a caption.
for control in views.compactMap({ $0 as? HoverButton }) {
    let area = control.convert(control.bounds, to: editor)
    expect(!editor.bounds.intersects(area), "toolbar action covers the canvas")
}
let corner = CGPoint(x: editor.bounds.maxX - 40, y: editor.bounds.maxY - 30)
let hit = window.contentView!.hitTest(editor.convert(corner, to: nil))
expect(hit === editor, "bottom right remains clickable")
let anchor = CGPoint(x: editor.bounds.midX, y: editor.bounds.midY)
editor.zoom(by: 2, around: anchor)
editor.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: editor.convert(anchor, to: nil),
                  modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                  context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
let field = editor.subviews.compactMap { $0 as? NSTextField }.first!
let text = field.currentEditor() as! NSTextView
text.insertText("Название компании", replacementRange: text.selectedRange())

func clickDone() -> NSSavePanel {
    done.performClick(nil)
    expect(waitFor { window.attachedSheet is NSSavePanel }, "Done opens native save sheet")
    return window.attachedSheet as! NSSavePanel
}
clickDone().cancel(nil)
expect(waitFor { window.attachedSheet == nil }, "cancellation dismisses save sheet")
expect(window.isVisible, "cancellation retains editor")
let expected = rgba(editor.render()!)
let original = rgba(image)
let changed = stride(from: 0, to: expected.count, by: 4).filter { i in expected[i+1] != original[i+1] }
expect(changed.count > 100, "annotation survived cancelled sheet")
expect(changed.allSatisfy { i in
    let x = i / 4 % width, y = i / 4 / width
    return (width / 2 ..< width).contains(x) && (height / 2 ..< height / 2 + 40).contains(y)
}, "zoomed caption lies at image-space center")
let panel = clickDone()
expect(waitFor {
    panel.url?.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path ==
        tmp.resolvingSymlinksInPath().standardizedFileURL.path
}, "sheet destination is isolated")
let output = panel.url!
// Submit the native sheet result to the production completion handler. The system
// owns the Save button in a separate process.
window.endSheet(panel, returnCode: .OK)
expect(waitFor { !window.isVisible && FileManager.default.fileExists(atPath: output.path) }, "confirmed save writes PNG and closes editor")
let saved = ImageStore.cgImage(from: output)!
expect(saved.width == width && saved.height == height, "export has native pixel size")
expect(rgba(saved) == expected, "decoded PNG equals all canvas pixels")
print("PASS native Done, active zoomed text, cancel, .OK sheet response and \(width)×\(height) PNG; \(changed.count) caption pixels")
