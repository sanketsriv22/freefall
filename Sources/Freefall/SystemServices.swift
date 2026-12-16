#if os(macOS)
import AppKit
import Carbon.HIToolbox
import Security

// MARK: - Global hotkey

/// A system-wide shortcut registered with Carbon (works without Accessibility permission).
final class HotKey {
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var handlerInstalled = false

    private let id: UInt32
    private var reference: EventHotKeyRef?

    init?(keyCode: UInt32, modifiers: UInt32, id: UInt32 = 1, handler: @escaping () -> Void) {
        self.id = id
        Self.installHandlerIfNeeded()
        Self.handlers[id] = handler
        let hotKeyID = EventHotKeyID(signature: OSType(0x4652_4545), id: id)
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &reference)
        if status != noErr {
            return nil
        }
    }

    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        Self.handlers[id] = nil
    }

    private static func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            if status == noErr { HotKey.handlers[hotKeyID.id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

// MARK: - Esc Esc to stop

/// Calls `onDoubleEscape` when the user presses Esc twice within a second, in any app.
final class EscWatcher {
    var onDoubleEscape: (() -> Void)?
    private var monitors: [Any] = []
    private var lastPress = Date.distantPast

    func start() {
        guard monitors.isEmpty else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            self?.handle(event)
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            self?.handle(event)
            return event
        }) {
            monitors.append(local)
        }
    }

    /// Monitors registered before Accessibility was granted never fire, so re-register before each task.
    func restart() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        start()
    }

    private func handle(_ event: NSEvent) {
        guard event.keyCode == 53, !event.isARepeat else { return }
        // Ignore Escape presses Freefall itself typed.
        if let cgEvent = event.cgEvent, cgEvent.getIntegerValueField(.eventSourceUserData) == InputController.eventTag {
            return
        }
        let now = Date()
        if now.timeIntervalSince(lastPress) < 1.0 {
            lastPress = .distantPast
            onDoubleEscape?()
        } else {
            lastPress = now
        }
    }
}

// MARK: - Permissions

enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }

    static func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() {
            openPrivacyPane("Privacy_ScreenCapture")
        }
    }

    static func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - API key storage

enum Keychain {
    private static let service = "Freefall"
    private static let account = "openrouter-api-key"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// The saved OpenRouter key, falling back to $OPENROUTER_API_KEY (handy with `swift run`).
    static var apiKey: String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty
        {
            return key
        }
        let environment = ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"] ?? ""
        return environment.isEmpty ? nil : environment
    }

    @discardableResult
    static func setAPIKey(_ key: String) -> Bool {
        SecItemDelete(baseQuery as CFDictionary)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        var item = baseQuery
        item[kSecValueData as String] = Data(trimmed.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
#endif
