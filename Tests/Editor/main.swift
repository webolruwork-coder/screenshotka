import AppKit

// Drive the real AppKit canvas with coordinates measured from the top left.
let app = NSApplication.shared
let width = 480
let height = 260
let box = CGRect(x: 0, y: 0, width: width, height: height)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func context() -> CGContext {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
              bytesPerRow: width * 4, space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
let ctx = context()
ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
ctx.fill(box)
ctx.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
for x in stride(from: 40, to: 110, by: 4) {
    ctx.fill(CGRect(x: x, y: 0, width: 2, height: height))
}
let base = ctx.makeImage()!
let view = EditorView(image: base)
let window = NSWindow(contentRect: box, styleMask: [.titled], backing: .buffered, defer: false)
window.contentView = view
window.makeKeyAndOrderFront(nil)
view.layout()
view.strokeColor = .red
var failures = [String]()
var checks = 0
func check(_ result: Bool, _ label: String) {
    checks += 1
    if !result { failures.append(label); print("FAIL:", label) }
}
func pixels(_ image: CGImage) -> [UInt8] {
    let c = context()
    c.draw(image, in: box)
    return Array(UnsafeBufferPointer(start: c.data!.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
}
func pixel(_ bytes: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
    let i = (width * y + x) * 4
    return Array(bytes[i ..< i + 4])
}
func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, shift: Bool = false) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: view.convert(CGPoint(x: x, y: y), to: nil),
                       modifierFlags: shift ? .shift : [], timestamp: 0, windowNumber: window.windowNumber,
                       context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
}
func stroke(_ tool: ToolKind, from start: CGPoint, via mid: CGPoint?, to end: CGPoint, shift: Bool = false) {
    view.tool = tool
    view.mouseDown(with: mouse(.leftMouseDown, start.x, start.y))
    if let mid { view.mouseDragged(with: mouse(.leftMouseDragged, mid.x, mid.y, shift: shift)) }
    view.mouseUp(with: mouse(.leftMouseUp, end.x, end.y, shift: shift))
}
let from = CGPoint(x: 20, y: 30)
let middle = CGPoint(x: 45, y: 35)
let end = CGPoint(x: 105, y: 100)
let original = pixels(base)
for tool in ToolKind.allCases where tool != .text {
    stroke(tool, from: from, via: end, to: end)
    let edit = pixels(view.render()!)
    check(pixel(edit, 5, 5) == pixel(original, 5, 5) && pixel(edit, 450, 255) == pixel(original, 450, 255), "\(tool) original orientation")
    check(edit != original, "\(tool) visible change")
    view.undo(nil)
    check(view.render() === base, "\(tool) undo")
    view.redo(nil)
    check(pixels(view.render()!) == edit, "\(tool) redo")
    view.clearAll()
}
stroke(.pen, from: from, via: nil, to: from)
check(pixel(pixels(view.render()!), 20, 30) == [255, 0, 0, 255], "single pencil dot at cursor")
view.clearAll()
for tool in [ToolKind.line, .pen] {
    stroke(tool, from: from, via: middle, to: end)
    check(pixel(pixels(view.render()!), 104, 99) == [255, 0, 0, 255], "\(tool) released endpoint")
    view.clearAll()
}
stroke(.rect, from: CGPoint(x: 140, y: 30), via: nil, to: CGPoint(x: 200, y: 40), shift: true)
let square = pixels(view.render()!)
check(pixel(square, 170, 90) == [255, 0, 0, 255], "Shift constrains rectangle at release")
view.clearAll()
func clickText(_ x: CGFloat, _ y: CGFloat) -> NSTextField {
    view.tool = .text
    view.mouseDown(with: mouse(.leftMouseDown, x, y))
    return view.subviews.compactMap { $0 as? NSTextField }.first!
}
func replaceText(_ field: NSTextField, with text: String) {
    let editor = field.currentEditor() as! NSTextView
    editor.selectAll(nil)
    editor.insertText(text, replacementRange: editor.selectedRange())
}
let caption = "Название компании"
replaceText(clickText(25, 30), with: caption)
let initialCaption = pixels(view.render()!)
check(stride(from: 0, to: initialCaption.count, by: 4).contains { i in
    let x = i / 4 % width
    let y = i / 4 / width
    return (25..<200).contains(x) && (30..<65).contains(y) && Array(initialCaption[i..<i+3]) == [255, 0, 0]
}, "caption is drawn inside its top-left hit region")
view.strokeColor = .blue
let captionField = clickText(80, 48)
check(captionField.stringValue == caption && captionField.textColor == .red, "reopen Cyrillic caption and color")
replaceText(captionField, with: "Компания")
let changedCaption = pixels(view.render()!)
check(initialCaption != changedCaption, "caption changed")
view.undo(nil)
check(pixels(view.render()!) == initialCaption, "restore old caption")
view.redo(nil)
check(pixels(view.render()!) == changedCaption, "redo caption")
view.zoom(by: 2, around: CGPoint(x: 25, y: 30))
check(clickText(75, 58).stringValue == "Компания", "reopen after zoom")
view.resetZoom()
let anchor = clickText(78, 48)
let beforeResize = anchor.frame.origin
window.setContentSize(NSSize(width: width + 140, height: height + 80))
view.layoutSubtreeIfNeeded()
check(anchor.frame.minX == beforeResize.x + 70 && anchor.frame.minY == beforeResize.y + 40, "text field follows canvas on resize")

let textView = anchor.currentEditor() as! NSTextView
replaceText(anchor, with: "Отмена")
textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
check(!view.subviews.contains(anchor), "Escape closes active field")
check(pixels(view.render()!) == changedCaption, "Escape restores original caption")
window.setContentSize(box.size)
view.layoutSubtreeIfNeeded()
var undoEnabled = view.canUndo
view.onChange = { undoEnabled = view.canUndo }
let active = clickText(78, 48)
check(!undoEnabled, "toolbar disables canvas undo while a caption opens")
view.undo(nil)
check(active.superview === view, "empty text undo does not remove a canvas edit")
if active.superview === view {
    replaceText(active, with: "Правка")
    check(undoEnabled, "toolbar enables undo after typing")
    view.undo(nil)
    check(active.currentEditor()?.string == "Компания", "undo letters in active caption")
    view.redo(nil)
    check(active.currentEditor()?.string == "Правка", "redo letters in active caption")
}
// Use real hit testing. Calling mouseDown directly hides a field intercepting
// a neighbouring caption behind its unused width.
view.clearAll()
view.strokeColor = .red
replaceText(clickText(150, 10), with: "Справа")
_ = view.render()
replaceText(clickText(30, 10), with: "Я")
_ = view.render()
_ = clickText(36, 24)
let neighbor = mouse(.leftMouseDown, 174, 24)
let target = view.hitTest(neighbor.locationInWindow)
check(target === view, "other caption is clickable beside active short label")
if target === view {
    target?.mouseDown(with: neighbor)
    let reopened = view.subviews.compactMap { $0 as? NSTextField }.first
    check(reopened?.stringValue == "Справа", "direct switch from one caption to another")
}
view.clearAll()
let edge = clickText(CGFloat(width - 1), CGFloat(height - 1))
replaceText(edge, with: caption)
check(view.bounds.contains(edge.frame), "active text field stays inside bottom right corner")
let edgePixels = pixels(view.render()!)
let ink = stride(from: 0, to: edgePixels.count, by: 4).filter { i in
    edgePixels[i] == 255 && edgePixels[i+1] == 0 && edgePixels[i+2] == 0
}
check(ink.count > 200, "caption at the bottom right is included in the exported image")
if let i = ink.first {
    let edgeLabel = clickText(CGFloat(i / 4 % width), CGFloat(i / 4 / width))
    check(edgeLabel.stringValue == caption, "caption at the edge reopens at its rendered coordinates")
    replaceText(edgeLabel, with: "")
    check(view.render() === base, "empty caption removes only that annotation")
    view.undo(nil)
    check(pixels(view.render()!) == edgePixels, "undo recovers the removed caption")
}
view.clearAll()
// Exercise filter unavailability without disabling Core Image on the machine.
let blur = Annotation(kind: .blur, color: .white, lineWidth: 6)
blur.start = from
blur.end = end
let fallback = context()
fallback.draw(base, in: box)
fallback.translateBy(x: 0, y: CGFloat(height))
fallback.scaleBy(x: 1, y: -1)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: fallback, flipped: true)
blur.draw { nil }
NSGraphicsContext.restoreGraphicsState()
let hidden = pixels(fallback.makeImage()!)
check(pixel(hidden, 44, 44) == [0, 0, 0, 255], "filter failure still covers selected pixels")
check(pixel(hidden, 5, 5) == pixel(original, 5, 5), "filter fallback confined to selection")
if !failures.isEmpty { exit(1) }
print("PASS \(checks) checks: editor tools, export orientation, caption editing, mouse geometry and undo/redo")
