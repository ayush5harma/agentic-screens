import AppKit
import CoreGraphics
import CVirtualDisplay

/// CoreGraphics' private virtual display, owned by this process: the
/// WindowServer removes it when the object is released or the process exits,
/// so a crashed helper never leaves a screen behind.
///
/// The descriptor/settings sequence follows DeskPad (MIT, see
/// THIRD_PARTY_NOTICES.md); agent-screen asked BetterDisplay for the same
/// geometry: 1920x1080, 16:9, HiDPI off.
final class VirtualScreen {
    static let width = 1920
    static let height = 1080
    /// "AS": a vendor id no real panel uses, so macOS never confuses these
    /// with the owner's displays (or BetterDisplay's).
    static let vendorID: UInt32 = 0x4153

    static var isAvailable: Bool {
        ["CGVirtualDisplay", "CGVirtualDisplayDescriptor", "CGVirtualDisplaySettings", "CGVirtualDisplayMode"]
            .allSatisfy { NSClassFromString($0) != nil }
    }

    let display: CGVirtualDisplay
    let name: String
    var displayID: CGDirectDisplayID { display.displayID }

    /// `product` tells screens apart in macOS's display preferences: one
    /// stable id per slot, so a slot reuses its remembered arrangement.
    init?(name: String, product: UInt32, serial: UInt32, onTerminate: @escaping () -> Void) {
        let d = CGVirtualDisplayDescriptor()
        d.setDispatchQueue(DispatchQueue.main)
        d.name = name
        d.maxPixelsWide = UInt32(Self.width)
        d.maxPixelsHigh = UInt32(Self.height)
        // A 24-inch 16:9 panel: about 92 dpi at 1920x1080.
        d.sizeInMillimeters = CGSize(width: 531, height: 299)
        d.vendorID = Self.vendorID
        d.productID = product
        d.serialNum = serial
        d.terminationHandler = { _, _ in onTerminate() }
        guard let display = CGVirtualDisplay(descriptor: d) else { return nil }
        let s = CGVirtualDisplaySettings()
        s.hiDPI = 0
        s.modes = [CGVirtualDisplayMode(width: UInt(Self.width), height: UInt(Self.height), refreshRate: 60)]
        guard display.apply(s) else { return nil }
        self.display = display
        self.name = name
    }

    var isOnline: Bool { Self.onlineDisplays().contains(displayID) }

    /// The display's global bounds (top-left origin), or nil while offline.
    var bounds: CGRect? { isOnline ? CGDisplayBounds(displayID) : nil }

    /// Move the display's origin in the arrangement. macOS may adjust it so
    /// displays touch; callers read `bounds` afterwards, never assume.
    @discardableResult
    func place(x: Int32, y: Int32) -> Bool {
        var cfg: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfg) == .success else { return false }
        CGConfigureDisplayOrigin(cfg, displayID, x, y)
        return CGCompleteDisplayConfiguration(cfg, .forSession) == .success
    }

    static func onlineDisplays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var n: UInt32 = 0
        guard CGGetOnlineDisplayList(32, &ids, &n) == .success else { return [] }
        return Array(ids.prefix(Int(n)))
    }
}
