#if os(macOS)
import AppKit
import Combine
import FreefallCore
import SwiftUI

struct SettingsView: View {
    @AppStorage(Prefs.Key.model) private var model = AgentConfig.defaultModel
    @AppStorage(Prefs.Key.coordinateMode) private var coordinateMode = CoordinateMode.pixels.rawValue
    @AppStorage(Prefs.Key.maxSteps) private var maxSteps = 40
    @AppStorage(Prefs.Key.maxDimension) private var maxDimension = 1280
    @AppStorage(Prefs.Key.keepScreenshots) private var keepScreenshots = 3
    @AppStorage(Prefs.Key.confirmActions) private var confirmActions = false

    @State private var apiKey = Keychain.apiKey ?? ""
    @State private var keyMessage: String?
    @State private var models: [ModelInfo] = []
    @State private var loadingModels = false
    @State private var modelError: String?
    @State private var accessibilityGranted = Permissions.accessibility
    @State private var screenRecordingGranted = Permissions.screenRecording

    private let refresh = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section {
                HStack {
                    SecureField("API key", text: $apiKey, prompt: Text("sk-or-…"))
                        .onSubmit(saveKey)
                    Button("Save", action: saveKey)
                }
                if let keyMessage {
                    Text(keyMessage).font(.caption).foregroundStyle(.secondary)
                }
                Link("Get a key at openrouter.ai/keys", destination: URL(string: "https://openrouter.ai/keys")!)
                    .font(.caption)
            } header: {
                Text("OpenRouter")
            }

            Section {
                HStack {
                    TextField("Model", text: $model, prompt: Text(AgentConfig.defaultModel))
                    Button(loadingModels ? "Loading…" : "Browse") { Task { await loadModels() } }
                        .disabled(loadingModels)
                }
                if !models.isEmpty {
                    Picker("Vision + tool models", selection: $model) {
                        ForEach(models) { info in
                            Text(info.priceLabel.map { "\(info.id)  ·  \($0)" } ?? info.id).tag(info.id)
                        }
                    }
                }
                if let modelError {
                    Text(modelError).font(.caption).foregroundStyle(.red)
                }
                Text("Any OpenRouter model that accepts images and supports tool calling can drive the Mac. Stronger models click more accurately.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Coordinates", selection: $coordinateMode) {
                    ForEach(CoordinateMode.allCases, id: \.rawValue) { mode in
                        Text(mode.label).tag(mode.rawValue)
                    }
                }
                Text("Use Normalized 0–1000 for models trained that way (e.g. Gemini, Qwen-VL) if their clicks land in the wrong place.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Model")
            }

            Section {
                Stepper("Step limit: \(maxSteps)", value: $maxSteps, in: 5...200, step: 5)
                Picker("Screenshot size", selection: $maxDimension) {
                    Text("1024 px (cheapest)").tag(1024)
                    Text("1280 px").tag(1280)
                    Text("1600 px").tag(1600)
                    Text("1920 px (sharpest)").tag(1920)
                }
                Stepper("Screenshots kept in context: \(keepScreenshots)", value: $keepScreenshots, in: 1...10)
                Toggle("Ask me before every action", isOn: $confirmActions)
            } header: {
                Text("Agent")
            }

            Section {
                permissionRow("Screen Recording", granted: screenRecordingGranted,
                              note: "Reopen Freefall after granting.") {
                    Permissions.requestScreenRecording()
                    Permissions.openPrivacyPane("Privacy_ScreenCapture")
                }
                permissionRow("Accessibility", granted: accessibilityGranted,
                              note: "Needed to click, type and to watch for Esc Esc.") {
                    Permissions.requestAccessibility()
                    Permissions.openPrivacyPane("Privacy_Accessibility")
                }
                Text("Microphone and Speech Recognition are requested the first time you dictate.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Permissions")
            }
        }
        .formStyle(.grouped)
        .frame(width: 540)
        .frame(minHeight: 560)
        .onReceive(refresh) { _ in
            accessibilityGranted = Permissions.accessibility
            screenRecordingGranted = Permissions.screenRecording
        }
    }

    private func permissionRow(_ name: String, granted: Bool, note: String, grant: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? Color.green : Color.orange)
            VStack(alignment: .leading) {
                Text(name)
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted { Button("Grant…", action: grant) }
        }
    }

    private func saveKey() {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if Keychain.setAPIKey(trimmed) {
            keyMessage = trimmed.isEmpty ? "Key removed." : "Saved to your Keychain."
        } else {
            keyMessage = "Could not save to the Keychain."
        }
    }

    private func loadModels() async {
        loadingModels = true
        modelError = nil
        defer { loadingModels = false }
        do {
            models = try await OpenRouterClient(apiKey: apiKey).listComputerUseModels()
            if models.isEmpty { modelError = "OpenRouter listed no models with both image input and tools." }
        } catch {
            modelError = error.localizedDescription
        }
    }
}
#endif
