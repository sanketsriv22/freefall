#if os(macOS)
import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let state = AppState()
    private let speech = SpeechInput()
    private let escWatcher = EscWatcher()
    private var panel: CommandPanel!
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?
    private var settingsWindow: NSWindow?
    /// The app to give focus back to after the user answers a question mid-task.
    private var resumeApp: NSRunningApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        installStatusItem()
        buildPanel()
        wireState()

        // ⌃⌥⌘Space: ⌃Space/⌃⌥Space switch input sources and ⌥⌘Space opens Finder search by default.
        hotKey = HotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey | cmdKey)) { [weak self] in
            self?.hotKeyPressed()
        }
        if hotKey == nil {
            NSLog("Freefall: could not register ⌃⌥⌘Space; another app may be using it.")
        }

        escWatcher.onDoubleEscape = { [weak self] in self?.state.stop() }
        escWatcher.start()

        if Keychain.apiKey == nil || !Permissions.accessibility || !Permissions.screenRecording {
            showSettings()
        }
        showPanel()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: Setup

    private func buildPanel() {
        panel = CommandPanel()
        let view = CommandView(
            state: state, speech: speech,
            onSize: { [weak self] size in self?.panel.fit(to: size) },
            onSettings: { [weak self] in self?.showSettings() },
            onDismiss: { [weak self] in self?.hidePanel() })
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        panel.contentView = hosting
    }

    private func wireState() {
        state.openSettings = { [weak self] in self?.showSettings() }
        state.onRunningChanged = { [weak self] running in self?.runningChanged(running) }
        state.onNeedsAttention = { [weak self] needed in self?.attentionChanged(needed) }
        speech.onPartial = { [weak self] text in self?.state.input = text }
        speech.onFinal = { [weak self] text in
            guard let self else { return }
            self.state.input = text
            self.state.submit()
        }
        speech.onError = { [weak self] message in
            self?.state.input = ""
            NSSound.beep()
            NSLog("Freefall speech: \(message)")
            self?.showAlert(message)
        }
    }

    private func installStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "cursorarrow.rays", accessibilityDescription: "Freefall")
        let menu = NSMenu()
        menu.addItem(item("Show Freefall  ⌃⌥⌘Space", #selector(togglePanel)))
        menu.addItem(item("Stop Task", #selector(stopTask)))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(openSettingsWindow), key: ","))
        menu.addItem(.separator())
        menu.addItem(item("Quit Freefall", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
        statusItem.menu = menu
    }

    private func item(_ title: String, _ action: Selector, key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target ?? self
        return item
    }

    /// Accessory apps have no menu bar, but text fields still need Edit shortcuts (⌘V for the API key).
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Freefall", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    // MARK: Panel

    @objc private func togglePanel() {
        if panel.isVisible { hidePanel() } else { showPanel() }
    }

    @objc private func stopTask() { state.stop() }

    @objc private func openSettingsWindow() { showSettings() }

    private func hotKeyPressed() {
        if state.isRunning {
            state.stop()
        } else if panel.isVisible && panel.isKeyWindow {
            hidePanel()
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        let frontmost = NSWorkspace.shared.frontmostApplication
        let isSelf = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        state.previousApp = isSelf ? nil : frontmost
        if !panel.isVisible {
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: visible.midX - panel.frame.width / 2, y: visible.minY + 48))
            }
        }
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1
        panel.makeKeyAndOrderFront(nil)
        state.focusRequest += 1
    }

    private func hidePanel() {
        speech.finish(submit: false)
        panel.orderOut(nil)
        state.clear()
    }

    /// While a task runs the panel becomes see-through and click-through, so it never blocks
    /// what the model is clicking, and keyboard focus goes back to the user's app.
    private func runningChanged(_ running: Bool) {
        if running {
            escWatcher.restart()
            panel.ignoresMouseEvents = true
            panel.alphaValue = 0.85
            handFocus(to: state.previousApp)
        } else {
            panel.ignoresMouseEvents = false
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    private func attentionChanged(_ needed: Bool) {
        if needed {
            resumeApp = NSWorkspace.shared.frontmostApplication
            panel.ignoresMouseEvents = false
            panel.alphaValue = 1
            panel.makeKeyAndOrderFront(nil)
            NSSound(named: "Glass")?.play()
            state.focusRequest += 1
        } else if state.isRunning {
            panel.ignoresMouseEvents = true
            panel.alphaValue = 0.85
            handFocus(to: resumeApp ?? state.previousApp)
        }
    }

    /// Give keyboard focus back to another app while keeping the panel on screen.
    private func handFocus(to app: NSRunningApplication?) {
        panel.orderOut(nil)
        if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            _ = app.activate(options: [])
        } else {
            // Settings may have made Freefall the active app; step aside so keystrokes go elsewhere.
            NSApp.deactivate()
        }
        panel.orderFrontRegardless()
    }

    // MARK: Settings

    private func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.title = "Freefall Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func showAlert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Freefall"
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }
}
#endif
