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
let sitAfter = 60.0              // no news for a minute: it sits down
let energyHalfLife = 30.0        // how long a burst of activity stays in its body
let walkRange = 7                // how many sprite pixels it may wander left of home
let hoverGrace = 1.5             // the bubble stays this long after the pointer leaves the pet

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
// Every moment in the app comes from here, so the --film render can run on simulated time.
var clock: () -> Double = { Date().timeIntervalSince1970 }
let petSize = NSSize(width: 320, height: 330)   // room for three sessions and a reply above the pet

struct Session {
    var id = ""
    var project = ""
    var state = "idle"      // idle, working, waiting, done
    var task = ""           // the prompt that started the current turn
    var text = ""           // the latest step
    var reply = ""
    var time = 0.0
    var turnStart = 0.0
    var ended = false
    var unseen = false      // finished or asking, and you have not looked yet
}

// Tails today's log and keeps one Session per session id.
final class Feed {
    var sessions: [String: Session] = [:]
    var lastTime = 0.0
    var notableUntil = 0.0      // the bubble opens by itself for new tasks, requests and finishes, not every step
    var onLive: ((String) -> Void)?
    private var path = ""
    private var offset: UInt64 = 0
    private let folder = NSString(string: ProcessInfo.processInfo.environment["PET_DIR"] ?? "~/.claude/pet").expandingTildeInPath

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

    func apply(_ row: [String: Any], live: Bool) {
        guard let id = row["s"] as? String, let e = row["e"] as? String else { return }
        let x = row["x"] as? String ?? ""
        var s = sessions[id] ?? Session(id: id)
        if s.project.isEmpty { s.project = row["p"] as? String ?? "" }   // named after where it began, even if it moves
        s.time = row["t"] as? Double ?? clock()
        switch e {
        case "start": s.state = "idle"; s.text = "new session"; s.ended = false
        case "prompt": s.state = "working"; s.unseen = false; s.task = x; s.text = "thinking"; s.reply = ""; s.turnStart = s.time
        case "tool": s.state = "working"; s.text = (row["sub"] != nil ? "agent · " : "") + x
        case "agent": s.state = "working"; s.text = x
        case "wait": s.state = "waiting"; s.text = x; s.unseen = true
        case "done": s.state = "done"; s.text = s.turnStart > 0 ? "done in " + took(s.time - s.turnStart) : "done"; s.reply = x; s.unseen = true
        case "end": s.ended = true
        default: return
        }
        sessions[id] = s
        lastTime = max(lastTime, s.time)
        if e == "prompt" || e == "wait" || e == "done" { notableUntil = max(notableUntil, s.time + (e == "done" ? 20 : 8)) }
        if live { onLive?(e) }
    }

    func took(_ seconds: Double) -> String {
        seconds < 60 ? "\(Int(seconds))s" : seconds < 3600 ? "\(Int(seconds / 60))m" : "\(Int(seconds / 3600))h \(Int(seconds / 60) % 60)m"
    }

    func live(_ now: Double) -> [Session] {
        sessions.values.filter { !$0.ended && now - $0.time < liveFor }.sorted { a, b in
            let aw = a.state == "waiting", bw = b.state == "waiting"
            return aw != bw ? aw : a.time > b.time   // anything waiting on you first
        }
    }

    func markSeen() { for k in sessions.keys { sessions[k]?.unseen = false } }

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
    var nextBlink = clock() + 3, nextFidget = 0.0, nextGlance = 0.0, nextZ = 0.0
    var zs: [Double] = []           // start times of rising z's
    var energy = 0.0, energyAt = 0.0     // recent activity, 0 calm to 1 flat out; decays with energyHalfLife
    var walkX = 0, walkTarget = 0         // offset from home in sprite pixels (negative is left)
    var nextStep = 0.0, nextWalk = 0.0, stride = false
    var stretchUntil = 0.0
    var lastMood = ""
    var hoverUntil = 0.0
    var downAt = NSPoint.zero
    var dragged = false

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Hovering the pet opens the bubble and counts as having seen what it holds.
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        let home = petRect.insetBy(dx: -8, dy: -18)
        addTrackingArea(NSTrackingArea(rect: home.union(home.offsetBy(dx: -CGFloat(walkRange) * cell, dy: 0)), options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hoverUntil = .infinity }
    override func mouseExited(with event: NSEvent) { hoverUntil = clock() + hoverGrace; feed.markSeen() }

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
        let now = clock()
        if now - hopStart < hopLength && height <= hopHeight { return }   // a burst of tools reads as one hop
        hopStart = now; hopHeight = height; hopLength = length
    }

    func currentEnergy(_ now: Double) -> Double { energy * pow(0.5, (now - energyAt) / energyHalfLife) }

    func react(_ e: String) {
        let now = clock()
        if lastMood == "sleeping" { stretchUntil = now + 0.7; hopStart = now + 0.7 - hopLength }   // wake with a stretch first
        let calm = 1 - currentEnergy(now)
        energy = min(1, currentEnergy(now) + (e == "tool" || e == "agent" ? 0.06 : 0.03)); energyAt = now
        switch e {
        case "tool", "agent": hop(3 + 8 * CGFloat(calm * calm), 0.22 + 0.1 * calm); eyeDx = Int.random(in: -1...1)   // startled after a calm, steady when busy
        case "prompt": hop(7, 0.3); eyeDx = 0
        case "done": hop(13, 0.45); happyUntil = now + 3; eyeDx = 0
        case "wait": hop(9, 0.35); nextFidget = now + 2
        default: break
        }
    }

    func tick() {
        let now = clock()
        if Int(now * 30) % 8 == 0 { feed.poll() }   // read the log about four times a second
        let mood = self.mood(now)
        lastMood = mood
        if now > nextBlink + 0.13 { nextBlink = now + Double.random(in: 2...7) }
        if mood == "waiting" && now > nextFidget { hop(3, 0.18); nextFidget = now + Double.random(in: 1.5...4.5) }
        if mood == "idle" && now > nextGlance { eyeDx = [-1, 0, 0, 1].randomElement()!; nextGlance = now + Double.random(in: 4...14) }
        if mood == "sleeping" && now > nextZ { zs.append(now); nextZ = now + Double.random(in: 1.8...3.5) }
        zs.removeAll { now - $0 > 3 }
        // Busy stretches make it pace; calm brings it home. Steps are discrete, with pauses between walks.
        let e = currentEnergy(now)
        if e > 0.55 && walkX == walkTarget && now > nextWalk {
            walkTarget = (-walkRange...0).filter { abs($0 - walkX) >= 2 }.randomElement()!
            nextWalk = now + Double.random(in: 2...8)
        }
        if e < 0.3 || mood == "waiting" || mood == "sleeping" { walkTarget = 0 }
        if walkX != walkTarget && now > nextStep && now - hopStart > hopLength {
            walkX += walkTarget > walkX ? 1 : -1
            stride.toggle()
            eyeDx = walkTarget > walkX ? 1 : walkTarget < walkX ? -1 : eyeDx
            nextStep = now + 0.17
        }
        let show = pinned || mood == "waiting" || now < hoverUntil || now < feed.notableUntil
        bubbleAlpha += ((show ? 1 : 0) - bubbleAlpha) * 0.15
        needsDisplay = true
    }

    func mood(_ now: Double) -> String {
        let live = feed.live(now)
        if live.contains(where: { $0.state == "waiting" }) { return "waiting" }
        if live.contains(where: { $0.state == "working" && now - $0.time < staleWork }) { return "working" }
        if now - feed.lastTime > sleepAfter { return "sleeping" }
        if now - feed.lastTime > sitAfter { return "sitting" }
        return "idle"
    }

    override func draw(_ dirty: NSRect) {
        let now = clock()
        let mood = self.mood(now)
        drawPet(now, mood)
        if bubbleAlpha > 0.02 { drawBubble(now, mood) }
    }

    func drawPet(_ now: Double, _ mood: String) {
        let p = min(1, max(0, (now - hopStart) / hopLength))
        let lift = hopHeight * CGFloat(4 * p * (1 - p))
        let sleeping = mood == "sleeping"
        let stretching = now < stretchUntil
        let sitting = sleeping || (mood == "sitting" && lift == 0)
        var origin = petRect.origin
        origin.x += CGFloat(walkX) * cell
        origin.y -= lift
        var rows = body
        if sleeping { rows.removeFirst() }                      // ears flat
        if sitting { rows.removeLast() }                        // feet tucked under
        if stretching { rows.insert(rows[4], at: 4); origin.y -= cell }   // one row taller for a moment
        origin.y += spriteH - CGFloat(rows.count) * cell
        origin = NSPoint(x: origin.x.rounded(), y: origin.y.rounded())   // whole points, so rows never show seams mid-hop
        let px = { (c: CGFloat, r: CGFloat, w: CGFloat, h: CGFloat) in
            NSRect(x: origin.x + c * cell, y: origin.y + r * cell, width: w * cell, height: h * cell).fill()
        }
        clay.setFill()
        for (r, row) in rows.enumerated() {
            for (c, ch) in row.enumerated() where ch == "#" {
                let feet = !sitting && r == rows.count - 1
                if feet && lift > 1 && (c == 3 || c == 10) { continue }               // feet tuck in mid-air
                if feet && walkX != walkTarget && (stride ? c < 7 : c >= 7) { continue } // alternate feet while walking
                px(CGFloat(c), CGFloat(r), 1, 1)
            }
        }
        if mood == "waiting" { px(3, -1, 1, 1); px(10, -1, 1, 1) }   // ears up

        ink.setFill()
        let er: CGFloat = (sleeping ? 3 : 4) + (stretching ? 1 : 0)
        if now < happyUntil && !sleeping {
            for c in [4.0, 8.0] {   // ^ ^
                px(c, er + 1, 0.6, 0.6); px(c + 0.7, er + 0.4, 0.6, 0.6); px(c + 1.4, er + 1, 0.6, 0.6)
            }
        } else if sleeping || (now >= nextBlink && mood != "waiting") {
            px(4, er + 1, 2, 0.4); px(8, er + 1, 2, 0.4)
        } else {
            let dx = CGFloat(eyeDx), dy: CGFloat = mood == "waiting" ? -1 : 0
            px(4 + dx, er + dy, 2, 2); px(8 + dx, er + dy, 2, 2)
        }

        // One pip per live session over the head: clay working, ink finished and unseen, hollow quiet.
        let pips = Array(feed.live(now).prefix(6))
        let pipW: CGFloat = 5, pipGap: CGFloat = 4
        var pipX = origin.x + (spriteW - CGFloat(pips.count) * (pipW + pipGap) + pipGap) / 2
        let pipY = origin.y - (mood == "waiting" ? 17 : 12)
        for s in pips {
            let r = NSRect(x: pipX, y: pipY, width: pipW, height: pipW)
            let working = s.state == "working" && now - s.time < staleWork
            if s.state == "waiting" { (Int(now * 2) % 2 == 0 ? clay : ink).setFill(); r.fill() }
            else if working { clay.setFill(); r.fill() }
            else if s.unseen { ink.setFill(); r.fill() }
            else { faint.withAlphaComponent(0.6).setStroke(); NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5)).stroke() }
            pipX += pipW + pipGap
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
        let width: CGFloat = 292, pad: CGFloat = 10, lineH: CGFloat = 16
        let sessions = Array(feed.live(now).prefix(3))
        let bold = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        let plain = NSFont.systemFont(ofSize: 11.5)
        let oneLine = NSMutableParagraphStyle()
        oneLine.lineBreakMode = .byTruncatingTail

        let small = NSFont.systemFont(ofSize: 11)
        let inner = width - 2 * pad
        // The reply shown is the newest unseen finish, or the newest session if it just finished.
        let replyID = (sessions.first { $0.unseen && $0.state == "done" } ?? sessions.first { $0.state == "done" && $0.id == sessions.first?.id })?.id
        var items: [(text: NSAttributedString, height: CGFloat, gapAfter: CGFloat)] = []
        for s in sessions {
            let glyph = ["working": "…", "waiting": "!", "done": "✓"][s.state] ?? "·"
            let stale = s.state == "working" && now - s.time > staleWork
            let head = NSMutableAttributedString(string: "\(glyph)  ", attributes: [.font: bold, .foregroundColor: s.state == "waiting" ? clay : faint])
            head.append(NSAttributedString(string: s.project, attributes: [.font: bold, .foregroundColor: ink]))
            if !s.task.isEmpty { head.append(NSAttributedString(string: "   " + s.task, attributes: [.font: small, .foregroundColor: faint])) }
            var step = stale ? "quiet for " + feed.took(now - s.time) : s.text
            if s.state == "working" && !stale && s.turnStart > 0 { step += "  ·  " + feed.took(now - s.turnStart) }
            let body = NSMutableAttributedString(string: "     " + step, attributes: [.font: plain, .foregroundColor: s.state == "waiting" ? clay : ink])
            for l in [head, body] { l.addAttribute(.paragraphStyle, value: oneLine, range: NSRange(location: 0, length: l.length)) }
            items.append((head, lineH, 0))
            items.append((body, lineH, 6))
            if s.id == replyID && !s.reply.isEmpty {
                let indent = NSMutableParagraphStyle()
                indent.lineBreakMode = .byWordWrapping
                indent.firstLineHeadIndent = 17; indent.headIndent = 17
                let r = NSAttributedString(string: s.reply, attributes: [.font: small, .foregroundColor: faint, .paragraphStyle: indent])
                let rh = min(4 * 14, ceil(r.boundingRect(with: NSSize(width: inner, height: 400), options: .usesLineFragmentOrigin).height))
                items[items.count - 1].gapAfter = 2
                items.append((r, rh, 6))
            }
        }
        if items.isEmpty {
            items = [(NSAttributedString(string: mood == "sleeping" ? "nothing running" : "no live sessions",
                                         attributes: [.font: plain, .foregroundColor: faint]), lineH, 0)]
        }
        items[items.count - 1].gapAfter = 0
        let h = pad * 2 + items.reduce(0) { $0 + $1.height + $1.gapAfter }
        let box = NSRect(x: bounds.width - width - 6, y: petRect.minY - 30 - h, width: width, height: h)
        NSGraphicsContext.current?.saveGraphicsState()
        defer { NSGraphicsContext.current?.restoreGraphicsState() }
        NSGraphicsContext.current?.cgContext.setAlpha(bubbleAlpha)
        NSGraphicsContext.current?.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        let shape = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
        let tailX = petRect.midX + CGFloat(walkX) * cell
        let tail = NSBezierPath()
        tail.move(to: NSPoint(x: tailX - 9, y: box.maxY - 1))
        tail.line(to: NSPoint(x: tailX + 2, y: box.maxY + 9))
        tail.line(to: NSPoint(x: tailX + 3, y: box.maxY - 1))
        shape.append(tail)
        paper.setFill(); shape.fill()
        ink.withAlphaComponent(0.25).setStroke(); shape.lineWidth = 1; shape.stroke()
        paper.setFill(); NSRect(x: tailX - 8.5, y: box.maxY - 1.5, width: 11, height: 2).fill()
        var y = box.minY + pad
        for item in items {
            item.text.draw(with: NSRect(x: box.minX + pad, y: y, width: inner, height: item.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            y += item.height + item.gapAfter
        }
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
        let size = petSize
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

// ClaudePet --snapshot out.png [--closed]: draw the pet (and its bubble, unless --closed) for the current log into a PNG, then exit.
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
    let view = PetView(frame: NSRect(origin: .zero, size: petSize))
    view.feed.poll()
    view.bubbleAlpha = CommandLine.arguments.contains("--closed") ? 0 : 1
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    exit(0)
}

// ClaudePet --film out.png: play a scripted session on simulated time and lay chosen frames out as a contact sheet.
if let i = CommandLine.arguments.firstIndex(of: "--film"), i + 1 < CommandLine.arguments.count {
    var t = 1_000_000.0
    clock = { t }
    let view = PetView(frame: NSRect(origin: .zero, size: petSize))
    view.feed.onLive = { [weak view] e in view?.react(e) }
    view.feed.lastTime = t - 3600
    var script: [(Double, String, String)] = [(1, "prompt", "tidy the radio playlist")]
    for k in 0..<20 { script.append((2 + Double(k) * 1.4, "tool", "step \(k)")) }
    script += [(31, "wait", "wants to use Bash"), (36, "tool", "after"), (40, "done", "All done.")]
    let shots: [(Double, String)] = [(0.5, "asleep"), (1.2, "waking: stretch"), (2.12, "first hop: big"), (24.5, "busy hop: small"),
                                     (18, "pacing"), (21, "pacing"), (32, "asks"), (40.2, "done"), (105, "quiet: sits")]
    let cropW: CGFloat = spriteW + CGFloat(walkRange) * cell + 30, cropH: CGFloat = spriteH + 40
    let crop = NSRect(x: view.petRect.maxX + 10 - cropW, y: view.petRect.maxY + 6 - cropH, width: cropW, height: cropH)
    var frames: [(NSBitmapImageRep, String)] = []
    var next = 0
    for shot in shots.sorted(by: { $0.0 < $1.0 }) {
        while t < 1_000_000 + shot.0 {
            t += 1.0 / 30
            while next < script.count && 1_000_000 + script[next].0 <= t {
                view.feed.apply(["s": "film", "p": "demo", "e": script[next].1, "x": script[next].2, "t": t], live: true)
                next += 1
            }
            view.tick()
        }
        view.bubbleAlpha = 0
        let rep = view.bitmapImageRepForCachingDisplay(in: crop)!
        view.cacheDisplay(in: crop, to: rep)
        frames.append((rep, shot.1))
    }
    let cols = 3, labelH: CGFloat = 16
    let sheet = NSImage(size: NSSize(width: cropW * CGFloat(cols), height: (cropH + labelH) * CGFloat((frames.count + cols - 1) / cols)))
    sheet.lockFocusFlipped(true)
    NSColor.white.setFill(); NSRect(origin: .zero, size: sheet.size).fill()
    for (n, (rep, label)) in frames.enumerated() {
        let x = CGFloat(n % cols) * cropW, y = CGFloat(n / cols) * (cropH + labelH)
        rep.draw(in: NSRect(x: x, y: y, width: cropW, height: cropH), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: faint]).draw(at: NSPoint(x: x + 6, y: y + cropH))
        faint.withAlphaComponent(0.2).setFill(); NSRect(x: x, y: y, width: 1, height: cropH + labelH).fill()
    }
    sheet.unlockFocus()
    let out = NSBitmapImageRep(data: sheet.tiffRepresentation!)!
    try? out.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    exit(0)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
