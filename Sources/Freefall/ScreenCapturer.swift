#if os(macOS)
import AppKit
import FreefallCore
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case noDisplay
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .noDisplay: return "No display to capture."
        case .encodingFailed: return "Could not encode the screenshot."
        }
    }
}

/// Captures one display with ScreenCaptureKit, leaving Freefall's own windows out of the picture.
final class ScreenCapturer: ScreenSource, @unchecked Sendable {
    private let lock = NSLock()
    private var displayID: CGDirectDisplayID?
    private var _maxDimension = 1280

    /// Longest side of the image sent to the model, in pixels.
    var maxDimension: Int {
        get { lock.withLock { _maxDimension } }
        set { lock.withLock { _maxDimension = min(max(newValue, 640), 2560) } }
    }

    /// Fix the display for the coming task: the one under the pointer.
    func targetDisplayUnderPointer() {
        let location = CGEvent(source: nil)?.location ?? .zero
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        let found = CGGetDisplaysWithPoint(location, UInt32(ids.count), &ids, &count) == .success && count > 0
        let id = found ? ids[0] : CGMainDisplayID()
        lock.withLock { displayID = id }
    }

    func capture() async throws -> Screenshot {
        let wanted = lock.withLock { displayID } ?? CGMainDisplayID()
        let limit = maxDimension

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == wanted }) ?? content.displays.first else {
            throw CaptureError.noDisplay
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])

        let bounds = CGDisplayBounds(display.displayID) // global points, top-left origin
        let scale = min(1.0, Double(limit) / Double(max(bounds.width, bounds.height)))
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((bounds.width * scale).rounded()))
        configuration.height = max(1, Int((bounds.height * scale).rounded()))
        configuration.showsCursor = true
        configuration.scalesToFit = true

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else {
            throw CaptureError.encodingFailed
        }

        let frontmost = await MainActor.run { NSWorkspace.shared.frontmostApplication?.localizedName }
        let pointer = CGEvent(source: nil)?.location
        return Screenshot(
            jpegData: jpeg,
            pixelWidth: image.width,
            pixelHeight: image.height,
            displayFrame: Rect(x: bounds.origin.x, y: bounds.origin.y, width: bounds.width, height: bounds.height),
            frontmostApp: frontmost,
            cursor: pointer.map { Point(x: $0.x, y: $0.y) })
    }
}
#endif
