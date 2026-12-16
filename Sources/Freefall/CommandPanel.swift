#if os(macOS)
import AppKit
import FreefallCore
import SwiftUI

/// A floating, non-activating panel: it takes typing without pulling focus away from the user's app.
final class CommandPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 460, height: 120),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Resize to the SwiftUI content, keeping the bottom edge where it is (the panel grows upward).
    func fit(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        var frame = self.frame
        frame.size = NSSize(width: ceil(size.width), height: ceil(size.height))
        setFrame(frame, display: true)
    }
}

private struct LogHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct SizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

struct CommandView: View {
    @ObservedObject var state: AppState
    @ObservedObject var speech: SpeechInput
    var onSize: (CGSize) -> Void
    var onSettings: () -> Void
    var onDismiss: () -> Void

    @FocusState private var inputFocused: Bool
    @FocusState private var answerFocused: Bool
    @State private var logHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if !state.entries.isEmpty { log }
            if let question = state.pendingQuestion {
                questionBox(question)
            } else if let action = state.pendingConfirmation {
                confirmationBox(action)
            }
            inputRow
            footer
        }
        .padding(14)
        .frame(width: 460)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in Color.clear.preference(key: SizeKey.self, value: proxy.size) })
        .onPreferenceChange(SizeKey.self) { size in onSize(size) }
        .onReceive(state.$focusRequest) { _ in
            if state.pendingQuestion != nil { answerFocused = true } else { inputFocused = true }
        }
        .onExitCommand { if !state.isRunning { onDismiss() } }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "cursorarrow.rays")
                .foregroundStyle(state.isRunning ? Color.accentColor : Color.secondary)
                .symbolEffect(.pulse, isActive: state.isRunning)
            Text("Freefall").font(.headline)
            Spacer()
            if state.isRunning { ProgressView().controlSize(.small) }
            Text(state.status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 230, alignment: .trailing)
        }
    }

    /// Grows with its content up to 240 pt, then scrolls. The height is measured and set
    /// explicitly because the panel lays out at its ideal size.
    private var log: some View {
        ScrollViewReader { proxy in
            ScrollView {
                logRows.background(GeometryReader { geometry in
                    Color.clear.preference(key: LogHeightKey.self, value: geometry.size.height)
                })
            }
            .frame(height: min(max(logHeight, 20), 240))
            .onPreferenceChange(LogHeightKey.self) { height in logHeight = height }
            .onAppear { scrollToEnd(proxy) }
            .onChange(of: state.entries.count) { _, _ in scrollToEnd(proxy) }
        }
    }

    private var logRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(state.entries) { entry in
                EntryRow(entry: entry).id(entry.id)
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        if let last = state.entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
    }

    private func questionBox(_ question: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(question, systemImage: "questionmark.bubble.fill")
                .foregroundStyle(.blue)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Your answer", text: $state.answer)
                    .textFieldStyle(.roundedBorder)
                    .focused($answerFocused)
                    .onSubmit { state.answerQuestion() }
                Button("Send") { state.answerQuestion() }.keyboardShortcut(.defaultAction)
                Button("Stop", role: .destructive) { state.stop() }
            }
        }
        .padding(10)
        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func confirmationBox(_ action: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Allow: \(action)?", systemImage: "hand.raised.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Allow") { state.decide(.allow) }.keyboardShortcut(.defaultAction)
                Button("Skip") { state.decide(.skip) }
                Spacer()
                Button("Stop", role: .destructive) { state.decide(.stop) }
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            TextField(speech.isListening ? "Listening…" : "What should I do on your Mac?", text: $state.input)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($inputFocused)
                .disabled(state.isRunning)
                .onSubmit { state.submit() }
            Button {
                speech.toggle()
            } label: {
                Image(systemName: speech.isListening ? "mic.fill" : "mic")
                    .foregroundStyle(speech.isListening ? Color.red : Color.secondary)
                    .symbolEffect(.pulse, isActive: speech.isListening)
            }
            .buttonStyle(.borderless)
            .disabled(state.isRunning)
            .help("Dictate a task")
            if state.isRunning {
                Button { state.stop() } label: {
                    Image(systemName: "stop.circle.fill").font(.title2).foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .help("Stop (Esc Esc)")
            } else {
                Button { state.submit() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .buttonStyle(.borderless)
                .disabled(state.input.trimmingCharacters(in: .whitespaces).isEmpty)
                .help("Run")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Text(state.modelName).lineLimit(1).truncationMode(.middle)
            if state.usage.steps > 0 {
                Text("· \(state.usage.steps) steps")
                Text("· " + String(format: "$%.4f", state.usage.cost))
            }
            Spacer()
            Text(state.isRunning ? "⌃⌥⌘Space or Esc Esc to stop" : "⌃⌥⌘Space")
            Button(action: onSettings) { Image(systemName: "gearshape") }
                .buttonStyle(.borderless)
                .help("Settings")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct EntryRow: View {
    let entry: AppState.Entry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 16)
            Text(entry.text)
                .font(entry.kind == .action ? .callout.monospaced() : .callout)
                .foregroundStyle(entry.kind == .narration ? Color.secondary : Color.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var icon: String {
        switch entry.kind {
        case .user: return "person.fill"
        case .narration: return "text.bubble"
        case .action: return "cursorarrow.click.2"
        case .failure: return "exclamationmark.triangle.fill"
        case .question: return "questionmark.bubble.fill"
        case .result: return "checkmark.circle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch entry.kind {
        case .user: return .accentColor
        case .narration: return .secondary
        case .action: return .primary
        case .failure: return .orange
        case .question: return .blue
        case .result: return .green
        case .error: return .red
        }
    }
}

// MARK: - Click overlay

/// Briefly draws a ring where Freefall clicks, so you can follow along.
@MainActor
enum ClickOverlay {
    private static var windows: [NSWindow] = []

    static func flash(at point: CGPoint) {
        guard let primary = NSScreen.screens.first else { return }
        let size: CGFloat = 56
        // CoreGraphics points are top-left based; AppKit window frames are bottom-left based.
        let origin = NSPoint(x: point.x - size / 2, y: primary.frame.maxY - point.y - size / 2)
        let window = NSWindow(contentRect: NSRect(origin: origin, size: NSSize(width: size, height: size)),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PulseView(size: size))
        window.orderFrontRegardless()
        windows.append(window)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            window.orderOut(nil)
            windows.removeAll { $0 === window }
        }
    }
}

private struct PulseView: View {
    let size: CGFloat
    @State private var expanded = false

    var body: some View {
        ZStack {
            Circle().stroke(Color.accentColor, lineWidth: 3)
                .scaleEffect(expanded ? 1 : 0.25)
                .opacity(expanded ? 0 : 1)
            Circle().fill(Color.accentColor.opacity(0.35))
                .frame(width: 10, height: 10)
        }
        .frame(width: size, height: size)
        .onAppear { withAnimation(.easeOut(duration: 0.7)) { expanded = true } }
    }
}
#endif
