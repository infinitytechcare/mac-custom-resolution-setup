// Shared core for the vdisplay CLI and the VDisplay menu bar app.
//
// A VirtualScreen is a HiDPI virtual display (e.g. "looks like" 2560x1440 with a
// 5120x2880 backing) that a physical monitor mirrors. macOS lays windows out for the
// virtual size and scales the picture down to the panel.

import CoreGraphics
import Foundation

struct ScreenSize: Hashable {
    let width: UInt32
    let height: UInt32

    static let presets = [
        ScreenSize(width: 2560, height: 1440),
        ScreenSize(width: 2400, height: 1350),
        ScreenSize(width: 2240, height: 1260),
        ScreenSize(width: 2048, height: 1152),
        ScreenSize(width: 1920, height: 1080),
    ]

    init(width: UInt32, height: UInt32) {
        self.width = width
        self.height = height
    }

    /// Parses "2560x1440". Accepts 640x480 up to 4096x4096.
    init?(parsing s: String) {
        let parts = s.lowercased().split(separator: "x").compactMap { UInt32($0) }
        guard parts.count == 2, (640...4096).contains(parts[0]), (480...4096).contains(parts[1]) else { return nil }
        self.init(width: parts[0], height: parts[1])
    }

    var key: String { "\(width)x\(height)" }
    var label: String { "\(width) × \(height)" }
}

enum DisplayInfo {
    /// Vendor ID given to our virtual displays, so they are never treated as monitors.
    static let virtualVendor: UInt32 = 0xEEEE

    static func online() -> [CGDirectDisplayID] {
        var n: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &n)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
        CGGetOnlineDisplayList(n, &ids, &n)
        return Array(ids.prefix(Int(n)))
    }

    /// Connected physical external monitors.
    static func externals() -> [CGDirectDisplayID] {
        online().filter { CGDisplayIsBuiltin($0) == 0 && CGDisplayVendorNumber($0) != virtualVendor }
    }

    /// Stable key for remembering a monitor across reconnects.
    static func key(_ id: CGDirectDisplayID) -> String {
        "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))"
    }

    static func describe(_ m: CGDisplayMode?) -> String {
        guard let m else { return "?" }
        let hidpi = m.pixelWidth > m.width ? " HiDPI" : ""
        return "\(m.width)x\(m.height)\(hidpi) @ \(Int(m.refreshRate.rounded()))Hz"
    }
}

enum VirtualScreenError: Error, CustomStringConvertible {
    case createFailed
    case applyFailed
    case notExternal(CGDirectDisplayID)
    case alreadyMirroring(CGDirectDisplayID)
    case noMode(ScreenSize, offered: String)
    case configFailed(Int32)

    var description: String {
        switch self {
        case .createFailed: return "could not create the virtual display (is another vdisplay or VDisplay already running?)"
        case .applyFailed: return "could not apply the virtual display settings"
        case .notExternal(let id): return "display \(id) is not a connected external monitor"
        case .alreadyMirroring(let id): return "display \(id) is already mirroring another display"
        case .noMode(let s, let offered): return "the virtual display has no \(s.key) mode (offered: \(offered))"
        case .configFailed(let e): return "display configuration failed (\(e))"
        }
    }
}

final class VirtualScreen {
    private var display: CGVirtualDisplay?
    private let sizes: [ScreenSize]
    private(set) var physical: CGDirectDisplayID = 0
    private(set) var size: ScreenSize
    /// Where the monitor sat in the arrangement before mirroring began.
    private var home: CGRect = .zero

    var id: CGDirectDisplayID { display?.displayID ?? 0 }
    var isMirroring: Bool { physical != 0 }

    /// Called on the main queue if macOS removes the virtual display.
    var onTerminated: (() -> Void)?

    /// Creates the virtual display object (not yet online).
    ///
    /// In a command-line process, call this BEFORE any other CoreGraphics display query:
    /// once such a process has read the display list, a virtual display created later
    /// comes up with no modes (seen on macOS 26.7). App processes are not affected.
    init(name: String, size: ScreenSize, serial: UInt32) throws {
        var all = ScreenSize.presets
        all.removeAll { $0 == size }
        all.insert(size, at: 0)  // the first mode is the initial one
        sizes = all
        self.size = size

        let desc = CGVirtualDisplayDescriptor()
        desc.name = name
        desc.vendorID = DisplayInfo.virtualVendor
        desc.productID = 0x0001
        desc.serialNum = serial
        desc.maxPixelsWide = all.map(\.width).max()! * 2
        desc.maxPixelsHigh = all.map(\.height).max()! * 2
        desc.sizeInMillimeters = CGSize(width: 600, height: 340)
        desc.queue = DispatchQueue(label: "vdisplay.virtual")
        desc.terminationHandler = { [weak self] _, _ in
            DispatchQueue.main.async { self?.onTerminated?() }
        }

        // A display with the same identity that was just released can take a moment
        // to go away; creation fails until it has.
        for attempt in 0..<20 {
            if let d = CGVirtualDisplay(descriptor: desc) { display = d; break }
            if attempt < 19 { Self.spin(0.2) }
        }
        guard display != nil else { throw VirtualScreenError.createFailed }
    }

    deinit { stop() }

    /// Brings the virtual display online at `size` and mirrors `physical` onto it.
    func mirror(_ physical: CGDirectDisplayID, refreshRate: Double? = nil) throws {
        guard let display else { throw VirtualScreenError.createFailed }
        guard DisplayInfo.externals().contains(physical) else { throw VirtualScreenError.notExternal(physical) }
        if CGDisplayMirrorsDisplay(physical) != 0 { throw VirtualScreenError.alreadyMirroring(physical) }

        let rate = refreshRate ?? {
            let r = CGDisplayCopyDisplayMode(physical)?.refreshRate ?? 0
            return r > 0 ? r : 60
        }()
        let home = CGDisplayBounds(physical)

        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        settings.modes = sizes.map { CGVirtualDisplayMode(width: $0.width, height: $0.height, refreshRate: rate) }
        guard display.apply(settings) else { throw VirtualScreenError.applyFailed }

        let mode = try waitForMode(size, timeout: 10)
        let vid = display.displayID
        try Self.configure { cfg in
            CGConfigureDisplayWithDisplayMode(cfg, vid, mode, nil)
            CGConfigureDisplayMirrorOfDisplay(cfg, physical, vid)
        }
        self.physical = physical
        self.home = home
        // macOS picks its own spot for a new mirror set, so position it afterwards.
        try placeAtHome()
    }

    /// Switches to another size while mirroring.
    func setSize(_ newSize: ScreenSize) throws {
        guard let display else { throw VirtualScreenError.createFailed }
        let mode = try waitForMode(newSize, timeout: 2)
        try Self.configure { cfg in CGConfigureDisplayWithDisplayMode(cfg, display.displayID, mode, nil) }
        size = newSize
        try placeAtHome()
    }

    /// Ends mirroring and removes the virtual display. Safe to call more than once.
    func stop() {
        if physical != 0 {
            let p = physical
            let h = home
            try? Self.configure { cfg in CGConfigureDisplayMirrorOfDisplay(cfg, p, kCGNullDirectDisplay) }
            // Put the monitor back where it was.
            try? Self.configure { cfg in CGConfigureDisplayOrigin(cfg, p, Int32(h.minX), Int32(h.minY)) }
            physical = 0
        }
        display = nil
    }

    var currentModeDescription: String { DisplayInfo.describe(CGDisplayCopyDisplayMode(id)) }

    // MARK: helpers

    /// Moves the mirror set to where the monitor was. When the new size is larger, the
    /// edge facing the main display stays put: a monitor left of or above the main
    /// display grows away from it rather than over it.
    private func placeAtHome() throws {
        let vid = id
        let w = CGFloat(size.width), h = CGFloat(size.height)
        let x = home.maxX <= 0 ? home.maxX - w : home.minX
        let y = home.maxY <= 0 ? home.maxY - h : home.minY
        try Self.configure { cfg in CGConfigureDisplayOrigin(cfg, vid, Int32(x), Int32(y)) }
    }

    private func waitForMode(_ target: ScreenSize, timeout: TimeInterval) throws -> CGDisplayMode {
        let vid = id
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let matches = { (m: CGDisplayMode) in m.width == Int(target.width) && m.height == Int(target.height) }
        var offered: [CGDisplayMode] = []
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            offered = (CGDisplayCopyAllDisplayModes(vid, opts) as? [CGDisplayMode]) ?? []
            if let m = offered.first(where: { matches($0) && $0.pixelWidth == Int(target.width) * 2 })
                ?? CGDisplayCopyDisplayMode(vid).flatMap({ matches($0) ? $0 : nil })
                ?? offered.first(where: matches) {
                return m
            }
            Self.spin(0.1)
        } while Date() < deadline
        let list = offered.isEmpty ? "none" : offered.map { DisplayInfo.describe($0) }.joined(separator: ", ")
        throw VirtualScreenError.noMode(target, offered: list)
    }

    private static func configure(_ body: (CGDisplayConfigRef) -> Void) throws {
        var cfg: CGDisplayConfigRef?
        var err = CGBeginDisplayConfiguration(&cfg)
        guard err == .success, let cfg else { throw VirtualScreenError.configFailed(err.rawValue) }
        body(cfg)
        err = CGCompleteDisplayConfiguration(cfg, .forSession)
        guard err == .success else { throw VirtualScreenError.configFailed(err.rawValue) }
    }

    private static func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(seconds))
    }
}
