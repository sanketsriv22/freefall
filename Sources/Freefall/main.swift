#if os(macOS)
import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    // NSApplication holds its delegate weakly; keep ours alive for the app's lifetime.
    withExtendedLifetime(delegate) { app.run() }
}
#else
print("Freefall is a macOS app. FreefallCore builds and tests on other platforms; the app itself needs a Mac.")
#endif
