import AppKit

/// Обратный отсчёт перед началом записи (3 · 2 · 1). Esc — отмена.
final class CountdownOverlay {
    private var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")
    private var value: Int
    private let completion: () -> Void
    private let onCancel: (() -> Void)?
    private var timer: Timer?
    private var keyMonitor: Any?
    private var finished = false

    /// Показывает отсчёт на экране и вызывает completion по завершении (или onCancel по Esc).
    static func run(on screen: NSScreen, from: Int,
                    onCancel: (() -> Void)? = nil,
                    completion: @escaping () -> Void) {
        Self.active?.cancel()
        let o = CountdownOverlay(on: screen, from: from, onCancel: onCancel, completion: completion)
        // удерживаем до завершения
        Self.active = o
    }
    private static var active: CountdownOverlay?

    private init(on screen: NSScreen, from: Int, onCancel: (() -> Void)?, completion: @escaping () -> Void) {
        self.value = from
        self.onCancel = onCancel
        self.completion = completion

        let size: CGFloat = 140
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        p.isOpaque = false
        p.backgroundColor = .clear
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let card = NSView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(white: 0, alpha: 0.72).cgColor
        card.layer?.cornerRadius = 28
        card.layer?.cornerCurve = .continuous

        label.frame = card.bounds
        label.alignment = .center
        label.font = .systemFont(ofSize: 84, weight: .semibold)
        label.textColor = .white
        label.stringValue = "\(from)"
        card.addSubview(label)
        p.contentView = card

        let vf = screen.frame
        p.setFrameOrigin(NSPoint(x: vf.midX - size/2, y: vf.midY - size/2))
        p.orderFrontRegardless()
        self.panel = p

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Esc — отмена отсчёта
                self?.cancel()
                return nil
            }
            return event
        }

        let t = Timer(timeInterval: 0.7, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    deinit {
        cleanup()
    }

    private func cleanup() {
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func cancel() {
        guard !finished else { return }
        finished = true
        let cancelled = onCancel
        cleanup()
        if CountdownOverlay.active === self { CountdownOverlay.active = nil }
        cancelled?()
    }

    private func tick() {
        guard !finished else { return }
        value -= 1
        if value <= 0 {
            finished = true
            let done = completion
            cleanup()
            if CountdownOverlay.active === self { CountdownOverlay.active = nil }
            done()
        } else {
            label.stringValue = "\(value)"
        }
    }
}
