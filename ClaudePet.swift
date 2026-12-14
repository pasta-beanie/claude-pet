// Claude Pet: a small creature that floats above every window and reports what Claude Code sessions are doing.
// It reads ~/.claude/pet/YYYY-MM-DD.jsonl, written by pet_hook.py. Build with ./build.sh.
import AppKit

let clay = NSColor(srgbRed: 0.84, green: 0.47, blue: 0.35, alpha: 1)
let ink = NSColor(srgbRed: 0.13, green: 0.12, blue: 0.11, alpha: 1)
let paper = NSColor(srgbRed: 0.97, green: 0.96, blue: 0.93, alpha: 0.97)
let faint = NSColor(srgbRed: 0.42, green: 0.40, blue: 0.37, alpha: 1)

let cell: CGFloat = 5            // one sprite pixel, in points
let liveFor = 1800.0             // a session drops off the bubble after 30 min of silence
let finishedFor = 20.0           // a finished session leaves the bubble this long after finishing (unless its agents still work)
let staleWork = 120.0            // "working" with no news for 2 min is treated as stopped
let agentQuiet = 600.0           // a subagent with no news for 10 min is taken to have stopped (one long command can run that long)
let agentLines = 3               // running subagents listed under their session, before "+N more"
let stoppedFor = 600.0           // and after 10 min of that it leaves the bubble: most likely an interrupted turn
let forgetAfter = 7200.0         // sessions silent this long are dropped from memory
let insistAfter = 30.0           // a request unanswered this long makes the pet fidget harder
let sleepAfter = 600.0           // no news anywhere for 10 min: the pet sleeps
let sitAfter = 60.0              // no news for a minute: it sits down
let energyHalfLife = 30.0        // how long a burst of activity stays in its body
let walkRange = 7                // how many sprite pixels it may wander left of home
let historyCap = 1000            // updates kept per session
let messageLife = 5.0             // a new message stays this long, then fades
let fadeTime = 1.0               // and takes this long to go
let lingerAfterWork = 20.0       // once nothing is working or asking, the bubble waits this long, then hides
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
// A heart, drawn with 3-point pixels: smaller than the body's, but whole, so it stays crisp.
let heart = [
    ".#.#.",
    "#####",
    "#####",
    ".###.",
    "..#..",
]
let heartLife = 2.6              // seconds a heart takes to rise and fade
let spriteW = CGFloat(body[0].count) * cell
let spriteH = CGFloat(body.count) * cell
// Every moment in the app comes from here, so the --film render can run on simulated time.
var clock: () -> Double = { Date().timeIntervalSince1970 }
let petSize = NSSize(width: 320, height: 440)   // room for three sessions and a reply above the pet

struct Session {
    var id = ""
    var project = ""
    var folder = ""         // a fingerprint of the folder, so same-named folders elsewhere are not numbered together
    var state = "idle"      // idle, working, waiting, done
    var task = ""           // the prompt that started the current turn
    var text = ""           // the latest step
    var reply = ""
    var time = 0.0
    var firstTime = 0.0     // when the pet first heard of it, to number sessions that share a folder
    var turnStart = 0.0
    var stepTime = 0.0      // when the session's own step last changed
    var ended = false
    var unseen = false      // finished or asking, and you have not looked yet
    var agents: [String: Agent] = [:]   // subagents at work in this session, by id
    var agentEnd = 0.0      // when its last subagent finished, so a session that was waiting on them lingers like a finish
    var history: [Entry] = []           // every update, oldest first (the newest historyCap)
    var plan: [PlanItem] = []           // the session's task list, as Claude keeps it
    var briefs: [String: [String]] = [:]   // descriptions of subagents sent and not yet started, by type, in send order
    var titles: [String: String] = [:]     // a started subagent's description, by id

    var currentTask: (number: Int, text: String)? {
        plan.firstIndex { $0.status == "in_progress" }.map { ($0 + 1, plan[$0].text) }
    }

    // Applies a change logged by pet_hook.py: a whole new list, and/or moves on the current one.
    mutating func applyPlan(_ change: [String: Any]) {
        if let items = change["i"] as? [[Any]] {
            plan = items.map { PlanItem(text: $0.first as? String ?? "", status: $0.last as? String ?? "pending") }
        }
        if change["adv"] != nil {
            let current = plan.firstIndex { $0.status == "in_progress" }
            if let k = current { plan[k].status = "completed" }
            if let n = plan[((current ?? -1) + 1)...].firstIndex(where: { $0.status == "pending" }) { plan[n].status = "in_progress" }
        }
        for n in change["done"] as? [Int] ?? [] where n >= 1 && n <= plan.count { plan[n - 1].status = "completed" }
        if let n = change["start"] as? Int, n >= 1 && n <= plan.count { plan[n - 1].status = "in_progress" }
    }

    func busyAgents(_ now: Double) -> [Agent] { agents.values.filter { now - $0.time < agentQuiet }.sorted { $0.start < $1.start } }
    // Agents heard from in the last 2 min: only these count as working; quiet ones keep their line until agentQuiet.
    func activeAgents(_ now: Double) -> [Agent] { busyAgents(now).filter { now - $0.time < staleWork } }
}

struct PlanItem {
    var text = ""
    var status = "pending"  // pending, in_progress, completed
}

struct Entry {
    var time = 0.0
    var kind = ""           // prompt, report, tool, plan (a task started), wait, done, start, end, agent (a subagent's step)
    var text = ""
    var who = ""            // the subagent's type, for agent entries
}

struct Agent {
    var kind = "agent"
    var text = ""
    var time = 0.0          // its latest step
    var start = 0.0
}

// Tails today's log and keeps one Session per session id.
final class Feed {
    var sessions: [String: Session] = [:]
    var lastTime = 0.0
    var onLive: ((String) -> Void)?
    private var path = ""
    private var offset: UInt64 = 0
    private let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()
    private let folder = NSString(string: ProcessInfo.processInfo.environment["PET_DIR"] ?? "~/.claude/pet").expandingTildeInPath

    func poll() {
        let today = "\(folder)/\(day.string(from: Date())).jsonl"
        let first = path.isEmpty
        if first {   // sessions that ran across midnight keep their name and history
            var yesterday: UInt64 = 0
            let before = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
            read("\(folder)/\(day.string(from: before)).jsonl", &yesterday, live: false)
        }
        if today != path { path = today; offset = 0 }
        read(path, &offset, live: !first)
        let now = clock()
        sessions = sessions.filter { now - $0.value.time < forgetAfter }
    }

    // Applies the whole lines written to the file since offset, and moves offset past them.
    private func read(_ file: String, _ offset: inout UInt64, live: Bool) {
        guard let h = FileHandle(forReadingAtPath: file) else { return }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        if size < offset { offset = 0 }
        try? h.seek(toOffset: offset)
        guard let data = try? h.readToEnd(), let end = data.lastIndex(of: 10) else { return }
        offset += UInt64(end + 1)
        for line in data[data.startIndex...end].split(separator: 10) {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            apply(row, live: live)
        }
    }

    func apply(_ row: [String: Any], live: Bool) {
        guard let id = row["s"] as? String, let e = row["e"] as? String else { return }
        let x = row["x"] as? String ?? ""
        var s = sessions[id] ?? Session(id: id)
        if s.project.isEmpty { s.project = row["p"] as? String ?? "" }   // named after where it began, even if it moves
        if s.folder.isEmpty, let f = row["f"] as? String { s.folder = f }   // older rows have no fingerprint: take the first one that comes
        s.time = row["t"] as? Double ?? clock()
        if s.firstTime == 0 { s.firstTime = s.time }
        let sub = row["a"] as? String
        if e == "plan" {   // the task list changed: no new step, but a new task is worth a line in the history
            let before = s.currentTask?.text
            if let c = (try? JSONSerialization.jsonObject(with: Data(x.utf8))) as? [String: Any] { s.applyPlan(c) }
            if let task = s.currentTask, task.text != before { s.history.append(Entry(time: s.time, kind: "plan", text: task.text)) }
            sessions[id] = s
            lastTime = max(lastTime, s.time)
            return
        }
        // a subagent is called by the short description it was sent with, not its type ("general-purpose" five times says nothing)
        // shortcut: matched to its "sending" line by type, in send order, as petfeed.js does (two of one type starting out of order swap names); upgrade if the hook logs the description on start
        let kind = row["k"] as? String ?? "agent"
        if sub == nil && e == "tool" && x.hasPrefix("sending "), let r = x.range(of: " agent: ") {
            let type = String(x[x.index(x.startIndex, offsetBy: 8)..<r.lowerBound])
            if !type.contains(" ") {
                s.briefs[type, default: []].append(String(x[r.upperBound...]))
                if s.briefs[type]!.count > 8 { s.briefs[type]!.removeFirst() }   // a send that never started must not shift names for good
            }
        }
        if let a = sub, e == "agent", x.hasPrefix("started"), s.titles[a] == nil, var queue = s.briefs[kind], !queue.isEmpty {
            s.titles[a] = queue.removeFirst(); s.briefs[kind] = queue
        }
        let who = sub.map { s.titles[$0] ?? kind } ?? ""
        s.history.append(Entry(time: s.time, kind: sub != nil ? "agent" : e, text: e == "agent" ? String(x.split(separator: " ").first ?? "") : x, who: who))
        if s.history.count > historyCap { s.history.removeFirst(s.history.count - historyCap) }
        if let a = sub {   // a subagent's own step: it gets its own line and leaves the session's alone
            if e == "agent" && x.hasPrefix("finished") {
                if s.agents.removeValue(forKey: a) != nil { s.agentEnd = s.time }
            } else {
                s.agents[a] = Agent(kind: who, text: e == "agent" ? "starting" : x, time: s.time, start: s.agents[a]?.start ?? s.time)
            }
            sessions[id] = s
            lastTime = max(lastTime, s.time)
            if live { onLive?("tool") }
            return
        }
        switch e {
        case "report": s.state = "working"; s.text = x
        case "start": s.state = "idle"; s.text = "new session"; s.ended = false
        case "prompt": s.state = "working"; s.unseen = false; s.task = x; s.text = "thinking"; s.reply = ""; s.turnStart = s.time
        case "tool": s.state = "working"; s.text = (row["sub"] != nil ? "agent · " : "") + x
        case "agent": s.state = "working"; s.text = x
        case "wait": s.state = "waiting"; s.text = x; s.unseen = true
        case "done": s.state = "done"; s.text = s.turnStart > 0 ? "done in " + took(s.time - s.turnStart) : "done"; s.reply = x; s.unseen = true
            for k in s.plan.indices where s.plan[k].status == "in_progress" { s.plan[k].status = "completed" }   // the turn's last step is done
        case "end": s.ended = true
        default: return
        }
        s.stepTime = s.time
        sessions[id] = s
        lastTime = max(lastTime, s.time)
        if live { onLive?(e) }
    }

    func took(_ seconds: Double) -> String {
        seconds < 60 ? "\(Int(seconds))s" : seconds < 3600 ? "\(Int(seconds / 60))m" : "\(Int(seconds / 3600))h \(Int(seconds / 60) % 60)m"
    }

    func live(_ now: Double) -> [Session] {
        sessions.values.filter { s in
            !s.ended && now - s.time < liveFor && (!s.busyAgents(now).isEmpty
                || !(s.state == "done" && now - max(s.stepTime, s.agentEnd) > finishedFor) && !(s.state == "working" && now - s.time > stoppedFor))
        }.sorted { a, b in
            let aw = a.state == "waiting", bw = b.state == "waiting"
            return aw != bw ? aw : a.time > b.time   // anything waiting on you first
        }
    }

    // A session's name: its folder, numbered when live sessions share one ("claude 2"), oldest first.
    func name(_ s: Session, _ now: Double) -> String {
        let twins = live(now).filter { $0.project == s.project && $0.folder == s.folder }.sorted { $0.firstTime < $1.firstTime }
        guard twins.count > 1, let n = twins.firstIndex(where: { $0.id == s.id }) else { return s.project }
        return "\(s.project) \(n + 1)"
    }

    // When the oldest unanswered request was made, if any.
    func waitingSince(_ now: Double) -> Double? { live(now).filter { $0.state == "waiting" }.map { $0.stepTime }.min() }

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
    var bubbleAlpha: CGFloat = 0
    var hopStart = -10.0, hopLength = 0.28, hopHeight: CGFloat = 0
    var happyUntil = 0.0
    var eyeDx = 0
    var nextBlink = clock() + 3, nextFidget = 0.0, nextGlance = 0.0, nextZ = 0.0
    var zs: [Double] = []           // start times of rising z's
    var hearts: [(start: Double, dx: CGFloat)] = []   // rising hearts: when each left, and how far it leans
    var energy = 0.0, energyAt = 0.0     // recent activity, 0 calm to 1 flat out; decays with energyHalfLife
    var walkX = 0, walkTarget = 0         // offset from home in sprite pixels (negative is left)
    var nextStep = 0.0, nextWalk = 0.0, stride = false
    var stretchUntil = 0.0
    var lastMood = ""
    var lastDraw = 0.0, blinkShown = false
    var hoverUntil = 0.0, hovering = false
    var lastRunning = -Double.infinity   // when a session was last working or asking
    var openID: String?                 // the session whose full history is open in the bubble
    var scroll = 0, scrollAccum: CGFloat = 0
    var bubbleRect = NSRect.zero
    var hits: [(rect: NSRect, id: String)] = []   // clickable rows in the bubble
    var downAt = NSPoint.zero
    var dragged = false
    var quietUntil = 0.0                 // "Quiet for an hour": the bubble waits for a hover until then

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Hovering the pet, or the open bubble, keeps the bubble open; leaving counts as having seen what it holds.
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways], owner: self))
    }
    func hover(_ event: NSEvent?) {
        let p = event.map { convert($0.locationInWindow, from: nil) } ?? .zero
        let home = petRect.insetBy(dx: -8, dy: -18)
        let over = event != nil && (home.union(home.offsetBy(dx: -CGFloat(walkRange) * cell, dy: 0)).contains(p)
                                    || (bubbleAlpha > 0.5 && bubbleRect.insetBy(dx: -4, dy: -4).contains(p)))
        if over { hoverUntil = .infinity }
        else if hovering { hoverUntil = clock() + hoverGrace; feed.markSeen() }
        hovering = over
    }
    override func mouseMoved(with event: NSEvent) { hover(event) }
    override func mouseEntered(with event: NSEvent) { hover(event) }
    override func mouseExited(with event: NSEvent) { hover(nil) }

    // Only the pet and its open bubble take the mouse; clicks anywhere else in the panel's empty
    // box fall through to the window underneath (it sat over app buttons in the corner).
    func passClicksThrough() {
        guard let w = window else { return }
        let p = convert(w.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let home = petRect.insetBy(dx: -8, dy: -18)
        let over = home.union(home.offsetBy(dx: -CGFloat(walkRange) * cell, dy: 0)).contains(p)
            || (bubbleAlpha > 0.5 && bubbleRect.insetBy(dx: -4, dy: -4).contains(p))
        if w.ignoresMouseEvents == over { w.ignoresMouseEvents = !over }
    }

    var petRect: NSRect {
        NSRect(x: bounds.width - spriteW - 10, y: bounds.height - spriteH - 6, width: spriteW, height: spriteH)
    }

    func start() {
        feed.pruneOldLogs()
        feed.poll()
        feed.onLive = { [weak self] e in self?.react(e); self?.lastDraw = 0 }
        Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
    }

    func hop(_ height: CGFloat, _ length: Double) {
        let now = clock()
        if now - hopStart < hopLength && height <= hopHeight { return }   // a burst of tools reads as one hop
        hopStart = now; hopHeight = height; hopLength = length
    }

    // Hearts leave one after another, not in a clump, each leaning its own way as it rises.
    func love(_ count: Int) {
        let now = clock()
        let after = max(now, (hearts.map { $0.start }.max() ?? 0) + 0.85)
        for k in 0..<count { hearts.append((after + Double(k) * Double.random(in: 0.85...1.15), CGFloat.random(in: -14...14))) }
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
        case "done": hop(13, 0.45); happyUntil = now + 3; eyeDx = 0; love(3)
        case "wait": hop(9, 0.35); nextFidget = now + 2
        default: break
        }
    }

    func tick() {
        let now = clock()
        passClicksThrough()
        if Int(now * 30) % 8 == 0 { feed.poll() }   // read the log about four times a second
        let mood = self.mood(now)
        lastMood = mood
        if now > nextBlink + 0.13 { nextBlink = now + Double.random(in: 2...7) }
        if mood == "waiting" && now > nextFidget {   // fidgets, and harder once a request has gone unanswered a while
            let insist = now - (feed.waitingSince(now) ?? now) > insistAfter
            hop(insist ? 7 : 3, insist ? 0.26 : 0.18)
            nextFidget = now + (insist ? Double.random(in: 1...2.5) : Double.random(in: 1.5...4.5))
        }
        if mood == "idle" && now > nextGlance { eyeDx = [-1, 0, 0, 1].randomElement()!; nextGlance = now + Double.random(in: 4...14) }
        if mood == "sleeping" && now > nextZ { zs.append(now); nextZ = now + Double.random(in: 1.8...3.5) }
        zs.removeAll { now - $0 > 3 }
        hearts.removeAll { now - $0.start > heartLife }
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
        // The bubble is up while anything is working or asking, and for lingerAfterWork after; hovering brings it back.
        if mood == "working" || mood == "waiting" { lastRunning = now }
        let show: CGFloat = (now - lastRunning < lingerAfterWork && now > quietUntil) || now < hoverUntil || openID != nil ? 1 : 0
        bubbleAlpha = abs(show - bubbleAlpha) < 0.01 ? show : bubbleAlpha + (show - bubbleAlpha) * 0.15
        if bubbleAlpha == 0 || openID.map({ feed.sessions[$0] == nil }) == true { openID = nil }   // closed, or its session forgotten

        // Draw only while something moves. Otherwise once a second, for the clocks in the bubble.
        // Asleep, the drifting z's get 10 frames a second, not 30: it spends most nights like that.
        let blinking = now >= nextBlink && mood != "waiting"
        let moving = now - hopStart < hopLength || walkX != walkTarget || now < stretchUntil || mood == "waiting"
            || bubbleAlpha != show || blinking != blinkShown || !hearts.isEmpty || fading(now)
        let drifting = !zs.isEmpty && now - lastDraw > 0.1
        if moving || drifting || now - lastDraw > 1 {
            blinkShown = blinking
            lastDraw = now
            needsDisplay = true
        }
    }

    // How visible a message from time t is: whole for messageLife, then fading out over fadeTime.
    // Hovering brings every message back, and they fade again a moment after the pointer leaves.
    func fresh(_ t: Double, _ now: Double) -> CGFloat {
        if hoverUntil == .infinity || openID != nil { return 1 }
        let age = now - max(t, hoverUntil - messageLife)
        return CGFloat(min(1, max(0, 1 - (age - messageLife) / fadeTime)))
    }

    func fading(_ now: Double) -> Bool {
        feed.live(now).contains { s in
            ([s.stepTime] + s.busyAgents(now).map { $0.time }).contains { let v = fresh($0, now); return v > 0 && v < 1 }
        }
    }

    func mood(_ now: Double) -> String {
        let live = feed.live(now)
        if live.contains(where: { $0.state == "waiting" }) { return "waiting" }
        if live.contains(where: { ($0.state == "working" && now - $0.time < staleWork) || !$0.activeAgents(now).isEmpty }) { return "working" }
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
            let working = (s.state == "working" && now - s.time < staleWork) || !s.activeAgents(now).isEmpty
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
        for h in hearts where now >= h.start {
            let a = (now - h.start) / heartLife
            let size: CGFloat = 3
            let hx = origin.x + spriteW / 2 - 2.5 * size + h.dx * CGFloat(a), hy = origin.y - 32 - CGFloat(a) * 60
            clay.withAlphaComponent(CGFloat(min(1, 3 * (1 - a)))).setFill()   // full colour, then fades over the last third
            for (r, row) in heart.enumerated() {
                for (c, ch) in row.enumerated() where ch == "#" {
                    NSRect(x: (hx + CGFloat(c) * size).rounded(), y: (hy + CGFloat(r) * size).rounded(), width: size, height: size).fill()
                }
            }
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
        let all = feed.live(now)
        let sessions = Array(all.prefix(5))   // settled sessions are one line each, so five fit
        let bold = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        let plain = NSFont.systemFont(ofSize: 11.5)
        let oneLine = NSMutableParagraphStyle()
        oneLine.lineBreakMode = .byTruncatingTail

        let small = NSFont.systemFont(ofSize: 11)
        let inner = width - 2 * pad
        // The reply shown is the newest unseen finish, or the newest session if it just finished.
        let replyID = (sessions.first { $0.unseen && $0.state == "done" } ?? sessions.first { $0.state == "done" && $0.id == sessions.first?.id })?.id
        var items: [(text: NSAttributedString, height: CGFloat, gapAfter: CGFloat, id: String?, alpha: CGFloat)] = []
        if let id = openID, let s = feed.sessions[id] {
            items = historyItems(s, now, maxHeight: petRect.minY - 34 - 2 * pad, width: inner, lineH: lineH, bold: bold, plain: plain, small: small)
        }
        else { for s in sessions {
            let agents = s.busyAgents(now)
            let active = s.activeAgents(now)
            let onAgents = s.state == "done" && !active.isEmpty   // its turn ended, but agents it sent are still at work
            let glyph = onAgents ? "…" : ["working": "…", "waiting": "!", "done": "✓"][s.state] ?? "·"
            let stale = s.state == "working" && now - s.time > staleWork
            let head = NSMutableAttributedString(string: "\(glyph)  ", attributes: [.font: bold, .foregroundColor: s.state == "waiting" ? clay : faint])
            head.append(NSAttributedString(string: feed.name(s, now), attributes: [.font: bold, .foregroundColor: ink]))
            if !s.task.isEmpty { head.append(NSAttributedString(string: "   " + s.task, attributes: [.font: small, .foregroundColor: faint])) }
            let step = stale ? "quiet for " + feed.took(now - s.time)
                : onAgents ? "waiting on \(active.count) agent\(active.count == 1 ? "" : "s")" : s.text
            let since = s.state == "waiting" ? s.stepTime : s.state == "working" && !stale && s.turnStart > 0 ? s.turnStart : nil   // how long it has waited on you, or worked
            let after = since.map { "  ·  " + feed.took(now - $0) } ?? ""
            let body = NSMutableAttributedString(string: "     " + fit(step, before: after, font: plain, width: inner) + after,
                                                 attributes: [.font: plain, .foregroundColor: s.state == "waiting" ? clay : ink])
            for l in [head, body] { l.addAttribute(.paragraphStyle, value: oneLine, range: NSRange(location: 0, length: l.length)) }
            // The session's name stays; its new step, agent line and reply fade after messageLife.
            // A request stays until it is answered. Lines shrink away once mostly faded, so nothing jumps.
            let v = s.state == "waiting" || onAgents ? 1 : fresh(s.stepTime, now)
            let shrink = { (v: CGFloat) in min(1, v * 2) }
            items.append((head, lineH, 6, s.id, 1))
            if let task = s.currentTask, s.state != "done" {   // the running task stays while it runs
                let line = NSMutableAttributedString(string: "     ▸ ", attributes: [.font: bold, .foregroundColor: clay])
                line.append(NSAttributedString(string: task.text, attributes: [.font: plain, .foregroundColor: ink]))
                line.append(NSAttributedString(string: "  \(task.number)/\(s.plan.count)", attributes: [.font: small, .foregroundColor: faint]))
                line.addAttribute(.paragraphStyle, value: oneLine, range: NSRange(location: 0, length: line.length))
                items[items.count - 1].gapAfter = 0
                items.append((line, lineH, 6, s.id, 1))
            }
            if v > 0 {
                items[items.count - 1].gapAfter = 6 * (1 - shrink(v))
                items.append((body, lineH * shrink(v), 6, s.id, v))
            }
            // One line per running subagent, oldest first, for as long as it runs: its type, how long, and its
            // latest step (which fades like any step, leaving the agent's name in place).
            for a in agents.prefix(agents.count > agentLines ? agentLines - 1 : agentLines) {
                let quiet = now - a.time > staleWork
                let line = NSMutableAttributedString(string: "     ↳ " + a.kind, attributes: [.font: bold, .foregroundColor: faint])
                line.append(NSAttributedString(string: "  ·  " + feed.took(now - a.start), attributes: [.font: small, .foregroundColor: faint]))
                let va = quiet ? 1 : fresh(a.time, now)
                if va > 0 {
                    let what = NSMutableAttributedString(string: "   " + (quiet ? "quiet for " + feed.took(now - a.time) : a.text), attributes: [.font: small, .foregroundColor: faint])
                    what.addAttribute(.foregroundColor, value: faint.withAlphaComponent(va), range: NSRange(location: 0, length: what.length))
                    line.append(what)
                }
                line.addAttribute(.paragraphStyle, value: oneLine, range: NSRange(location: 0, length: line.length))
                items[items.count - 1].gapAfter = 0
                items.append((line, lineH, 6, s.id, 1))
            }
            if agents.count > agentLines {
                let line = NSAttributedString(string: "     ↳ +\(agents.count - agentLines + 1) more agents", attributes: [.font: small, .foregroundColor: faint, .paragraphStyle: oneLine])
                items[items.count - 1].gapAfter = 0
                items.append((line, lineH, 6, s.id, 1))
            }
            if s.id == replyID && !s.reply.isEmpty && v > 0 {
                let indent = NSMutableParagraphStyle()
                indent.lineBreakMode = .byWordWrapping
                indent.firstLineHeadIndent = 17; indent.headIndent = 17
                let r = NSAttributedString(string: s.reply, attributes: [.font: small, .foregroundColor: faint, .paragraphStyle: indent])
                let rh = min(4 * 14, ceil(r.boundingRect(with: NSSize(width: inner, height: 400), options: .usesLineFragmentOrigin).height))
                items[items.count - 1].gapAfter = 2
                items.append((r, rh * shrink(v), 6, s.id, v))
            }
        }
            // Busy sessions take several lines: drop the last ones whole until the bubble fits above the pet.
            var more = all.count - sessions.count
            let space = petRect.minY - 34 - 2 * pad
            let used = { items.reduce(0, { $0 + $1.height + $1.gapAfter }) }
            let room = more > 0 || used() > space ? space - (lineH + 6) : space   // the "+N more" line needs room only if it shows
            while used() > room, let last = items.last?.id, items.contains(where: { $0.id != last }) {
                items.removeAll { $0.id == last }
                more += 1
            }
            if more > 0 {
                items[items.count - 1].gapAfter = 6
                items.append((NSAttributedString(string: "+\(more) more session\(more == 1 ? "" : "s")", attributes: [.font: small, .foregroundColor: faint]), lineH, 0, nil, 1))
            }
        }
        if items.isEmpty {
            items = [(NSAttributedString(string: mood == "sleeping" ? "nothing running" : "no live sessions",
                                         attributes: [.font: plain, .foregroundColor: faint]), lineH, 0, nil, 1)]
        }
        items[items.count - 1].gapAfter = 0
        let h = pad * 2 + items.reduce(0) { $0 + $1.height + $1.gapAfter }
        let box = NSRect(x: bounds.width - width - 6, y: petRect.minY - 30 - h, width: width, height: h)
        bubbleRect = box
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
        hits = []
        for item in items {
            let r = NSRect(x: box.minX + pad, y: y, width: inner, height: item.height)
            NSGraphicsContext.current?.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.setAlpha(item.alpha)
            item.text.draw(with: NSRect(x: r.minX, y: r.minY, width: r.width, height: max(r.height, lineH)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            NSGraphicsContext.current?.restoreGraphicsState()
            if let id = item.id { hits.append((r.insetBy(dx: -pad, dy: -item.gapAfter / 2), id)) }
            y += item.height + item.gapAfter
        }
        NSGraphicsContext.current?.cgContext.endTransparencyLayer()
    }

    // The text, cut short with … so that it and what follows fit on one line of the bubble.
    // Measures at most a line's worth of characters, and finds the cut by halving, so long text stays cheap.
    func fit(_ text: String, before tail: String, font: NSFont, width: CGFloat) -> String {
        let w = { (t: String) in NSAttributedString(string: "     " + t + tail, attributes: [.font: font]).size().width }
        let chars = Array(text.prefix(200))
        if chars.count == text.count && w(text) <= width { return text }
        var lo = 0, hi = chars.count   // the longest prefix that fits with "…" lies in lo...hi
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if w(String(chars[..<mid]) + "…") <= width { lo = mid } else { hi = mid - 1 }
        }
        return String(chars[..<lo]).trimmingCharacters(in: .whitespaces) + "…"
    }

    // One session's updates, newest first, from the scroll position down, as many as fit.
    func historyItems(_ s: Session, _ now: Double, maxHeight: CGFloat, width: CGFloat, lineH: CGFloat,
                      bold: NSFont, plain: NSFont, small: NSFont) -> [(text: NSAttributedString, height: CGFloat, gapAfter: CGFloat, id: String?, alpha: CGFloat)] {
        let row = NSMutableParagraphStyle()
        row.lineBreakMode = .byTruncatingTail
        row.tabStops = [NSTextTab(textAlignment: .left, location: 40)]
        row.headIndent = 40
        let head = NSMutableAttributedString(string: "‹  ", attributes: [.font: bold, .foregroundColor: faint])
        head.append(NSAttributedString(string: feed.name(s, now), attributes: [.font: bold, .foregroundColor: ink]))
        if !s.task.isEmpty { head.append(NSAttributedString(string: "   " + s.task, attributes: [.font: small, .foregroundColor: faint])) }
        head.addAttribute(.paragraphStyle, value: row, range: NSRange(location: 0, length: head.length))
        var out: [(text: NSAttributedString, height: CGFloat, gapAfter: CGFloat, id: String?, alpha: CGFloat)] = [(head, lineH, 6, "back", 1)]

        let entries = Array(s.history.reversed())
        scroll = min(scroll, max(0, entries.count - 1))
        var used = lineH + 6 + lineH + 4   // the header, and the footer below
        var shown = 0
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm"
        for e in entries.dropFirst(scroll) {
            let age = now - e.time
            let when = age < 60 ? "now" : age < 3600 ? "\(Int(age / 60))m" : clock.string(from: Date(timeIntervalSince1970: e.time))
            let line = NSMutableAttributedString(string: when + "\t", attributes: [.font: small, .foregroundColor: faint])
            var wraps = false
            switch e.kind {
            case "prompt":
                line.append(NSAttributedString(string: "you  ", attributes: [.font: bold, .foregroundColor: ink]))
                line.append(NSAttributedString(string: e.text, attributes: [.font: plain, .foregroundColor: ink]))
            case "done":
                line.append(NSAttributedString(string: "✓  ", attributes: [.font: bold, .foregroundColor: ink]))
                line.append(NSAttributedString(string: e.text.isEmpty ? "done" : e.text, attributes: [.font: small, .foregroundColor: ink]))
                wraps = true
            case "plan":
                line.append(NSAttributedString(string: "▸  ", attributes: [.font: bold, .foregroundColor: clay]))
                line.append(NSAttributedString(string: e.text, attributes: [.font: bold, .foregroundColor: ink]))
            case "wait":
                line.append(NSAttributedString(string: "!  " + e.text, attributes: [.font: plain, .foregroundColor: clay]))
            case "agent":
                line.append(NSAttributedString(string: "↳ " + e.who + "  ", attributes: [.font: bold, .foregroundColor: faint]))
                line.append(NSAttributedString(string: e.text, attributes: [.font: small, .foregroundColor: faint]))
            case "report", "start", "end":
                line.append(NSAttributedString(string: e.text, attributes: [.font: small, .foregroundColor: faint]))
            default:
                line.append(NSAttributedString(string: e.text, attributes: [.font: plain, .foregroundColor: ink]))
            }
            let style = row.mutableCopy() as! NSMutableParagraphStyle
            if wraps { style.lineBreakMode = .byWordWrapping }
            line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
            let h = wraps ? min(3 * 14, ceil(line.boundingRect(with: NSSize(width: width, height: 400), options: .usesLineFragmentOrigin).height)) : lineH
            if used + h + 2 > maxHeight { break }
            out.append((line, h, 2, nil, 1))
            used += h + 2
            shown += 1
        }
        let rest = entries.count - scroll - shown
        let foot = entries.isEmpty ? "no updates yet"
            : rest > 0 ? "\(entries.count) updates · scroll for \(rest) older"
            : scroll > 0 ? "\(entries.count) updates · that is the first" : "\(entries.count) updates"
        out[out.count - 1].gapAfter = 4
        out.append((NSAttributedString(string: foot, attributes: [.font: small, .foregroundColor: faint.withAlphaComponent(0.8)]), lineH, 0, nil, 1))
        return out
    }

    override func scrollWheel(with event: NSEvent) {
        guard openID != nil else { return }
        scrollAccum -= event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 16 : event.scrollingDeltaY
        let lines = Int(scrollAccum)
        if lines != 0 { scroll = max(0, scroll + lines); scrollAccum -= CGFloat(lines); lastDraw = 0 }
    }

    // Drag anywhere on the pet to move it. Click it for hearts. Double-click: bring Claude forward.
    // Click a session in the bubble: open its history. Click the history's header: back to all sessions.
    override func mouseDown(with event: NSEvent) { downAt = event.locationInWindow; dragged = false }
    override func mouseDragged(with event: NSEvent) {
        if !dragged && hypot(event.locationInWindow.x - downAt.x, event.locationInWindow.y - downAt.y) > 3 {
            dragged = true
            window?.performDrag(with: event)
        }
    }
    override func mouseUp(with event: NSEvent) {
        if dragged { return }
        let p = convert(event.locationInWindow, from: nil)
        if bubbleAlpha > 0.5 && bubbleRect.contains(p) {
            if let hit = hits.first(where: { $0.rect.contains(p) }) {
                if hit.id == "back" { openID = nil } else { openID = hit.id; scroll = 0 }
                lastDraw = 0
            }
            return
        }
        if event.clickCount == 2 {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Claude.app"))
        } else {
            love(Int.random(in: 1...2))   // being petted
            happyUntil = clock() + 1.2
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: "Open Claude", action: #selector(openClaude), keyEquivalent: "").target = self
        m.addItem(withTitle: clock() < quietUntil ? "Stop Being Quiet" : "Quiet for an Hour", action: #selector(toggleQuiet), keyEquivalent: "").target = self
        m.addItem(withTitle: "Move to the Corner", action: #selector(moveHome), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Quit Claude Pet", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        return m
    }
    @objc func openClaude() { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Claude.app")) }
    // Quiet: the pet still hops and its pips still show, but the bubble only opens on a hover.
    @objc func toggleQuiet() { quietUntil = clock() < quietUntil ? 0 : clock() + 3600; lastDraw = 0 }
    @objc func moveHome() { window?.setFrameOrigin(homeOrigin()) }
}

// The bottom-right corner of the main screen, where the pet starts.
func homeOrigin() -> NSPoint {
    let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    return NSPoint(x: visible.maxX - petSize.width - 12, y: visible.minY + 8)
}

// Whether at least half of the pet itself (not its empty window) shows on some screen, for a window at origin.
func petVisible(at origin: NSPoint) -> Bool {
    let pet = NSRect(x: origin.x + petSize.width - spriteW - 10, y: origin.y + 6, width: spriteW, height: spriteH)
    return NSScreen.screens.contains { s in
        let seen = s.visibleFrame.intersection(pet)
        return !seen.isNull && seen.width * seen.height >= pet.width * pet.height / 2
    }
}

let claudeAppID = "com.anthropic.claudefordesktop"

final class Panel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var panel: Panel!

    func applicationDidFinishLaunching(_ note: Notification) {
        let size = petSize
        var origin = homeOrigin()
        if let saved = UserDefaults.standard.string(forKey: "origin"), petVisible(at: NSPointFromString(saved)) { origin = NSPointFromString(saved) }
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
        // A display unplugged or rearranged can strand the pet off screen: bring it back to the corner.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let panel = self?.panel, !petVisible(at: panel.frame.origin) else { return }
            panel.setFrameOrigin(homeOrigin())
        }
        // Ben, 14 Dec 2026: the pet steps aside while the Claude app is in front, and comes back after.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let front = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.stepAside(front?.bundleIdentifier == claudeAppID)
        }
        stepAside(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == claudeAppID)
    }

    func stepAside(_ hide: Bool) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            if !hide { panel.alphaValue = 0; panel.orderFrontRegardless() }
            panel.animator().alphaValue = hide ? 0 : 1
        }, completionHandler: { [weak self] in
            guard let panel = self?.panel, hide, panel.alphaValue == 0 else { return }
            panel.orderOut(nil)   // out of the window list too, so it takes no clicks while hidden
        })
    }

    func windowDidMove(_ note: Notification) {
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: "origin")
    }
}

// ClaudePet --snapshot out.png [--closed | --history] [--scale 3]: draw the pet (and its bubble, unless --closed; --history opens the newest session) for the current log into a PNG, then exit.
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
    let view = PetView(frame: NSRect(origin: .zero, size: petSize))
    view.feed.poll()
    view.bubbleAlpha = CommandLine.arguments.contains("--closed") ? 0 : 1
    if CommandLine.arguments.contains("--history") { view.openID = view.feed.live(clock()).first?.id }
    let args = CommandLine.arguments
    let scale = args.firstIndex(of: "--scale").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 2
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale), pixelsHigh: Int(view.bounds.height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = view.bounds.size   // points stay the same; pixels per point set the sharpness
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    exit(0)
}

// ClaudePet --film out.png: play a scripted session on simulated time and lay chosen frames out as a contact sheet.
if let i = CommandLine.arguments.firstIndex(of: "--film"), i + 1 < CommandLine.arguments.count {
    var t = 1_000_000.0
    clock = { t }
    setenv("PET_DIR", "/nonexistent", 1)   // only the script plays: no real sessions from the log
    let view = PetView(frame: NSRect(origin: .zero, size: petSize))
    view.feed.onLive = { [weak view] e in view?.react(e) }
    view.feed.lastTime = t - 3600
    var script: [(Double, String, String)] = [(1, "prompt", "tidy the radio playlist")]
    for k in 0..<20 { script.append((2 + Double(k) * 1.4, "tool", "step \(k)")) }
    script += [(31, "wait", "wants to use Bash"), (70, "tool", "after"), (74, "done", "All done.")]
    let shots: [(Double, String)] = [(0.5, "asleep"), (1.2, "waking: stretch"), (2.12, "first hop: big"), (24.5, "busy hop: small"),
                                     (18, "pacing"), (21, "pacing"), (32, "asks"), (74.2, "done"), (76.2, "hearts rise"), (140, "quiet: sits")]
    let cropW: CGFloat = spriteW + CGFloat(walkRange) * cell + 30, cropH: CGFloat = spriteH + 95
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
