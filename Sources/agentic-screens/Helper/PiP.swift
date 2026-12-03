import AgenticScreensCore
import AppKit
import ScreenCaptureKit

/// A panel that can take the keyboard (in input mode) without activating
/// the helper: the owner's frontmost app stays frontmost.
final class PiPPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The live mirror. It only translates AppKit events for the controller.
final class MirrorView: NSView {
    weak var controller: PiPController?

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { controller?.inputMode ?? false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { controller?.mouseDown(event) }
    override func mouseUp(with event: NSEvent) { controller?.mouseUp(event) }
    override func mouseDragged(with event: NSEvent) { controller?.mouseDragged(event) }
    override func rightMouseDown(with event: NSEvent) { controller?.rightMouse(event, down: true) }
    override func rightMouseUp(with event: NSEvent) { controller?.rightMouse(event, down: false) }
    override func scrollWheel(with event: NSEvent) { controller?.scrollWheel(event) }
    override func keyDown(with event: NSEvent) { controller?.key(event, down: true) }
    override func keyUp(with event: NSEvent) { controller?.key(event, down: false) }
    override func flagsChanged(with event: NSEvent) { controller?.flagsChanged(event) }
}

/// The owner's picture-in-picture of one agent screen: a floating,
/// non-activating, resizable panel with a 16:9 mirror of the virtual display.
/// Double-click enters input mode (clicks, drags, scrolls and keys go to the
/// agent window); Esc or another double-click leaves it. Cmd+click forwards a
/// single click without entering input mode.
final class PiPController: NSObject, SCStreamOutput, SCStreamDelegate, NSWindowDelegate {
    static let inputLabel = "input mode — Esc or double-click to leave"

    let displayID: CGDirectDisplayID
    let title: String
    var forwarder: InputForwarder?
    /// Called with "input mode on" / "input mode off" / "cmd-click", for the timeline.
    var onEvent: ((String, String?) -> Void)?

    private(set) var panel: PiPPanel?
    private(set) var inputMode = false
    private(set) var frames = 0
    private(set) var colours = 0
    private(set) var notice: String?
    private var view: MirrorView?
    private var label: NSTextField?
    private var stream: SCStream?
    private var forwardedDown = false
    private var rightDown = false
    private var lastSample = Date.distantPast
    private let queue = DispatchQueue(label: "pip")

    init(displayID: CGDirectDisplayID, title: String) {
        self.displayID = displayID
        self.title = title
    }

    var isShown: Bool { panel?.isVisible ?? false }

    // MARK: showing

    /// Open the panel at the bottom-right of the owner's display, without
    /// activating anything. Returns an error message, or nil.
    func show(ownerDisplay: CGDirectDisplayID) -> String? {
        guard let owner = NSScreen.screens.first(where: { $0.displayID == ownerDisplay }) else {
            return "the owner's display \(ownerDisplay) is not connected"
        }
        if let panel, panel.isVisible { return nil }
        let size = NSSize(width: 480, height: 270)
        let vf = owner.visibleFrame
        let frame = NSRect(x: vf.maxX - size.width - 24, y: vf.minY + 24, width: size.width, height: size.height)
        let panel = self.panel ?? makePanel(contentRect: frame)
        panel.setFrame(panel.frameRect(forContentRect: frame), display: false)
        panel.orderFrontRegardless()
        startStream()
        return nil
    }

    func hide() {
        setInputMode(false)
        panel?.orderOut(nil)
        stopStream()
    }

    private func makePanel(contentRect: NSRect) -> PiPPanel {
        let panel = PiPPanel(contentRect: contentRect,
                             styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.title = title
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentAspectRatio = NSSize(width: VirtualScreen.width, height: VirtualScreen.height)
        panel.contentMinSize = NSSize(width: 240, height: 135)
        panel.delegate = self

        let view = MirrorView(frame: NSRect(origin: .zero, size: contentRect.size))
        view.controller = self
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.layer?.contentsGravity = .resizeAspect
        view.layer?.borderColor = NSColor.systemOrange.cgColor
        view.layer?.borderWidth = 0
        view.autoresizingMask = [.width, .height]

        let label = NSTextField(labelWithString: Self.inputLabel)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .white
        label.drawsBackground = true
        label.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.9)
        label.isHidden = true
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        ])
        panel.contentView = view
        self.panel = panel
        self.view = view
        self.label = label
        return panel
    }

    /// The owner clicked elsewhere: their typing no longer comes here, so
    /// input mode ends.
    func windowDidResignKey(_ notification: Notification) {
        if inputMode { setInputMode(false) }
    }

    func windowWillClose(_ notification: Notification) {
        setInputMode(false)
        stopStream()
        onEvent?("peek off", "the owner closed the picture-in-picture")
    }

    /// The mirror image (the aspect-fitted picture) in global top-left
    /// coordinates, for the selftest to aim at.
    var imageRect: CGRect? {
        guard let view, let window = view.window, window.isVisible else { return nil }
        let fit = PiPGeometry.aspectFit(CGSize(width: VirtualScreen.width, height: VirtualScreen.height), in: view.bounds)
        let cocoa = window.convertToScreen(view.convert(fit, to: nil))
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        return PiPGeometry.topLeftRect(fromCocoa: cocoa, mainHeight: mainHeight)
    }

    // MARK: the mirror stream

    private func startStream() {
        guard stream == nil else { return }
        guard CGPreflightScreenCaptureAccess() else {
            notice = "the mirror needs " + Recorder.noScreenRecording
            label?.stringValue = "no Screen Recording grant: System Settings > Privacy & Security > Screen & System Audio Recording"
            label?.isHidden = false
            return
        }
        Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                    notice = "ScreenCaptureKit does not list the agent screen"
                    return
                }
                let c = SCStreamConfiguration()
                c.width = 1280
                c.height = 720
                c.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                c.pixelFormat = kCVPixelFormatType_32BGRA
                c.showsCursor = true
                c.queueDepth = 4
                let s = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: c, delegate: self)
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                try await s.startCapture()
                stream = s
                notice = nil
            } catch {
                notice = Recorder.describe(error)
            }
        }
    }

    private func stopStream() {
        guard let s = stream else { return }
        stream = nil
        Task { try? await s.stopCapture() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pixels = sample.imageBuffer,
              let surface = CVPixelBufferGetIOSurface(pixels)?.takeUnretainedValue() else { return }
        if Date().timeIntervalSince(lastSample) > 1 {
            lastSample = Date()
            let n = Self.distinctColours(pixels)
            DispatchQueue.main.async { self.colours = n }
        }
        DispatchQueue.main.async {
            self.view?.layer?.contents = surface
            self.frames += 1
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        DispatchQueue.main.async {
            self.notice = "mirror stopped: \(Recorder.describe(error))"
            self.stream = nil
        }
    }

    /// Distinct colours in a 32x24 grid of samples, each channel quantised to
    /// 16 levels: agent-screen's blank-frame test (a flat frame reads 1).
    static func distinctColours(_ pb: CVPixelBuffer) -> Int {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return 0 }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        let p = base.assumingMemoryBound(to: UInt8.self)
        var seen = Set<Int>()
        for gy in 0..<24 {
            for gx in 0..<32 {
                let x = (gx * 2 + 1) * w / 64, y = (gy * 2 + 1) * h / 48
                let o = y * row + x * 4
                seen.insert((Int(p[o + 2]) >> 4) << 8 | (Int(p[o + 1]) >> 4) << 4 | Int(p[o]) >> 4)
            }
        }
        return seen.count
    }

    // MARK: input mode

    /// Returns an error message when input mode cannot start.
    @discardableResult
    func setInputMode(_ on: Bool) -> String? {
        guard on != inputMode else { return nil }
        if on {
            guard InputForwarder.trusted else {
                return flash("input needs Accessibility: System Settings > Privacy & Security > Accessibility")
            }
            guard let forwarder else { return flash("no agent window yet") }
            // Keys follow Safari's main window: refuse rather than type into
            // whatever window of the owner's happens to be main.
            guard forwarder.focusAgentWindow() else {
                return flash("could not make the agent window Safari's main window; input mode stays off")
            }
            inputMode = true
            view?.layer?.borderWidth = 4
            label?.stringValue = Self.inputLabel
            label?.isHidden = false
            panel?.makeKey()
            panel?.makeFirstResponder(view)
            onEvent?("input mode on", nil)
        } else {
            inputMode = false
            forwardedDown = false
            view?.layer?.borderWidth = 0
            label?.isHidden = true
            forwarder?.restoreMainWindow()
            // Hand the keyboard back: once this panel is no longer key, the
            // owner's frontmost app's key window takes it again.
            if panel?.isKeyWindow == true {
                panel?.orderOut(nil)
                panel?.orderFrontRegardless()
            }
            onEvent?("input mode off", nil)
        }
        return nil
    }

    @discardableResult
    private func flash(_ message: String) -> String {
        label?.stringValue = message
        label?.isHidden = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, !self.inputMode else { return }
            self.label?.isHidden = true
        }
        return message
    }

    private func globalPoint(_ event: NSEvent) -> CGPoint? {
        guard let view, let display = CGDisplayBoundsIfOnline(displayID) else { return nil }
        let p = view.convert(event.locationInWindow, from: nil)
        return PiPGeometry.displayPoint(forViewPoint: p, viewBounds: view.bounds, viewIsFlipped: view.isFlipped, display: display)
    }

    func mouseDown(_ event: NSEvent) {
        let command = event.modifierFlags.contains(.command)
        if event.clickCount >= 2 && !command {
            forwardedDown = false
            setInputMode(!inputMode)
            return
        }
        guard let point = globalPoint(event) else { return }
        if inputMode {
            forwarder?.mouse(.leftMouseDown, at: point, clicks: Int64(event.clickCount))
            forwardedDown = true
        } else if command {
            guard InputForwarder.trusted else {
                flash("Cmd+click needs Accessibility: System Settings > Privacy & Security > Accessibility")
                return
            }
            forwarder?.click(at: point)
            onEvent?("cmd-click", "at \(Int(point.x)),\(Int(point.y))")
        }
    }

    func mouseUp(_ event: NSEvent) {
        guard inputMode, forwardedDown, let point = globalPoint(event) else { return }
        forwarder?.mouse(.leftMouseUp, at: point, clicks: Int64(event.clickCount))
        forwardedDown = false
    }

    func mouseDragged(_ event: NSEvent) {
        guard inputMode, forwardedDown, let point = globalPoint(event) else { return }
        forwarder?.mouse(.leftMouseDragged, at: point)
    }

    func rightMouse(_ event: NSEvent, down: Bool) {
        guard inputMode, let point = globalPoint(event) else { return }
        if down || rightDown {
            forwarder?.mouse(down ? .rightMouseDown : .rightMouseUp, at: point, button: .right)
            rightDown = down
        }
    }

    func scrollWheel(_ event: NSEvent) {
        guard inputMode, let point = globalPoint(event) else { return }
        let k: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        forwarder?.scroll(at: point, dx: Int32(event.scrollingDeltaX * k), dy: Int32(event.scrollingDeltaY * k))
    }

    func key(_ event: NSEvent, down: Bool) {
        guard inputMode, let forwarder else { return }
        if event.keyCode == 53 {
            if down { setInputMode(false) }
            return
        }
        if InputPolicy.isBlocked(keyCode: event.keyCode, command: event.modifierFlags.contains(.command)) {
            if down { flash("Cmd+\(event.charactersIgnoringModifiers?.uppercased() ?? "?") is not forwarded (it acts on all of Safari)") }
            return
        }
        if down, !forwarder.isAgentMain(), !forwarder.focusAgentWindow() {
            setInputMode(false)
            flash("Safari's main window is no longer the agent window; input mode ended, the key was not sent")
            return
        }
        forwarder.key(code: event.keyCode, down: down, flags: event.modifierFlags, characters: event.characters)
    }

    func flagsChanged(_ event: NSEvent) {
        guard inputMode else { return }
        forwarder?.flagsChanged(code: event.keyCode, flags: event.modifierFlags)
    }
}

func CGDisplayBoundsIfOnline(_ id: CGDirectDisplayID) -> CGRect? {
    VirtualScreen.onlineDisplays().contains(id) ? CGDisplayBounds(id) : nil
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
