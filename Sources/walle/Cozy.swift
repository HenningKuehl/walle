import Foundation
import CoreServices
import WalleCore

// `walle cozy`: walle hangs out in its little room while your agents work. Every file an agent
// writes drips out of that agent's pipe; the pile is what's ready to clean. Real data, cozy pace.

// MARK: - file events from agent folders

final class AgentWatcher {
    struct Hit { let path: String; let bytes: Int64 }
    private var stream: FSEventStreamRef?
    private let q = DispatchQueue(label: "walle.cozy.fsevents")
    let onHit: ([Hit]) -> Void

    init(onHit: @escaping ([Hit]) -> Void) { self.onHit = onHit }

    func watch(_ paths: [String]) {
        stop()
        let roots = paths.filter(isDir)
        guard !roots.isEmpty else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, n, paths, flags, _ in
            guard let info else { return }
            let me = Unmanaged<AgentWatcher>.fromOpaque(info).takeUnretainedValue()
            let arr = unsafeBitCast(paths, to: NSArray.self)
            var hits: [Hit] = []
            for i in 0..<n {
                let f = Int(flags[i])
                guard f & kFSEventStreamEventFlagItemIsFile != 0, f & kFSEventStreamEventFlagItemRemoved == 0,
                      f & (kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemModified) != 0,
                      let p = arr[i] as? String else { continue }
                var st = stat()
                let size: Int64 = lstat(p, &st) == 0 ? Int64(st.st_size) : 0
                hits.append(Hit(path: p, bytes: size))
            }
            if !hits.isEmpty { me.onHit(hits) }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, cb, &ctx, roots as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25, flags) else { return }
        FSEventStreamSetDispatchQueue(s, q)
        FSEventStreamStart(s)
        stream = s
    }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s)
        stream = nil
    }
}

// MARK: - the room

private struct Cell { var ch: Character = " "; var fg: Int? = nil; var bg: Int? = nil; var bold = false }

private struct Drop { var x: Int; var y: Double; var speed: Double; var ch: Character; var color: Int }

private enum Activity: Equatable { case idle, wander(Int), sweep, read, scan, nap }

private func xterm(_ c: Mascot.RGB) -> Int {
    let levels: [UInt8] = [0, 95, 135, 175, 215, 255]
    if let r = levels.firstIndex(of: c.r), let g = levels.firstIndex(of: c.g), let b = levels.firstIndex(of: c.b),
       !(c.r == c.g && c.g == c.b && !levels.contains(c.r)) { return 16 + 36 * r + 6 * g + b }
    return 232 + max(0, min(23, (Int(c.r) - 8) / 10))
}

func cmdCozy(_ a: Args) {
    guard T.tty, isatty(STDIN_FILENO) != 0 else { fail("walle cozy needs a terminal") }
    let lock = NSLock()
    let tmp = canonical((ProcessInfo.processInfo.environment["TMPDIR"] ?? "/tmp").trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty ? "/tmp" : "/" + (ProcessInfo.processInfo.environment["TMPDIR"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    var footprint: Footprint?
    var drops: [Drop] = []
    var pending: [(Agent, Int64, String)] = []
    var ticker: [String] = []
    var today: [Agent: Int64] = [:]
    var ready = LastScan.load().filter { $0.cleared }.reduce(Int64(0)) { $0 + $1.bytes }
    var scanning = false
    var lastScanCheck = Date.distantPast
    var bubble = "", bubbleUntil = Date.distantPast
    var rate: Double = 0
    var lastFree = (Date(), DiskStatus.current().free)
    var lastHit = Date()

    func agent(of p: String) -> Agent {
        if let a = footprint?.agentFor(p), a == .claude || a == .codex { return a }
        if p.contains("/.codex/") || p.contains("/codex") { return .codex }
        if p.contains("/.claude/") || p.contains("/claude-") || p.contains("/.local/share/claude") { return .claude }
        if p.hasPrefix(tmp + "/tmp.") || p.contains("/.git/") { return .codex }
        return .unknown
    }

    let watcher = AgentWatcher { hits in
        lock.lock(); defer { lock.unlock() }
        for h in hits.prefix(40) {
            if h.path.hasPrefix(Directive.dir) { continue }
            let ag = agent(of: h.path)
            pending.append((ag, h.bytes, h.path))
            today[ag, default: 0] += h.bytes
        }
        lastHit = Date()
        if pending.count > 200 { pending.removeFirst(pending.count - 200) }
        if let big = hits.max(by: { $0.bytes < $1.bytes }), big.bytes > 50_000_000 {
            let f = DateFormatter(); f.dateFormat = "HH:mm"
            let ag = agent(of: big.path)
            ticker.append("\(f.string(from: Date()))  \(ag == .unknown ? "agent" : ag.label) wrote \((big.path as NSString).lastPathComponent) · \(fmtBytes(big.bytes)) · \(tilde((big.path as NSString).deletingLastPathComponent))")
            if ticker.count > 2 { ticker.removeFirst() }
        }
    }
    let baseRoots = Footprint.homes.map { expand($0.0) } + [tmp, "/private/tmp"]
    watcher.watch(baseRoots)
    DispatchQueue.global(qos: .utility).async {
        let fp = Footprints.discover(directive: Directive.load())
        lock.lock(); footprint = fp; lock.unlock()
        watcher.watch(baseRoots + fp.deepWorkspaces.map(\.path))
    }

    // robot state
    var x = 6.0
    var act = Activity.idle
    var actUntil = Date().addingTimeInterval(4)
    var frame = 0
    var blinkAt = Date().addingTimeInterval(3)
    var dust: [(Int, Int, Int)] = []   // x, y, ttl
    var notes: [(Double, Double, Character)] = []
    var zs: [(Double, Double)] = []
    let stars: [(Int, Int)] = (0..<14).map { _ in (Int.random(in: 0..<200), Int.random(in: 0..<4)) }

    Screen.enter()
    var old = termios(); tcgetattr(STDIN_FILENO, &old); savedTermios = old
    var raw = old; raw.c_lflag &= ~tcflag_t(ICANON | ECHO)
    withUnsafeMutableBytes(of: &raw.c_cc) { $0[Int(VMIN)] = 0; $0[Int(VTIME)] = 0 }
    tcsetattr(STDIN_FILENO, TCSANOW, &raw)
    defer { tcsetattr(STDIN_FILENO, TCSANOW, &old); savedTermios = nil; watcher.stop(); Screen.leave() }

    func say(_ s: String, _ secs: Double = 5) { bubble = s; bubbleUntil = Date().addingTimeInterval(secs) }
    say("hi. I'll keep an eye on things.")

    var lastSize = (0, 0)
    while true {
        var b: UInt8 = 0
        if read(STDIN_FILENO, &b, 1) == 1 {
            switch b {
            case 113, 81, 27: return                                     // q / esc
            case 114, 82:                                                // r: review
                watcher.stop(); tcsetattr(STDIN_FILENO, TCSANOW, &old); Screen.leave()
                review(LastScan.load())
                print(T.dim("  back to cozy in a sec…")); usleep(1_200_000)
                Screen.enter(); tcsetattr(STDIN_FILENO, TCSANOW, &raw)
                watcher.watch(baseRoots + (footprint?.deepWorkspaces.map(\.path) ?? []))
                ready = LastScan.load().filter { $0.cleared }.reduce(Int64(0)) { $0 + $1.bytes }
            case 116, 84:                                                // t: next theme
                let names = Theme.all.map(\.0)
                let n = names[((names.firstIndex(of: Theme.name) ?? 0) + 1) % names.count]
                Theme.saved = n; var d = Directive.load(); d.theme = n; try? d.save()
                say("ooh, \(n).", 3)
            case 115, 83: act = .scan; actUntil = Date().addingTimeInterval(4); lastScanCheck = .distantPast   // s
            default: break
            }
        }

        let W = min(T.width, 110), H = min(Screen.height, 26)
        // Terminal resized: wipe everything, or old frames linger where the new one doesn't reach.
        if (T.width, Screen.height) != lastSize { lastSize = (T.width, Screen.height); T.write("\u{1B}[2J") }
        let floorY = H - 7
        let pileX = W - 18
        let now = Date()
        let night: Bool = { let h = Calendar.current.component(.hour, from: now); return h >= 20 || h < 7 }()
        lock.lock(); let late = now.timeIntervalSince(lastHit) > 600; lock.unlock()   // agents quiet for 10 min: nap

        // background: refresh the pile from a rules scan every 15 minutes
        if !scanning && now.timeIntervalSince(lastScanCheck) > 900 {
            lastScanCheck = now
            if (LastScan.age ?? 9999) > 900 {
                scanning = true
                DispatchQueue.global(qos: .utility).async {
                    let r = Scanner.rules(directive: Directive.load()).0
                    let b = r.candidates.reduce(Int64(0)) { $0 + $1.bytes }
                    lock.lock(); ready = b; scanning = false; lock.unlock()
                }
            } else {
                ready = LastScan.load().filter { $0.cleared }.reduce(Int64(0)) { $0 + $1.bytes }
            }
        }
        if now.timeIntervalSince(lastFree.0) >= 2 {
            let f = DiskStatus.current().free
            rate = 0.7 * rate + 0.3 * Double(lastFree.1 - f) / now.timeIntervalSince(lastFree.0)
            lastFree = (now, f)
        }

        // pipes: claude on the left of the ceiling, codex on the right
        let pipes: [Agent: Int] = [.claude: W / 3, .codex: (W * 2) / 3 - 4, .unknown: W / 2]
        lock.lock()
        for (ag, bytes, _) in pending.prefix(3) {
            let ch: Character = bytes > 1_000_000_000 ? "█" : bytes > 100_000_000 ? "●" : bytes > 10_000_000 ? "o" : bytes > 1_000_000 ? "∘" : "·"
            let col = ag == .claude ? Theme.code(0) : ag == .codex ? Theme.code(5) : 245
            drops.append(Drop(x: pipes[ag]! + Int.random(in: 0...1), y: 2, speed: 0.35 + Double.random(in: 0...0.25), ch: ch, color: col))
        }
        pending.removeFirst(min(3, pending.count))
        lock.unlock()
        for i in drops.indices { drops[i].y += drops[i].speed }
        drops.removeAll { Int($0.y) >= floorY }

        // robot brain
        frame += 1
        if now > actUntil {
            let r = Double.random(in: 0...1)
            if late { act = .nap; actUntil = now.addingTimeInterval(30); say("agents are quiet. nap time.", 3) }
            else if ready > 2_000_000_000 && r < 0.35 { act = .sweep; actUntil = now.addingTimeInterval(7) }
            else if r < 0.55 { act = .wander(Int.random(in: 3...(pileX - 14))); actUntil = now.addingTimeInterval(12) }
            else if r < 0.75 { act = .read; actUntil = now.addingTimeInterval(14); say(["good chapter.", "shh, reading.", "chapter 9: the git pack that never was"].randomElement()!, 3) }
            else if r < 0.88 { act = .scan; actUntil = now.addingTimeInterval(5) }
            else { act = .idle; actUntil = now.addingTimeInterval(6) }
            if case .sweep = act { say("\(fmtBytes(ready)) in the pile. on it.", 4) }
            if case .scan = act { say(rate > 5_000_000 ? "busy agents: \(fmtBytes(Int64(rate)))/s" : "scanning… all quiet.", 4) }
        }
        var target = x
        switch act {
        case .wander(let t): target = Double(t)
        case .sweep: target = Double(pileX - 14)
        default: break
        }
        if abs(target - x) >= 1, frame % 2 == 0 { x += target > x ? 1 : -1 }
        else if case .wander = act, abs(target - x) < 1 { act = .idle }

        var pose: Mascot.Pose = .normal
        switch act {
        case .read: pose = .read
        case .sweep: pose = abs(target - x) < 1 ? .sweep : .normal
        case .scan: pose = .scan
        case .nap: pose = .blink
        case .wander(let t): pose = Double(t) > x ? .lookRight : .lookLeft
        case .idle:
            if let d = drops.last { pose = Double(d.x) > x + 5 ? .lookRight : .lookLeft }
        }
        if now > blinkAt { pose = .blink; if now > blinkAt.addingTimeInterval(0.15) { blinkAt = now.addingTimeInterval(Double.random(in: 2.5...6)) } }
        if case .sweep = act, pose == .sweep, frame % 3 == 0 { dust.append((Int(x) + 12 + Int.random(in: 0...3), floorY - 1 - Int.random(in: 0...1), 6)) }
        if case .read = act, frame % 14 == 0 { notes.append((x + 11, Double(floorY - 6), ["♪", "♫"].randomElement()!)) }
        if case .nap = act, frame % 18 == 0 { zs.append((x + 10, Double(floorY - 6))) }
        dust = dust.compactMap { $0.2 > 1 ? ($0.0, $0.1, $0.2 - 1) : nil }
        notes = notes.compactMap { $0.1 > 2 ? ($0.0 + 0.15, $0.1 - 0.12, $0.2) : nil }
        zs = zs.compactMap { $0.1 > 2 ? ($0.0 + 0.2, $0.1 - 0.1) : nil }

        // paint
        var g = [[Cell]](repeating: [Cell](repeating: Cell(), count: W), count: H)
        func put(_ s: String, _ cx: Int, _ cy: Int, fg: Int? = nil, bold: Bool = false) {
            guard cy >= 0, cy < H else { return }
            for (k, ch) in s.enumerated() where cx + k >= 0 && cx + k < W { g[cy][cx + k] = Cell(ch: ch, fg: fg, bg: nil, bold: bold) }
        }
        let dim = Theme.dark ? 240 : 250
        // title
        let tf = DateFormatter(); tf.dateFormat = "h:mm a"
        put("walle", 2, 0, fg: Theme.code(0), bold: true); put("· cozy", 8, 0, fg: dim)
        put(tf.string(from: now), W - 10, 0, fg: dim)
        // ceiling + pipes
        put(String(repeating: "▔", count: W - 2), 1, 1, fg: dim)
        for (ag, px) in pipes where ag != .unknown {
            put("╥", px, 1, fg: ag == .claude ? Theme.code(0) : Theme.code(5), bold: true)
            put(ag.label, px - ag.label.count / 2, 2, fg: dim)
        }
        // window
        let wx = 3, wy = 3
        put("┌──────────┐", wx, wy, fg: dim); put("│          │", wx, wy + 1, fg: dim)
        put("│          │", wx, wy + 2, fg: dim); put("└──────────┘", wx, wy + 3, fg: dim)
        if night {
            put("◐", wx + 8, wy + 1, fg: 229)
            for (sx, sy) in stars where (sx % 10) + 1 < 10 && sy < 2 { if (frame / 8 + sx) % 5 != 0 { put("·", wx + 1 + sx % 9, wy + 1 + sy, fg: 250) } }
        } else {
            put("☀", wx + 8, wy + 1, fg: 220)
            put("☁", wx + 2 + (frame / 20) % 6, wy + 2, fg: 252)
        }
        // shelf with a plant and a radio
        put("✿", wx + 15, floorY - 2, fg: 108); put("▔", wx + 15, floorY - 1, fg: 137)
        // floor
        put(String(repeating: "▁", count: W - 2), 1, floorY, fg: dim)
        // pile: height by log size
        let gb = Double(ready) / 1e9
        let ph = gb <= 0.05 ? 0 : min(5, max(1, Int(log2(gb + 1).rounded())))
        for k in 0..<ph {
            let wdt = 12 - k * 2
            let fill = String((0..<wdt).map { xx -> Character in ["▓", "▒", "░"][(xx * 7 + k * 3 + (xx % 3 == 0 ? frame / 25 : 0)) % 3] })
            put(fill, pileX + k, floorY - 1 - k, fg: Theme.code(1))
        }
        put(ready > 0 ? fmtBytes(ready) + " ready" : "pile's empty", pileX + 1, floorY - 2 - ph, fg: dim)
        if scanning { put("(rescanning)", pileX + 1, floorY - 3 - ph, fg: dim) }
        // drops, dust, notes, z's
        for d in drops { put(String(d.ch), d.x, Int(d.y), fg: d.color, bold: true) }
        for d in dust { put(["∴", "·", "˙"][d.2 % 3], d.0, d.1, fg: Theme.code(1)) }
        for n in notes { put(String(n.2), Int(n.0), Int(n.1), fg: Theme.code(6)) }
        for z in zs { put("z", Int(z.0), Int(z.1), fg: dim) }
        // robot (half-block pixels)
        let face: Mascot.Face = late ? .sleepy : Mascot.face(free: lastFree.1, total: DiskStatus.current().total, floorGB: Directive.load().floorGB)
        let px = Mascot.pixels(face, theme: Theme.name, pose: pose)
        let rx = Int(x), ry = floorY - (px.count + 1) / 2
        for yy in stride(from: 0, to: px.count, by: 2) {
            for xx in 0..<px[yy].count {
                let top = px[yy][xx], bot = yy + 1 < px.count ? px[yy + 1][xx] : nil
                let cy = ry + yy / 2, cx = rx + xx
                guard cy >= 0, cy < H, cx >= 0, cx < W else { continue }
                switch (top, bot) {
                case (nil, nil): break
                case (let t?, nil): g[cy][cx] = Cell(ch: "▀", fg: xterm(t))
                case (nil, let b?): g[cy][cx] = Cell(ch: "▄", fg: xterm(b))
                case (let t?, let b?): g[cy][cx] = Cell(ch: "▀", fg: xterm(t), bg: xterm(b))
                }
            }
        }
        if case .scan = act { for k in 0..<6 where (frame + k) % 3 != 0 { put("░", rx + 12 + k * 2, ry + 1, fg: 51) } }
        // speech bubble
        if now < bubbleUntil && !bubble.isEmpty {
            let bx = max(1, min(W - bubble.count - 4, rx - 2))
            put("╭" + String(repeating: "─", count: bubble.count + 2) + "╮", bx, ry - 3, fg: dim)
            put("│ ", bx, ry - 2, fg: dim); put(bubble, bx + 2, ry - 2); put(" │", bx + 2 + bubble.count, ry - 2, fg: dim)
            put("╰─┬" + String(repeating: "─", count: bubble.count) + "╯", bx, ry - 1, fg: dim)
        }
        // stats
        let free = lastFree.1
        let sy = floorY + 1
        put("free", 2, sy, fg: dim); put(fmtBytes(free), 7, sy, fg: nil, bold: true)
        let ratesStr = rate > 1_000_000 ? "disk filling at \(fmtBytes(Int64(rate)))/s" : rate < -1_000_000 ? "freeing \(fmtBytes(Int64(-rate)))/s" : "steady"
        put("· " + ratesStr, 8 + fmtBytes(free).count, sy, fg: dim)
        lock.lock()
        let tl = [Agent.claude, .codex].compactMap { a -> String? in today[a].map { "\(a.label) \(fmtBytes($0))" } }
        let tick = ticker
        lock.unlock()
        if !tl.isEmpty { put("written since you sat down: " + tl.joined(separator: " · "), 2, sy + 1, fg: dim) }
        for (k, t) in tick.enumerated() { put(String(t.prefix(W - 4)), 2, sy + 2 + k, fg: dim) }
        put("r review   s scan   t theme   q leave", 2, H - 1, fg: dim)

        // flush
        var out = "\u{1B}[?7l\u{1B}[H"   // no wrapping: a too-wide line must not spill
        for (yy, row) in g.enumerated() {
            var last: (Int?, Int?, Bool) = (nil, nil, false)
            out += "\u{1B}[0m"
            for c in row {
                if c.fg != last.0 || c.bg != last.1 || c.bold != last.2 {
                    out += "\u{1B}[0m"
                    if let f = c.fg { out += "\u{1B}[38;5;\(f)m" }
                    if let b = c.bg { out += "\u{1B}[48;5;\(b)m" }
                    if c.bold { out += "\u{1B}[1m" }
                    last = (c.fg, c.bg, c.bold)
                }
                out.append(c.ch)
            }
            out += "\u{1B}[0m\u{1B}[K" + (yy < H - 1 ? "\n" : "")
        }
        out += "\u{1B}[J\u{1B}[?7h"   // clear anything below the room
        T.write(out)
        usleep(100_000)
    }
}
