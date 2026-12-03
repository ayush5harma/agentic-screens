import AppKit
import ApplicationServices
import CoreGraphics

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Private CoreGraphics: the event's point relative to its window's
/// top-left corner. AppKit derives `locationInWindow` from it for an event
/// that names a window, not from the global location (measured: left unset,
/// a click landed at the window's top-left, in the title bar).
@_silgen_name("CGEventSetWindowLocation")
private func CGEventSetWindowLocation(_ event: CGEvent, _ point: CGPoint)

/// Address a mouse event to one window of the target app: its number in
/// field 51 (what AppKit reads; an NSEvent made with windowNumber N becomes
/// a CGEvent with field 51 = N), the documented "window under the pointer"
/// fields, and the window-relative point.
func addressMouseEvent(_ e: CGEvent, to window: CGWindowID, at global: CGPoint) {
    e.setIntegerValueField(InputForwarder.appKitWindowField, value: Int64(window))
    e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window))
    e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window))
    if let frame = windowFrame(window) {
        CGEventSetWindowLocation(e, CGPoint(x: global.x - frame.minX, y: global.y - frame.minY))
    }
}

/// A window's frame in global top-left coordinates, from the window list.
func windowFrame(_ id: CGWindowID) -> CGRect? {
    guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
          let b = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
    return CGRect(dictionaryRepresentation: b)
}

/// Delivers the owner's input from the PiP to the agent window.
///
/// Every event goes straight into Safari's event queue with
/// `CGEvent.postToPid`, addressed to the agent window: nothing passes
/// through the HID system, so the owner's real cursor does not move.
///
/// Measured on macOS 27.3 / Safari 27 with Safari in the background:
/// - keys and scroll-wheel events reach the page as they are;
/// - a plain click is dropped (AppKit gives a click in an inactive app's
///   window to the app, to activate it, not to WebKit), with or without the
///   window made Safari's main or key window first;
/// - a click carrying the Command modifier is delivered (isTrusted, the app
///   stays in the background): AppKit's "act on a background window" path.
///   The page sees metaKey, so a link opens in a new background tab instead
///   of navigating.
/// So clicks and drags carry Command while Safari is not the active app, and
/// go plain when it is.
///
/// Keys go only while the agent window is Safari's main window (checked
/// before each one), and Command shortcuts that act on Safari as a whole
/// (InputPolicy) are never forwarded.
final class InputForwarder {
    let pid: pid_t
    let windowID: CGWindowID
    private(set) var posted = 0
    private let source = CGEventSource(stateID: .privateState)
    private var previousMain: AXUIElement?
    var log: ((String) -> Void)?

    init(pid: pid_t, windowID: CGWindowID) {
        self.pid = pid
        self.windowID = windowID
    }

    static var trusted: Bool { AXIsProcessTrusted() }

    var safariIsActive: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }

    func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton = .left, clicks: Int64 = 1) {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: clicks)
        addressMouseEvent(e, to: windowID, at: point)
        e.flags = safariIsActive ? [] : .maskCommand
        e.postToPid(pid)
        posted += 1
    }

    /// A complete click: down then up, at one point.
    func click(at point: CGPoint) {
        mouse(.leftMouseDown, at: point)
        mouse(.leftMouseUp, at: point)
    }

    func scroll(at point: CGPoint, dx: Int32, dy: Int32) {
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        e.location = point
        addressMouseEvent(e, to: windowID, at: point)
        e.postToPid(pid)
        posted += 1
    }

    func key(code: CGKeyCode, down: Bool, flags: NSEvent.ModifierFlags, characters: String?) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        e.flags = Self.cgFlags(flags)
        if let characters, !characters.isEmpty {
            let utf16 = Array(characters.utf16)
            e.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
        }
        e.setIntegerValueField(Self.appKitWindowField, value: Int64(windowID))
        e.postToPid(pid)
        posted += 1
        log?("key \(code) \(down ? "down" : "up") -> pid \(pid) window \(windowID)")
    }

    func flagsChanged(code: CGKeyCode, flags: NSEvent.ModifierFlags) {
        guard let e = CGEvent(source: source) else { return }
        e.type = .flagsChanged
        e.setIntegerValueField(.keyboardEventKeycode, value: Int64(code))
        e.flags = Self.cgFlags(flags)
        e.postToPid(pid)
        posted += 1
    }

    static let appKitWindowField = CGEventField(rawValue: 51)!

    private static func cgFlags(_ f: NSEvent.ModifierFlags) -> CGEventFlags {
        var out: CGEventFlags = []
        if f.contains(.shift) { out.insert(.maskShift) }
        if f.contains(.control) { out.insert(.maskControl) }
        if f.contains(.option) { out.insert(.maskAlternate) }
        if f.contains(.command) { out.insert(.maskCommand) }
        if f.contains(.capsLock) { out.insert(.maskAlphaShift) }
        return out
    }

    // MARK: Safari's main window, for keys

    /// Make the agent window Safari's main (and so key-to-be) window,
    /// remembering the one that was. Returns false when Accessibility is
    /// missing or the window cannot be found.
    @discardableResult
    func focusAgentWindow() -> Bool {
        let app = AXUIElementCreateApplication(pid)
        var current: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute as CFString, &current) == .success,
           let current, CFGetTypeID(current) == AXUIElementGetTypeID() {
            let el = current as! AXUIElement
            previousMain = Self.windowNumber(el) == windowID ? nil : el
        }
        guard let mine = agentWindowElement(app) else { return false }
        AXUIElementSetAttributeValue(mine, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(mine, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        return isAgentMain()
    }

    /// Whether Safari's main window is the agent window right now.
    func isAgentMain() -> Bool {
        var current: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXMainWindowAttribute as CFString, &current) == .success,
              let current, CFGetTypeID(current) == AXUIElementGetTypeID() else { return false }
        return Self.windowNumber(current as! AXUIElement) == windowID
    }

    /// Close the agent window through its close button (Accessibility, so no
    /// Apple Event and no Automation prompt). Used when the helper is going
    /// away without a `down`: once the display is gone, macOS would move the
    /// window onto a remaining display, the owner's. Returns true if gone.
    @discardableResult
    func closeAgentWindow() -> Bool {
        guard Self.trusted, let win = agentWindowElement(AXUIElementCreateApplication(pid)) else { return false }
        var button: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, kAXCloseButtonAttribute as CFString, &button) == .success,
              let button, CFGetTypeID(button) == AXUIElementGetTypeID() else { return false }
        return AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success
    }

    /// Give Safari its previous main window back.
    func restoreMainWindow() {
        guard let prev = previousMain else { return }
        AXUIElementSetAttributeValue(prev, kAXMainAttribute as CFString, kCFBooleanTrue)
        previousMain = nil
    }

    private func agentWindowElement(_ app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        return windows.first { Self.windowNumber($0) == windowID }
    }

    static func windowNumber(_ el: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(el, &id) == .success ? id : nil
    }
}
