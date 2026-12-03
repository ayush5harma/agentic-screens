import CoreGraphics
import Foundation

/// A pixel size for a capture stream.
public struct PixelSize: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// Coordinate arithmetic between the picture-in-picture view, the virtual
/// display and the global display space. "Global" here is the top-left-origin
/// space CoreGraphics, CGEvent and Safari's AppleScript `bounds` share: the
/// main display's top-left corner is (0, 0) and y grows downwards, in points.
public enum PiPGeometry {
    /// The rectangle an image of `content`'s shape fills when it is scaled to
    /// fit `bounds`, keeping its aspect ratio, centred (letterbox or
    /// pillarbox bars on the other axis).
    public static func aspectFit(_ content: CGSize, in bounds: CGRect) -> CGRect {
        guard content.width > 0, content.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / content.width, bounds.height / content.height)
        let w = content.width * scale
        let h = content.height * scale
        return CGRect(x: bounds.minX + (bounds.width - w) / 2, y: bounds.minY + (bounds.height - h) / 2, width: w, height: h)
    }

    /// The global point a click at `point` in the PiP view lands on, or nil
    /// when it falls on a letterbox bar. `display` is the virtual display's
    /// global bounds. An unflipped AppKit view has its origin bottom-left.
    public static func displayPoint(forViewPoint point: CGPoint, viewBounds: CGRect, viewIsFlipped: Bool, display: CGRect) -> CGPoint? {
        let fit = aspectFit(display.size, in: viewBounds)
        guard fit.width > 0, fit.contains(point) || onMaxEdge(point, of: fit) else { return nil }
        let u = (point.x - fit.minX) / fit.width
        let v = viewIsFlipped ? (point.y - fit.minY) / fit.height : (fit.maxY - point.y) / fit.height
        return CGPoint(x: display.minX + u * display.width, y: display.minY + v * display.height)
    }

    /// The inverse of `displayPoint`: where on the PiP view a global point on
    /// the display is drawn, or nil when it is not on the display.
    public static func viewPoint(forDisplayPoint point: CGPoint, viewBounds: CGRect, viewIsFlipped: Bool, display: CGRect) -> CGPoint? {
        guard display.width > 0, display.height > 0, display.contains(point) else { return nil }
        let fit = aspectFit(display.size, in: viewBounds)
        let u = (point.x - display.minX) / display.width
        let v = (point.y - display.minY) / display.height
        let y = viewIsFlipped ? fit.minY + v * fit.height : fit.maxY - v * fit.height
        return CGPoint(x: fit.minX + u * fit.width, y: y)
    }

    /// A display's size in points from its size in pixels and backing scale
    /// (2 on a Retina display). A missing scale counts as 1.
    public static func logicalSize(pixels: CGSize, scale: Double) -> CGSize {
        let s = scale > 0 ? scale : 1
        return CGSize(width: pixels.width / s, height: pixels.height / s)
    }

    /// The pixel size to capture for a view of `size` points at `scale`:
    /// rounded up to even numbers (H.264 and 4:2:0 want them), at least 2.
    public static func captureSize(for size: CGSize, scale: Double) -> PixelSize {
        func even(_ v: Double) -> Int {
            let n = Int(v.rounded(.up))
            return max(2, n + (n % 2))
        }
        let s = scale > 0 ? scale : 1
        return PixelSize(width: even(size.width * s), height: even(size.height * s))
    }

    /// A Cocoa global frame (origin bottom-left of the main screen, y up)
    /// in top-left global coordinates.
    public static func topLeftRect(fromCocoa r: CGRect, mainHeight: Double) -> CGRect {
        CGRect(x: r.minX, y: mainHeight - (r.minY + r.height), width: r.width, height: r.height)
    }

    public static func topLeftPoint(fromCocoa p: CGPoint, mainHeight: Double) -> CGPoint {
        CGPoint(x: p.x, y: mainHeight - p.y)
    }

    /// Whether `window`'s centre lies in `screen` (right and bottom edges
    /// exclusive). Every window move is verified this way, since Safari may
    /// ignore one.
    public static func isCentred(_ window: CGRect, in screen: CGRect) -> Bool {
        let cx = (window.minX + window.maxX) / 2
        let cy = (window.minY + window.maxY) / 2
        return cx >= screen.minX && cx < screen.maxX && cy >= screen.minY && cy < screen.maxY
    }

    /// Where `attach` puts the agent window on the owner's display (as
    /// agent-screen does): shrunk to fit the visible frame, centred
    /// horizontally (a Stage Manager strip on the left stays uncovered), at
    /// the same vertical offset it had on the virtual screen, clamped.
    public static func attachFrame(window: CGRect, screen: CGRect, visible: CGRect) -> CGRect {
        let w = min(window.width, visible.width)
        let h = min(window.height, visible.height)
        var x = visible.minX + (visible.width - w) / 2
        var y = window.minY - screen.minY + visible.minY
        x = max(visible.minX, min(x, visible.maxX - w))
        y = max(visible.minY, min(y, visible.maxY - h))
        return CGRect(x: x.rounded(.down), y: y.rounded(.down), width: w, height: h)
    }

    private static func onMaxEdge(_ p: CGPoint, of r: CGRect) -> Bool {
        p.x >= r.minX && p.x <= r.maxX && p.y >= r.minY && p.y <= r.maxY
    }
}
