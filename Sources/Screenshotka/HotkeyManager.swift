import AppKit
import Carbon.HIToolbox

/// Регистрирует глобальные горячие клавиши через Carbon.
final class HotkeyManager {
    private static let signature = OSType(0x53534b59) // SSKY
    private struct Registered { var ref: EventHotKeyRef? }

    private var handlers: [UInt32: () -> Void] = [:]
    private var registered: [Registered] = []
    private var eventHandler: EventHandlerRef?
    private var counter: UInt32 = 1

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { (_, eventRef, userData) -> OSStatus in
            guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
            let mgr = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            var hkID = EventHotKeyID()
            let status = GetEventParameter(eventRef, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            guard status == noErr, hkID.signature == HotkeyManager.signature,
                  mgr.handlers[hkID.id] != nil else { return OSStatus(eventNotHandledErr) }
            // Между отправкой и обработкой сочетание могло быть отключено.
            let id = hkID.id
            DispatchQueue.main.async { [weak mgr] in mgr?.handlers[id]?() }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec,
                            Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }

    /// keyCode — виртуальный код (kVK_*), modifiers — карбоновые флаги (cmdKey и т.п.).
    @discardableResult
    func register(keyCode: Int, modifiers: Int, handler: @escaping () -> Void) -> Bool {
        guard eventHandler != nil, HotkeyShortcut(keyCode: keyCode, modifiers: modifiers).isUsable else { return false }
        let code = UInt32(keyCode), flags = UInt32(modifiers)
        let id = counter
        counter += 1
        handlers[id] = handler
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(code, flags, hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr {
            registered.append(Registered(ref: ref))
            return true
        }
        handlers[id] = nil
        return false
    }

    func unregisterAll() {
        for item in registered {
            if let ref = item.ref { UnregisterEventHotKey(ref) }
        }
        registered.removeAll()
        handlers.removeAll()
    }

    deinit {
        unregisterAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }
}
