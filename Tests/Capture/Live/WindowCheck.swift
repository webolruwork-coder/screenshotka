import AppKit

// Run explicitly in a GUI session. No permission prompts, screen images are never saved.
@main
struct WindowCheck {
    @MainActor static func main() async throws {
        guard CGPreflightScreenCaptureAccess() else {
            print("SKIP live capture: screen access has not been granted")
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let frame = CGRect(x: 80, y: 80, width: 240, height: 160)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.backgroundColor = .red
        window.hasShadow = true
        let blue = NSView(frame: CGRect(x: 120, y: 0, width: 120, height: 160))
        blue.wantsLayer = true
        blue.layer?.backgroundColor = NSColor.blue.cgColor
        window.contentView?.addSubview(blue)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        window.displayIfNeeded()
        try await Task.sleep(nanoseconds: 300_000_000)
        let id = CGWindowID(window.windowNumber)
        for shadow in [false, true] {
            let image = try await ScreenCapturer.capture(windowID: id, scale: window.backingScaleFactor, includeShadow: shadow)
            let width = Int(frame.width * window.backingScaleFactor)
            let height = Int(frame.height * window.backingScaleFactor)
            precondition(shadow ? image.width >= width && image.height >= height : image.width == width && image.height == height)
            let bitmap = NSBitmapImageRep(cgImage: image)
            func sample(_ x: Int) -> NSColor { bitmap.colorAt(x: x, y: image.height / 2)!.usingColorSpace(.sRGB)! }
            let left = sample(image.width / 2 - width / 4), right = sample(image.width / 2 + width / 4)
            // The display profile changes exact RGB values in ScreenCaptureKit.
            precondition(left.redComponent > 0.75 && left.blueComponent < 0.35 && left.alphaComponent > 0.9)
            precondition(right.blueComponent > 0.75 && right.redComponent < 0.35 && right.alphaComponent > 0.9)
            print("PASS ScreenCaptureKit test window: shadow=\(shadow), pixels=\(image.width)x\(image.height), left red/right blue")
        }
    }
}
