import AppKit
import SwiftUI

@Observable final class DemoRemote {
    static let shared = DemoRemote()
    var query = ""; var runTick = 0; var title = ""; var saveTick = 0; var findTick = 0
}

/// Drives demo mode through scripted scenes and renders the app's own windows to PNG frames.
@MainActor enum DemoDirector {
    static var out = URL(fileURLWithPath: "/")
    static var key = ""
    static var frames: [(String, Double)] = []
    static var sceneDir = URL(fileURLWithPath: "/")
    static var recording = false
    static var scale: CGFloat = 2
    static var activity: NSObjectProtocol?
    static let encoder = DispatchQueue(label: "encode", qos: .userInitiated)
    static var timings: [Double] = []

    static func start(store: CalendarStore) {
        guard let p = ProcessInfo.processInfo.environment["EZCAL_DIRECTOR"], store.isDemo else { return }
        out = URL(fileURLWithPath: p)
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "demo")
        Task { @MainActor in
            await sleep(3)
            guard let w = window else { print("no window"); exit(2) }
            w.setFrame(NSRect(x: 40, y: 40, width: 1480, height: 920), display: true)
            w.orderBack(nil)
            await sleep(1)
            await run(store, only: ProcessInfo.processInfo.environment["EZCAL_SCENES"])
            exit(0)
        }
    }

    static var window: NSWindow? { NSApp.windows.filter { $0.isVisible && $0.frame.width > 900 && $0.sheetParent == nil }.first }
    static func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    static func reset(_ s: CalendarStore) async {
        key = ""; s.sheet = nil; s.focusedEventID = nil; s.errorMessage = nil
        DemoRemote.shared.query = ""; DemoRemote.shared.title = ""
        s.goToday(); s.setMode(.week)
        await sleep(1.2)
    }

    static func rep(of v: NSView) -> NSBitmapImageRep? {
        guard let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(v.bounds.width * scale), pixelsHigh: Int(v.bounds.height * scale),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        r.size = v.bounds.size
        v.cacheDisplay(in: v.bounds, to: r); return r
    }

    static func render() -> CGImage? {
        guard let w = window, let base = w.contentView?.superview, let baseRep = rep(of: base) else { return nil }
        let size = base.bounds.size
        let W = Int(size.width * scale), H = Int(size.height * scale)
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        let full = CGRect(origin: .zero, size: size)
        ctx.addPath(CGPath(roundedRect: full, cornerWidth: 11, cornerHeight: 11, transform: nil)); ctx.clip()
        ctx.draw(baseRep.cgImage!, in: full)
        for (i, c) in [(0xFF5F57), (0xFEBC2E), (0x28C840)].enumerated() {
            ctx.setFillColor(CGColor(srgbRed: CGFloat(c >> 16 & 255) / 255, green: CGFloat(c >> 8 & 255) / 255, blue: CGFloat(c & 255) / 255, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: 12 + CGFloat(i) * 22, y: size.height - 35, width: 14, height: 14))
        }
        var sheet = w.attachedSheet
        while let s = sheet {
            if let v = s.contentView, let r = rep(of: v), let img = r.cgImage {
                ctx.setFillColor(CGColor(gray: 0, alpha: 0.08)); ctx.fill(full)
                let sz = v.bounds.size
                let rect = CGRect(x: (size.width - sz.width) / 2, y: max((size.height - sz.height) / 2, 20), width: sz.width, height: sz.height)
                let path = CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil)
                ctx.saveGState()
                ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 48, color: CGColor(gray: 0, alpha: 0.45))
                ctx.addPath(path); ctx.setFillColor(s.effectiveAppearance.name == .darkAqua ? CGColor(gray: 0.12, alpha: 1) : CGColor(gray: 1, alpha: 1)); ctx.fillPath()
                ctx.restoreGState()
                ctx.saveGState(); ctx.addPath(path); ctx.clip(); ctx.draw(img, in: rect); ctx.restoreGState()
            }
            sheet = s.attachedSheet
        }
        if !key.isEmpty {
            let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
            let attr: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 30, weight: .semibold), .foregroundColor: NSColor.white]
            let t = key as NSString, ts = t.size(withAttributes: attr)
            let box = NSRect(x: (size.width - max(ts.width + 44, 72)) / 2, y: 28, width: max(ts.width + 44, 72), height: 58)
            NSColor(white: 0.08, alpha: 0.86).setFill(); NSBezierPath(roundedRect: box, xRadius: 14, yRadius: 14).fill()
            t.draw(at: NSPoint(x: box.midX - ts.width / 2, y: box.midY - ts.height / 2), withAttributes: attr)
            NSGraphicsContext.restoreGraphicsState()
        }
        return ctx.makeImage()
    }

    nonisolated static func write(_ img: CGImage, _ url: URL) {
        try? NSBitmapImageRep(cgImage: img).representation(using: .bmp, properties: [:])?.write(to: url)
    }
    static func still(_ name: String) {
        if let i = render() { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("\(name).png")) }; print("still \(name)")
    }

    static var durations: [Double] = []
    /// One frame of the current state, shown for `seconds` in the finished clip (virtual time, so slow rendering doesn't matter).
    static func snap(_ seconds: Double) {
        guard let img = render() else { return }
        let f = String(format: "%05d.bmp", frames.count)
        let url = sceneDir.appendingPathComponent(f)
        encoder.async { write(img, url) }
        frames.append((f, seconds)); durations.append(seconds)
    }
    static func record(_ name: String, _ body: () async -> Void) async {
        scale = 1
        sceneDir = out.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: sceneDir, withIntermediateDirectories: true)
        frames = []; durations = []
        snap(1.0); await body(); await sleep(0.8); snap(1.8)
        encoder.sync {}
        var list = ""
        for f in frames { list += "file '\(f.0)'\nduration \(String(format: "%.3f", f.1))\n" }
        if let l = frames.last { list += "file '\(l.0)'\n" }
        try? list.write(to: sceneDir.appendingPathComponent("list.txt"), atomically: true, encoding: .utf8)
        print("clip \(name) \(frames.count) frames \(String(format: "%.1f", durations.reduce(0, +)))s")
    }

    static func press(_ k: String, _ hold: Double = 1.3, _ action: () -> Void) async {
        key = k; snap(0.45); action(); await sleep(0.9); snap(0.7); key = ""; await sleep(0.05); snap(max(hold - 0.5, 0.2))
    }
    static func type(_ text: String, into: (String) -> Void) async {
        var s = ""
        for c in text { s.append(c); into(s); await sleep(0.12); snap(0.08) }
        await sleep(0.4); snap(0.8)
    }

    static func run(_ s: CalendarStore, only: String?) async {
        let remote = DemoRemote.shared
        func want(_ n: String) -> Bool { only == nil || only!.split(separator: ",").contains(Substring(n)) }
        func today(_ h: Int, _ m: Int = 0) -> Date { Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date())! }
        func find(_ title: String) -> CalEvent? {
            s.navigableEvents.filter { $0.title == title && !$0.isOverlay }.min { abs($0.start.timeIntervalSinceNow) < abs($1.start.timeIntervalSinceNow) }
        }
        let priya = Attendee(email: "priya@example.com", name: "Priya Shah"), marcus = Attendee(email: "marcus@example.com", name: "Marcus Lee")
        func draft(_ title: String) -> EventDraft {
            var d = EventDraft(start: today(13), end: today(14), sourceId: s.calendars[0].id); d.title = title; return d
        }
        NSApp.appearance = NSAppearance(named: .aqua)

        if want("stills") {
            for (suffix, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSApp.appearance = NSAppearance(named: look)
                await reset(s); await sleep(0.6); still("week-\(suffix)")
                s.setMode(.month); await sleep(1.2); still("month-\(suffix)")
                await reset(s); s.setMode(.day); await sleep(1.2); still("day-\(suffix)")
                await reset(s); if let e = find("Design review") { s.focusedEventID = e.id; s.sheet = .detail(e) }; await sleep(1.4); still("detail-\(suffix)")
                await reset(s); s.openPalette(); await sleep(1.4); still("palette-\(suffix)")
                await reset(s); var d = draft("Design review with Priya"); d.attendees = [priya, marcus]; d.video = .zoom; s.sheet = .editor(d); await sleep(1.8); still("editor-\(suffix)")
                remote.findTick += 1; await sleep(2.2); still("findtime-\(suffix)")
                s.sheet = nil; await sleep(1)
            }
            NSApp.appearance = NSAppearance(named: .aqua)
        }
        if want("views") {
            await reset(s)
            await record("views") {
                await press("D", 1.6) { s.setMode(.day) }
                await press("5", 1.6) { s.setMode(.workWeek) }
                await press("M", 2.0) { s.setMode(.month) }
                await press("W", 1.4) { s.setMode(.week) }
                await press("]", 1.4) { s.step(1) }
                await press("T", 1.0) { s.goToday() }
            }
        }
        if want("create") {
            await reset(s)
            await record("create") {
                await press("N", 1.4) { s.sheet = .editor(draft("")) }
                await type("Coffee with Sam") { remote.title = $0 }
                await press("⌘ ↩", 2.0) { remote.saveTick += 1 }
            }
        }
        if want("move") {
            await reset(s)
            if let e = find("Acme call") { s.focusedEventID = e.id }
            await sleep(0.6)
            await record("move") {
                for _ in 0..<6 { await press("⌥ ↓", 0.7) { s.nudgeFocused(minutes: 15, resize: false) } }
                for _ in 0..<3 { await press("⌥ ⇧ ↓", 0.7) { s.nudgeFocused(minutes: 15, resize: true) } }
                for _ in 0..<2 { await press("⌥ ↑", 0.7) { s.nudgeFocused(minutes: -15, resize: false) } }
            }
        }
        if want("palette") {
            await reset(s); remote.query = ""
            await record("palette") {
                await press("⌘ K", 1.2) { s.openPalette() }
                await type("month view") { remote.query = $0 }
                await press("↩", 1.8) { remote.runTick += 1 }
                remote.query = ""
                await press("⌘ K", 1.0) { s.openPalette() }
                await type("next friday") { remote.query = $0 }
                await press("↩", 1.8) { remote.runTick += 1 }
                await press("W", 1.0) { s.setMode(.week) }
                await press("T", 0.8) { s.goToday() }
            }
        }
        if want("findtime") {
            await reset(s)
            await record("findtime") {
                await press("N", 1.2) { var d = draft(""); d.attendees = [priya, marcus]; s.sheet = .editor(d) }
                await type("Planning") { remote.title = $0 }
                await press("⌘ F", 3.2) { remote.findTick += 1 }
            }
        }
        if want("tasks") {
            await reset(s); remote.query = ""
            await record("tasks") {
                await press("⌘ K", 1.0) { s.openPalette() }
                await type("task: water the plants today 4pm") { remote.query = $0 }
                await press("↩", 2.4) { remote.runTick += 1 }
            }
        }
        if want("coworkers") {
            await reset(s)
            let names = s.people
            for p in names where s.isVisible(p) { s.toggle(p) }
            await sleep(1)
            await record("coworkers") {
                for p in names { await press("Show \(p.name.split(separator: " ")[0])", 1.5) { s.toggle(p) } }
            }
        }
        if want("details") {
            await reset(s)
            await record("details") {
                if let e = find("Design review") {
                    await press("↓", 1.0) { s.focusedEventID = e.id }
                    await press("↩", 3.2) { s.sheet = .detail(e) }
                    await press("esc", 1.0) { s.sheet = nil }
                }
            }
        }
    }
}
