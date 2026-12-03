import CoreGraphics
import Testing
@testable import AgenticScreensCore

@Suite("PiP geometry")
struct PiPGeometryTests {
    let display = CGRect(x: 2560, y: 0, width: 1920, height: 1080)

    @Test("aspect fit letterboxes a 16:9 image in a taller view")
    func letterbox() {
        let r = PiPGeometry.aspectFit(CGSize(width: 1920, height: 1080), in: CGRect(x: 0, y: 0, width: 480, height: 400))
        #expect(r == CGRect(x: 0, y: 65, width: 480, height: 270))
    }

    @Test("aspect fit pillarboxes a 16:9 image in a wider view")
    func pillarbox() {
        let r = PiPGeometry.aspectFit(CGSize(width: 1920, height: 1080), in: CGRect(x: 0, y: 0, width: 800, height: 270))
        #expect(r == CGRect(x: 160, y: 0, width: 480, height: 270))
    }

    @Test("aspect fit of an empty image or view is empty")
    func emptyFit() {
        #expect(PiPGeometry.aspectFit(.zero, in: CGRect(x: 0, y: 0, width: 10, height: 10)) == .zero)
        #expect(PiPGeometry.aspectFit(CGSize(width: 16, height: 9), in: .zero) == .zero)
    }

    @Test("view corners map to display corners (unflipped view, y up)")
    func cornersUnflipped() {
        let view = CGRect(x: 0, y: 0, width: 480, height: 270)
        let topLeft = PiPGeometry.displayPoint(forViewPoint: CGPoint(x: 0, y: 270), viewBounds: view, viewIsFlipped: false, display: display)
        let bottomRight = PiPGeometry.displayPoint(forViewPoint: CGPoint(x: 480, y: 0), viewBounds: view, viewIsFlipped: false, display: display)
        let centre = PiPGeometry.displayPoint(forViewPoint: CGPoint(x: 240, y: 135), viewBounds: view, viewIsFlipped: false, display: display)
        #expect(topLeft == CGPoint(x: 2560, y: 0))
        #expect(bottomRight == CGPoint(x: 4480, y: 1080))
        #expect(centre == CGPoint(x: 3520, y: 540))
    }

    @Test("a flipped view needs no y inversion")
    func flipped() {
        let view = CGRect(x: 0, y: 0, width: 480, height: 270)
        let p = PiPGeometry.displayPoint(forViewPoint: CGPoint(x: 120, y: 27), viewBounds: view, viewIsFlipped: true, display: display)
        #expect(p == CGPoint(x: 2560 + 480, y: 108))
    }

    @Test("points in the letterbox bars map to nothing")
    func outsideImage() {
        let view = CGRect(x: 0, y: 0, width: 480, height: 400)
        #expect(PiPGeometry.displayPoint(forViewPoint: CGPoint(x: 100, y: 10), viewBounds: view, viewIsFlipped: false, display: display) == nil)
        #expect(PiPGeometry.displayPoint(forViewPoint: CGPoint(x: 100, y: 390), viewBounds: view, viewIsFlipped: false, display: display) == nil)
        // The image itself starts at y = 65 in the letterboxed view.
        #expect(PiPGeometry.displayPoint(forViewPoint: CGPoint(x: 0, y: 335), viewBounds: view, viewIsFlipped: false, display: display) == CGPoint(x: 2560, y: 0))
    }

    @Test("display to view is the inverse of view to display")
    func inverse() {
        let view = CGRect(x: 0, y: 0, width: 640, height: 500)
        let d = CGPoint(x: 2560 + 300, y: 700)
        let v = PiPGeometry.viewPoint(forDisplayPoint: d, viewBounds: view, viewIsFlipped: false, display: display)
        #expect(v != nil)
        let back = PiPGeometry.displayPoint(forViewPoint: v!, viewBounds: view, viewIsFlipped: false, display: display)
        #expect(abs(back!.x - d.x) < 0.001)
        #expect(abs(back!.y - d.y) < 0.001)
        #expect(PiPGeometry.viewPoint(forDisplayPoint: CGPoint(x: 0, y: 0), viewBounds: view, viewIsFlipped: false, display: display) == nil)
    }

    @Test("Retina: a display's logical size is its pixel size over its scale")
    func logicalSize() {
        #expect(PiPGeometry.logicalSize(pixels: CGSize(width: 3840, height: 2160), scale: 2) == CGSize(width: 1920, height: 1080))
        #expect(PiPGeometry.logicalSize(pixels: CGSize(width: 1920, height: 1080), scale: 1) == CGSize(width: 1920, height: 1080))
        #expect(PiPGeometry.logicalSize(pixels: CGSize(width: 1920, height: 1080), scale: 0) == CGSize(width: 1920, height: 1080))
    }

    @Test("Retina: the capture size is the view's size in pixels, even, at least 2")
    func captureSize() {
        #expect(PiPGeometry.captureSize(for: CGSize(width: 480, height: 270), scale: 2) == PixelSize(width: 960, height: 540))
        #expect(PiPGeometry.captureSize(for: CGSize(width: 481, height: 271), scale: 1) == PixelSize(width: 482, height: 272))
        #expect(PiPGeometry.captureSize(for: .zero, scale: 2) == PixelSize(width: 2, height: 2))
    }

    @Test("Cocoa global frames convert to top-left global coordinates")
    func cocoaToCG() {
        // agent-screen's own worked example: NSScreen (2560, 360, 1920, 1080)
        // on a 1440-high main screen is {2560, 0, 4480, 1080}.
        let r = PiPGeometry.topLeftRect(fromCocoa: CGRect(x: 2560, y: 360, width: 1920, height: 1080), mainHeight: 1440)
        #expect(r == CGRect(x: 2560, y: 0, width: 1920, height: 1080))
        let p = PiPGeometry.topLeftPoint(fromCocoa: CGPoint(x: 10, y: 1440), mainHeight: 1440)
        #expect(p == CGPoint(x: 10, y: 0))
    }

    @Test("a rectangle centred in another")
    func centred() {
        let screen = CGRect(x: 2560, y: 0, width: 1920, height: 1080)
        #expect(PiPGeometry.isCentred(CGRect(x: 2560, y: 0, width: 1920, height: 1080), in: screen))
        #expect(!PiPGeometry.isCentred(CGRect(x: 0, y: 0, width: 1920, height: 1080), in: screen))
        // The right and bottom edges are exclusive, as in agent-screen.
        #expect(!PiPGeometry.isCentred(CGRect(x: 4480, y: 0, width: 0, height: 10), in: screen))
    }

    @Test("attach fits the window into the owner's visible frame, centred horizontally")
    func attachFrame() {
        let visible = CGRect(x: 0, y: 25, width: 2560, height: 1340)
        let window = CGRect(x: 2560, y: 0, width: 1920, height: 1080)
        let r = PiPGeometry.attachFrame(window: window, screen: CGRect(x: 2560, y: 0, width: 1920, height: 1080), visible: visible)
        #expect(r == CGRect(x: 320, y: 25, width: 1920, height: 1080))
        // A visible frame smaller than the window shrinks it.
        let small = CGRect(x: -1920, y: 25, width: 1920, height: 1055)
        let s = PiPGeometry.attachFrame(window: window, screen: CGRect(x: 2560, y: 0, width: 1920, height: 1080), visible: small)
        #expect(s == CGRect(x: -1920, y: 25, width: 1920, height: 1055))
    }
}
