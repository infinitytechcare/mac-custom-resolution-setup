// vdisplay - command-line front end for VirtualScreen.
//
//   vdisplay list
//   vdisplay run [--size 2560x1440] [--display <id>] [--hz <rate>]
//
// `run` keeps going until Ctrl-C, or until the monitor disconnects.

import AppKit
import CoreGraphics
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

func die(_ msg: String) -> Never {
    FileHandle.standardError.write("error: \(msg)\n".data(using: .utf8)!)
    exit(1)
}

func cmdList() {
    let ext = DisplayInfo.externals()
    if ext.isEmpty { print("No external display found."); return }
    print("External displays:")
    for d in ext {
        let b = CGDisplayBounds(d)
        let mirror = CGDisplayMirrorsDisplay(d)
        print("  id=\(d) vendor=\(CGDisplayVendorNumber(d)) model=\(CGDisplayModelNumber(d))"
            + " mode=\(DisplayInfo.describe(CGDisplayCopyDisplayMode(d)))"
            + " origin=(\(Int(b.origin.x)),\(Int(b.origin.y)))"
            + (mirror != 0 ? " mirroring=\(mirror)" : ""))
    }
}

func cmdRun(_ args: [String]) {
    var size = ScreenSize.presets[0]
    var chosen: CGDirectDisplayID?
    var hz: Double?

    var i = 0
    while i < args.count {
        let a = args[i]
        func value() -> String {
            i += 1
            guard i < args.count else { die("\(a) needs a value") }
            return args[i]
        }
        switch a {
        case "--size":
            let v = value()
            guard let s = ScreenSize(parsing: v) else { die("bad size '\(v)' (use WIDTHxHEIGHT, e.g. 2560x1440)") }
            size = s
        case "--display":
            let v = value()
            guard let id = UInt32(v) else { die("bad display id '\(v)'") }
            chosen = id
        case "--hz":
            let v = value()
            guard let r = Double(v), (24...240).contains(r) else { die("bad refresh rate '\(v)'") }
            hz = r
        default: die("unknown option '\(a)'")
        }
        i += 1
    }

    // Must come before any other display query in this process (see VirtualScreen.init).
    let screen: VirtualScreen
    do { screen = try VirtualScreen(name: "vdisplay \(size.key)", size: size, serial: 1) } catch { die("\(error)") }

    guard let physical = chosen ?? DisplayInfo.externals().first else { die("no external display found") }
    print("Physical display \(physical): \(DisplayInfo.describe(CGDisplayCopyDisplayMode(physical)))")
    do { try screen.mirror(physical, refreshRate: hz) } catch { die("\(error)") }
    print("Virtual display \(screen.id): \(screen.currentModeDescription)")
    print("Display \(physical) now mirrors it. Press Ctrl-C to restore.")

    func finish(_ why: String) -> Never {
        screen.stop()
        print("\nRestored display \(physical) (\(why)).")
        exit(0)
    }

    screen.onTerminated = { finish("virtual display removed by the system") }

    var sources: [DispatchSourceSignal] = []
    for sig in [SIGINT, SIGTERM, SIGHUP] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        src.setEventHandler { finish("signal \(sig)") }
        src.resume()
        sources.append(src)
    }

    // If the monitor goes away, stop: otherwise the virtual display stays behind as an
    // invisible extended screen that windows can get lost on.
    let watch = Timer(timeInterval: 2, repeats: true) { _ in
        if !DisplayInfo.online().contains(physical) { finish("monitor disconnected") }
    }
    RunLoop.main.add(watch, forMode: .common)

    // An NSApplication run loop (no Dock icon) keeps this process's view of the display
    // list current; a plain run loop goes stale and would miss the monitor going away.
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    withExtendedLifetime((screen, sources, watch)) { app.run() }
}

let argv = Array(CommandLine.arguments.dropFirst())
switch argv.first {
case "list": cmdList()
case "run": cmdRun(Array(argv.dropFirst()))
default:
    print("""
    usage: vdisplay list
           vdisplay run [--size 2560x1440] [--display <id>] [--hz <rate>]
    """)
    exit(argv.isEmpty ? 0 : 1)
}
