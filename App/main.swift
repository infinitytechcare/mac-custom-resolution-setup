// VDisplay - menu bar app that gives a low-resolution external monitor more workspace.

import AppKit
import ServiceManagement

final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let defaults = UserDefaults.standard

    private var screen: VirtualScreen?
    private var busy = false
    private var message: String?
    private var names: [CGDirectDisplayID: String] = [:]
    private var knownMonitors: Set<String> = []
    private var pendingReconcile: DispatchWorkItem?
    private var pollTimer: Timer?

    // MARK: settings

    private var size: ScreenSize {
        get { defaults.string(forKey: "size").flatMap(ScreenSize.init(parsing:)) ?? ScreenSize.presets[0] }
        set { defaults.set(newValue.key, forKey: "size") }
    }

    private var preferredMonitor: String? {
        get { defaults.string(forKey: "monitor") }
        set { defaults.set(newValue, forKey: "monitor") }
    }

    private var autoOn: Bool {
        get { defaults.bool(forKey: "autoOn") }
        set { defaults.set(newValue, forKey: "autoOn") }
    }

    // MARK: lifecycle

    func applicationDidFinishLaunching(_ note: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        updateIcon()

        CGDisplayRegisterReconfigurationCallback({ _, flags, info in
            guard let info, !flags.contains(.beginConfigurationFlag) else { return }
            let me = Unmanaged<AppController>.fromOpaque(info).takeUnretainedValue()
            DispatchQueue.main.async { me.scheduleReconcile() }
        }, Unmanaged.passUnretained(self).toOpaque())

        // Safety net in case a reconfiguration event is missed.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.reconcile() }

        reconcile()  // also turns on at launch when "Turn On When Monitor Connects" is set
    }

    func applicationWillTerminate(_ note: Notification) {
        screen?.stop()
    }

    // MARK: on / off

    private func targetMonitor() -> CGDirectDisplayID? {
        let ext = DisplayInfo.externals()
        if let want = preferredMonitor, let id = ext.first(where: { DisplayInfo.key($0) == want }) { return id }
        return ext.first
    }

    private func turnOn() {
        guard screen == nil, !busy else { return }
        guard let physical = targetMonitor() else { message = "No external monitor connected."; return }
        busy = true
        defer { busy = false; updateIcon() }
        do {
            let s = try VirtualScreen(name: "VDisplay", size: size, serial: 2)
            s.onTerminated = { [weak self] in
                self?.screen = nil
                self?.message = "macOS removed the virtual display."
                self?.updateIcon()
            }
            try s.mirror(physical)
            screen = s
            message = nil
        } catch {
            message = "Could not turn on: \(error)"
        }
    }

    private func turnOff() {
        screen?.stop()
        screen = nil
        updateIcon()
    }

    private func scheduleReconcile() {
        pendingReconcile?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reconcile() }
        pendingReconcile = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// Reacts to monitors coming and going.
    private func reconcile() {
        guard !busy else { return }
        let online = DisplayInfo.online()
        if let s = screen, !online.contains(s.physical) {
            turnOff()
            message = "Monitor disconnected, so VDisplay turned off."
        }
        let present = Set(DisplayInfo.externals().map(DisplayInfo.key))
        if screen == nil, autoOn, let t = targetMonitor(), !knownMonitors.contains(DisplayInfo.key(t)) {
            turnOn()
        }
        knownMonitors = present
    }

    // MARK: menu

    private func updateIcon() {
        guard let button = statusItem.button else { return }
        let on = screen != nil
        let image = NSImage(systemSymbolName: on ? "display.2" : "display",
                            accessibilityDescription: on ? "VDisplay on" : "VDisplay off")
        image?.isTemplate = true
        button.image = image
        button.title = image == nil ? "VD" : ""
        button.toolTip = on ? "VDisplay: \(size.label)" : "VDisplay: off"
    }

    private func name(of id: CGDirectDisplayID) -> String {
        for s in NSScreen.screens {
            if let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                names[n.uint32Value] = s.localizedName
            }
        }
        return names[id] ?? "Display \(CGDisplayModelNumber(id))"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let monitors = DisplayInfo.externals()

        let status: String
        if let s = screen {
            status = "On: \(name(of: s.physical)) looks like \(s.size.label)"
        } else {
            status = monitors.isEmpty ? "Off: no external monitor" : "Off"
        }
        menu.addItem(disabled(status))
        if let message { menu.addItem(disabled(message)) }
        menu.addItem(.separator())

        let toggle = item(screen == nil ? "Turn On" : "Turn Off", #selector(toggle), key: "t")
        toggle.isEnabled = screen != nil || !monitors.isEmpty
        menu.addItem(toggle)
        menu.addItem(.separator())

        menu.addItem(disabled("Looks like"))
        let current = screen?.size ?? size
        for s in ScreenSize.presets where s != ScreenSize(width: 1920, height: 1080) {
            let it = item(s.label, #selector(selectSize(_:)))
            it.representedObject = s.key
            it.state = s == current ? .on : .off
            it.indentationLevel = 1
            menu.addItem(it)
        }
        menu.addItem(.separator())

        let monitorItem = NSMenuItem(title: "Monitor", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if monitors.isEmpty { sub.addItem(disabled("No external monitor")) }
        let chosen = screen?.physical ?? targetMonitor()
        for id in monitors {
            let it = item(name(of: id), #selector(selectMonitor(_:)))
            it.representedObject = DisplayInfo.key(id)
            it.state = id == chosen ? .on : .off
            sub.addItem(it)
        }
        monitorItem.submenu = sub
        menu.addItem(monitorItem)
        menu.addItem(.separator())

        let auto = item("Turn On When Monitor Connects", #selector(toggleAutoOn))
        auto.state = autoOn ? .on : .off
        menu.addItem(auto)
        let login = item("Open at Login", #selector(toggleLogin))
        switch SMAppService.mainApp.status {
        case .enabled: login.state = .on
        case .requiresApproval: login.state = .mixed
        default: login.state = .off
        }
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(item("Quit VDisplay", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        it.target = self
        return it
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        it.isEnabled = false
        return it
    }

    // MARK: actions

    @objc private func toggle() {
        message = nil
        screen == nil ? turnOn() : turnOff()
    }

    @objc private func selectSize(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let s = ScreenSize(parsing: key) else { return }
        size = s
        message = nil
        guard let screen else { return }
        do {
            try screen.setSize(s)
        } catch {
            message = "Could not change size: \(error)"
        }
        updateIcon()
    }

    @objc private func selectMonitor(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        preferredMonitor = key
        if let s = screen, DisplayInfo.key(s.physical) != key {
            turnOff()
            turnOn()
        }
    }

    @objc private func toggleAutoOn() {
        autoOn.toggle()
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
            message = nil
        } catch {
            message = "Open at Login failed: \(error.localizedDescription)"
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
