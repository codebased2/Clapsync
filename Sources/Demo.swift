// Self-test used by the automatic build: opens a folder, syncs it and writes the result.
// CLAPSYNC_FILM=1 also films the window.
//   CLAPSYNC_DEMO=/path/to/shoot CLAPSYNC_OUT=/path/to/output Clapsync.app/Contents/MacOS/Clapsync
import AppKit
import Foundation

@MainActor
enum Demo {
    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["CLAPSYNC_DEMO"], let out = env["CLAPSYNC_OUT"] else { return }
        Task { await run(URL(fileURLWithPath: folder), URL(fileURLWithPath: out)) }
    }

    private static func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    private static func run(_ folder: URL, _ out: URL) async {
        let state = AppState.shared
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        await pause(1.5)
        NSApp.activate(ignoringOtherApps: true)
        var found: NSWindow? = nil
        for _ in 0..<60 {
            found = NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.frame.width > 400 }
            if found != nil { break }
            await pause(0.5)
        }
        guard let win = found else { exit(3) }
        win.setFrame(NSRect(x: 60, y: 120, width: 1120, height: 500), display: true)
        await pause(0.5)

        let stop = CancelFlag()
        let id = win.windowNumber
        let filming = ProcessInfo.processInfo.environment["CLAPSYNC_FILM"] == "1"
        // film the window about ten times a second
        let film = Task.detached {
            var n = 0
            while filming && !stop.isSet {
                let t0 = Date()
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-o", "-l\(id)", out.appendingPathComponent(String(format: "f%04d.png", n)).path]
                try? p.run()
                p.waitUntilExit()
                n += 1
                let left = 0.1 - Date().timeIntervalSince(t0)
                if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1e9)) }
            }
        }
        state.add([folder])
        while state.busy { await pause(0.1) }
        await pause(2)
        state.sync()
        while state.busy { await pause(0.05) }
        await pause(3.5)
        stop.set()
        await film.value

        // a plain render of the window as well, in case screen capture isn't allowed
        if let v = win.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("render.png"))
        }
        state.export(to: out.appendingPathComponent("demo sync.xml"))
        var clips: [[String: Any]] = []
        for lane in state.timeline().lanes {
            for c in lane.clips {
                clips.append(["name": state.info(c.id)?.name ?? "", "lane": lane.name, "start": c.start, "group": c.group ?? 0,
                              "agreement": state.resultItem(c.id)?.agreement ?? -1])
            }
        }
        let info: [String: Any] = ["status": state.status, "alert": state.alertMessage ?? "", "clips": clips]
        if let d = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: out.appendingPathComponent("result.json"))
        }
        exit(0)
    }
}
