// Claude Pet: a small creature that floats above every window and reports what Claude Code sessions are doing.
// It reads ~/.claude/pet/YYYY-MM-DD.jsonl, written by pet_hook.py. Build with ./build.sh.
import AppKit

let clay = NSColor(srgbRed: 0.84, green: 0.47, blue: 0.35, alpha: 1)
let ink = NSColor(srgbRed: 0.13, green: 0.12, blue: 0.11, alpha: 1)
let paper = NSColor(srgbRed: 0.97, green: 0.96, blue: 0.93, alpha: 0.97)
let faint = NSColor(srgbRed: 0.42, green: 0.40, blue: 0.37, alpha: 1)

let cell: CGFloat = 5            // one sprite pixel, in points
let liveFor = 1800.0             // a session drops off the bubble after 30 min of silence
let staleWork = 120.0            // "working" with no news for 2 min is treated as stopped
let sleepAfter = 600.0           // no news anywhere for 10 min: the pet sleeps
let bubbleFor = 12.0             // the bubble stays this long after the last update

// The body, without eyes. Ears on row 0, feet on the last row.
let body = [
    "...#......#...",
    "..###....###..",
    "..##########..",
    ".############.",
    ".############.",
    ".############.",
    ".############.",
    ".############.",
    "..##########..",
    "..#.#....#.#..",
]
let spriteW = CGFloat(body[0].count) * cell
let spriteH = CGFloat(body.count) * cell

struct Session {
    var project = ""
    var state = "idle"      // idle, working, waiting, done
    var text = ""
    var reply = ""
    var time = 0.0
    var ended = false
}

// Tails today's log and keeps one Session per session id.
final class Feed {
    var sessions: [String: Session] = [:]
    var lastTime = 0.0
    var onLive: ((String) -> Void)?
    private var path = ""
    private var offset: UInt64 = 0
    private let folder = NSString(string: "~/.claude/pet").expandingTildeInPath

    func poll() {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let today = "\(folder)/\(f.string(from: Date())).jsonl"
        let first = path.isEmpty
        if today != path { path = today; offset = 0 }
        guard let h = FileHandle(forReadingAtPath: path) else { return }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        if size < offset { offset = 0 }
        try? h.seek(toOffset: offset)
        guard let data = try? h.readToEnd(), let end = data.lastIndex(of: 10) else { return }
        offset += UInt64(end + 1)
        for line in data[data.startIndex...end].split(separator: 10) {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            apply(row, live: !first)
        }
    }

    private func apply(_ row: [String: Any], live: Bool) {
        guard let id = row["s"] as? String, let e = row["e"] as? String else { return }
        let x = row["x"] as? String ?? ""
        var s = sessions[id] ?? Session()
        s.project = row["p"] as? String ?? s.project
        s.time = row["t"] as? Double ?? Date().timeIntervalSince1970
        switch e {
        case "start": s.state = "idle"; s.text = "new session"; s.ended = false
        case "prompt": s.state = "working"; s.text = "thinking"; s.reply = ""
        case "tool": s.state = "working"; s.text = (row["sub"] != nil ? "agent · " : "") + x
        case "agent": s.state = "working"; s.text = x
        case "wait": s.state = "waiting"; s.text = x
        case "done": s.state = "done"; s.text = "done"; s.reply = x
        case "end": s.ended = true
        default: return
        }
        sessions[id] = s
        lastTime = max(lastTime, s.time)
        if live { onLive?(e) }
    }

    func live(_ now: Double) -> [Session] {
        sessions.values.filter { !$0.ended && now - $0.time < liveFor }.sorted { $0.time > $1.time }
    }

    func pruneOldLogs() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".jsonl") {
            let p = "\(folder)/\(name)"
            if let d = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date, d < cutoff {
                try? fm.removeItem(atPath: p)
            }
        }
    }
}

final class PetView: NSView {
    let feed = Feed()
    var pinned = false
    var bubbleAlpha: CGFloat = 0
    var hopStart = -10.0, hopLength = 0.28, hopHeight: CGFloat = 0
    var happyUntil = 0.0
    var eyeDx = 0
    var nextBlink = Date().timeIntervalSince1970 + 3, nextFidget = 0.0, nextGlance = 0.0, nextZ = 0.0
    var zs: [Double] = []           // start times of rising z's
    var downAt = NSPoint.zero
    var dragged = false

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var petRect: NSRect {
        NSRect(x: bounds.width - spriteW - 10, y: bounds.height - spriteH - 6, width: spriteW, height: spriteH)
    }

    func start() {
        feed.pruneOldLogs()
        feed.poll()
        feed.onLive = { [weak self] e in self?.react(e) }
        Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
    }

    func hop(_ height: CGFloat, _ length: Double) {
        let now = Date().timeIntervalSince1970
        if now - hopStart < hopLength && height <= hopHeight { return }   // a burst of tools reads as one hop
        hopStart = now; hopHeight = height; hopLength = length
    }

    func react(_ e: String) {
        let now = Date().timeIntervalSince1970
        switch e {
        case "tool", "agent": hop(5, 0.26); eyeDx = Int.random(in: -1...1)
        case "prompt": hop(7, 0.3); eyeDx = 0
        case "done": hop(13, 0.45); happyUntil = now + 3; eyeDx = 0
        case "wait": hop(9, 0.35); nextFidget = now + 2
        default: break
        }
    }

    func tick() {
        let now = Date().timeIntervalSince1970
        if Int(now * 30) % 8 == 0 { feed.poll() }   // read the log about four times a second
        let mood = self.mood(now)
        if mood == "waiting" && now > nextFidget { hop(3, 0.18); nextFidget = now + Double.random(in: 1.5...4.5) }
        if mood == "idle" && now > nextGlance { eyeDx = [-1, 0, 0, 1].randomElement()!; nextGlance = now + Double.random(in: 4...14) }
        if mood == "sleeping" && now > nextZ { zs.append(now); nextZ = now + Double.random(in: 1.8...3.5) }
        zs.removeAll { now - $0 > 3 }
        let show = pinned || mood == "waiting" || now - feed.lastTime < bubbleFor
        bubbleAlpha += ((show ? 1 : 0) - bubbleAlpha) * 0.15
        needsDisplay = true
    }

    func mood(_ now: Double) -> String {
        let live = feed.live(now)
        if live.contains(where: { $0.state == "waiting" }) { return "waiting" }
        if live.contains(where: { $0.state == "working" && now - $0.time < staleWork }) { return "working" }
        if now - feed.lastTime > sleepAfter { return "sleeping" }
        return "idle"
    }

    override func draw(_ dirty: NSRect) {
        let now = Date().timeIntervalSince1970
        let mood = self.mood(now)
        drawPet(now, mood)
        if bubbleAlpha > 0.02 { drawBubble(now, mood) }
    }

    func drawPet(_ now: Double, _ mood: String) {
        let p = min(1, max(0, (now - hopStart) / hopLength))
        let lift = hopHeight * CGFloat(4 * p * (1 - p))
        let sleeping = mood == "sleeping"
        var origin = petRect.origin
        origin.y -= lift
        if sleeping { origin.y += cell }        // slumped: one row lower, ears flat
        let rows = sleeping ? Array(body.dropFirst()) : body
        let px = { (c: CGFloat, r: CGFloat, w: CGFloat, h: CGFloat) in
            NSRect(x: origin.x + c * cell, y: origin.y + r * cell, width: w * cell, height: h * cell).fill()
        }
        clay.setFill()
        for (r, row) in rows.enumerated() {
            for (c, ch) in row.enumerated() where ch == "#" {
                if r == rows.count - 1 && lift > 1 && (c == 3 || c == 10) { continue }   // feet tuck in mid-air
                px(CGFloat(c), CGFloat(r), 1, 1)
            }
        }
        if mood == "waiting" { px(3, -1, 1, 1); px(10, -1, 1, 1) }   // ears up

        ink.setFill()
        let er: CGFloat = sleeping ? 3 : 4
        let blinking = now > nextBlink
        if now > nextBlink + 0.13 { nextBlink = now + Double.random(in: 2...7) }
        if sleeping || (blinking && mood != "waiting") {
            px(4, er + 1, 2, 0.4); px(8, er + 1, 2, 0.4)
        } else if now < happyUntil {
            for c in [4.0, 8.0] {   // ^ ^
                px(c, er + 1, 0.6, 0.6); px(c + 0.7, er + 0.4, 0.6, 0.6); px(c + 1.4, er + 1, 0.6, 0.6)
            }
        } else {
            let dx = CGFloat(eyeDx), dy: CGFloat = mood == "waiting" ? -1 : 0
            px(4 + dx, er + dy, 2, 2); px(8 + dx, er + dy, 2, 2)
        }

        if mood == "waiting" {
            let mark = NSAttributedString(string: "!", attributes: [.font: NSFont.systemFont(ofSize: 18, weight: .heavy), .foregroundColor: clay])
            mark.draw(at: NSPoint(x: origin.x + spriteW + 2, y: origin.y - 22))
        }
        for t in zs {
            let a = (now - t) / 3
            let z = NSAttributedString(string: "z", attributes: [.font: NSFont.systemFont(ofSize: 10 + CGFloat(a) * 5, weight: .semibold),
                                                                .foregroundColor: faint.withAlphaComponent(CGFloat(1 - a))])
            z.draw(at: NSPoint(x: origin.x + spriteW - 6 + CGFloat(a) * 10, y: origin.y - 6 - CGFloat(a) * 26))
        }
    }

    func drawBubble(_ now: Double, _ mood: String) {
        let width: CGFloat = 272, pad: CGFloat = 10, lineH: CGFloat = 17
        let sessions = Array(feed.live(now).prefix(3))
        let bold = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        let plain = NSFont.systemFont(ofSize: 11.5)
        let oneLine = NSMutableParagraphStyle()
        oneLine.lineBreakMode = .byTruncatingTail
        let wrap = NSMutableParagraphStyle()
        wrap.lineBreakMode = .byWordWrapping

        var lines: [NSAttributedString] = sessions.map { s in
            let glyph = ["working": "…", "waiting": "!", "done": "✓"][s.state] ?? "·"
            let stale = s.state == "working" && now - s.time > staleWork
            let line = NSMutableAttributedString(string: "\(glyph)  ", attributes: [.font: bold, .foregroundColor: s.state == "waiting" ? clay : faint])
            line.append(NSAttributedString(string: s.project + "  ", attributes: [.font: bold, .foregroundColor: ink]))
            line.append(NSAttributedString(string: stale ? "quiet" : s.text, attributes: [.font: plain, .foregroundColor: ink]))
            line.addAttribute(.paragraphStyle, value: oneLine, range: NSRange(location: 0, length: line.length))
            return line
        }
        if lines.isEmpty {
            lines = [NSAttributedString(string: mood == "sleeping" ? "nothing running" : "no live sessions",
                                        attributes: [.font: plain, .foregroundColor: faint])]
        }
        var reply: NSAttributedString?
        var replyH: CGFloat = 0
        if let top = sessions.first, top.state == "done", !top.reply.isEmpty {
            reply = NSAttributedString(string: top.reply, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: faint, .paragraphStyle: wrap])
            replyH = min(4 * 14.5, ceil(reply!.boundingRect(with: NSSize(width: width - 2 * pad, height: 400), options: .usesLineFragmentOrigin).height)) + 6
        }

        let h = pad * 2 + CGFloat(lines.count) * lineH + replyH
        let box = NSRect(x: bounds.width - width - 6, y: petRect.minY - 26 - h, width: width, height: h)
        NSGraphicsContext.current?.saveGraphicsState()
        defer { NSGraphicsContext.current?.restoreGraphicsState() }
        NSGraphicsContext.current?.cgContext.setAlpha(bubbleAlpha)
        NSGraphicsContext.current?.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        let shape = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
        let tailX = petRect.midX
        let tail = NSBezierPath()
        tail.move(to: NSPoint(x: tailX - 9, y: box.maxY - 1))
        tail.line(to: NSPoint(x: tailX + 2, y: box.maxY + 9))
        tail.line(to: NSPoint(x: tailX + 3, y: box.maxY - 1))
        shape.append(tail)
        paper.setFill(); shape.fill()
        ink.withAlphaComponent(0.25).setStroke(); shape.lineWidth = 1; shape.stroke()
        paper.setFill(); NSRect(x: tailX - 8.5, y: box.maxY - 1.5, width: 11, height: 2).fill()
        for (i, line) in lines.enumerated() {
            line.draw(with: NSRect(x: box.minX + pad, y: box.minY + pad + CGFloat(i) * lineH, width: width - 2 * pad, height: lineH),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        reply?.draw(with: NSRect(x: box.minX + pad, y: box.minY + pad + CGFloat(lines.count) * lineH + 4, width: width - 2 * pad, height: replyH - 6),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        NSGraphicsContext.current?.cgContext.endTransparencyLayer()
    }

    // Drag anywhere on the pet to move it. Click: pin or unpin the bubble. Double-click: bring Claude forward.
    override func mouseDown(with event: NSEvent) { downAt = event.locationInWindow; dragged = false }
    override func mouseDragged(with event: NSEvent) {
        if !dragged && hypot(event.locationInWindow.x - downAt.x, event.locationInWindow.y - downAt.y) > 3 {
            dragged = true
            window?.performDrag(with: event)
        }
    }
    override func mouseUp(with event: NSEvent) {
        if dragged { return }
        if event.clickCount == 2 {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Claude.app"))
        } else {
            pinned.toggle()
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: pinned ? "Unpin bubble" : "Pin bubble", action: #selector(togglePin), keyEquivalent: "").target = self
        m.addItem(withTitle: "Open Claude", action: #selector(openClaude), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Quit Claude Pet", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        return m
    }
    @objc func togglePin() { pinned.toggle() }
    @objc func openClaude() { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Claude.app")) }
}

final class Panel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var panel: Panel!

    func applicationDidFinishLaunching(_ note: Notification) {
        let size = NSSize(width: 300, height: 230)
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var origin = NSPoint(x: visible.maxX - size.width - 12, y: visible.minY + 8)
        if let saved = UserDefaults.standard.string(forKey: "origin") {
            let p = NSPointFromString(saved)
            if NSScreen.screens.contains(where: { $0.frame.intersects(NSRect(origin: p, size: size)) }) { origin = p }
        }
        panel = Panel(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        let view = PetView(frame: NSRect(origin: .zero, size: size))
        panel.contentView = view
        panel.orderFrontRegardless()
        view.start()
    }

    func windowDidMove(_ note: Notification) {
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: "origin")
    }
}

// ClaudePet --snapshot out.png: draw the pet and bubble for the current log into a PNG, then exit.
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
    let view = PetView(frame: NSRect(x: 0, y: 0, width: 300, height: 230))
    view.feed.poll()
    view.pinned = true
    view.bubbleAlpha = 1
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    exit(0)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
