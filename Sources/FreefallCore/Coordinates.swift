import Foundation

/// How the model expresses positions on the screenshot.
public enum CoordinateMode: String, CaseIterable, Sendable, Codable {
    /// Pixels of the screenshot as sent, origin at the top-left. Suits most models.
    case pixels
    /// 0–1000 on each axis regardless of image size. Some models (Gemini, Qwen-VL) are trained this way.
    case normalized1000

    public var label: String {
        switch self {
        case .pixels: return "Screenshot pixels"
        case .normalized1000: return "Normalized 0–1000"
        }
    }
}

/// Converts between model space (screenshot pixels or 0–1000) and global screen points
/// (top-left origin, as used by CoreGraphics events).
public struct CoordinateMapper: Equatable, Sendable {
    public var mode: CoordinateMode
    public var imageWidth: Double
    public var imageHeight: Double
    /// The captured display's frame in global screen points.
    public var displayFrame: Rect

    public init(mode: CoordinateMode, imageWidth: Int, imageHeight: Int, displayFrame: Rect) {
        self.mode = mode
        self.imageWidth = Double(max(imageWidth, 1))
        self.imageHeight = Double(max(imageHeight, 1))
        self.displayFrame = displayFrame
    }

    var modelWidth: Double { mode == .pixels ? imageWidth : 1000 }
    var modelHeight: Double { mode == .pixels ? imageHeight : 1000 }

    /// Model space → global screen points, clamped onto the display.
    public func toScreen(_ point: Point) -> Point {
        let fx = min(max(point.x / modelWidth, 0), 1)
        let fy = min(max(point.y / modelHeight, 0), 1)
        let x = displayFrame.x + fx * displayFrame.width
        let y = displayFrame.y + fy * displayFrame.height
        // Keep the point on the display: its right and bottom edges belong to the next one.
        return Point(x: min(x, displayFrame.x + displayFrame.width - 1),
                     y: min(y, displayFrame.y + displayFrame.height - 1))
    }

    /// Global screen points → model space (for telling the model where the cursor is).
    public func toModel(_ point: Point) -> Point {
        let fx = (point.x - displayFrame.x) / max(displayFrame.width, 1)
        let fy = (point.y - displayFrame.y) / max(displayFrame.height, 1)
        return Point(x: fx * modelWidth, y: fy * modelHeight)
    }

    public func contains(screenPoint point: Point) -> Bool {
        point.x >= displayFrame.x && point.x < displayFrame.x + displayFrame.width
            && point.y >= displayFrame.y && point.y < displayFrame.y + displayFrame.height
    }
}
