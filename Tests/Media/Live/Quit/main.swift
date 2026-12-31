import AppKit

// Run the actual application delegate in an isolated bundle and quit during a pause.
let app = NSApplication.shared
guard CGPreflightScreenCaptureAccess() else {
    print("SKIP quit check: screen capture permission unavailable")
    exit(4)
}
let settings = Settings.shared
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
settings.setSaveFolder(folder)
precondition(settings.saveFolder.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path)
settings.showCursorInVideo = false
settings.scaleRetinaTo1x = true
settings.maxVideoHeight = 0
settings.openAfterRecording = false
for action in HotkeyAction.allCases {
    settings.setHotkey(HotkeyShortcut(keyCode: 0, modifiers: 0), for: action)
}
let recorder = ScreenRecorder()
let delegate = MainActor.assumeIsolated { AppDelegate(recorder: recorder) }
app.delegate = delegate
app.setActivationPolicy(.accessory)
let screen = NSScreen.screens.first!
let rect = CGRect(x: screen.visibleFrame.minX + 120, y: screen.visibleFrame.minY + 180, width: 256, height: 160)
let panel = NSPanel(contentRect: rect.insetBy(dx: -16, dy: -16), styleMask: [.nonactivatingPanel, .borderless],
                    backing: .buffered, defer: false)
panel.hidesOnDeactivate = false
panel.level = .statusBar
panel.backgroundColor = .blue
DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
    Task { @MainActor in
        panel.orderFrontRegardless()
        precondition(panel.frame.contains(rect))
        try await Task.sleep(nanoseconds: 300_000_000)
        try await recorder.start(rect: rect, screen: screen, mic: false, systemAudio: false, fps: 30,
                                 exceptingWindowNumber: panel.windowNumber)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        recorder.pause()
        try await Task.sleep(nanoseconds: 400_000_000)
        app.terminate(nil)
    }
}
app.run()
