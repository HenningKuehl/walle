import Foundation
import CoreServices
import WalleCore

// `walle cozy`: walle hangs out in its little room while your agents work. Every file an agent
// writes drips out of that agent's pipe; the pile is what's ready to clean. Real data, cozy pace.

// MARK: - file events from agent folders

final class AgentWatcher {
    struct Hit { let path: String; let bytes: Int64; let created: Bool }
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
                hits.append(Hit(path: p, bytes: size, created: f & kFSEventStreamEventFlagItemCreated != 0))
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

/// The whole terminal, not the 110-column cap the other screens use.
private func termSize() -> (Int, Int) {
    var w = winsize()
    if ioctl(STDOUT_FILENO, TIOCGWINSZ, &w) == 0, w.ws_col > 0 { return (Int(w.ws_col), Int(w.ws_row)) }
    return (100, 30)
}

/// `walle cozy --snapshot out.html [--cols N --rows N --at SECONDS --act read|sweep|scan|nap|walk]`:
/// render one frame to HTML, for looking at the scene without a terminal.
func cozySnapshot(_ a: Args) {
    let cols = Int(a.opts["--cols"] ?? "") ?? 160, rows = Int(a.opts["--rows"] ?? "") ?? 48
    let room = Room(cols: cols, rows: rows)
    room.ready = Int64((Double(a.opts["--gb"] ?? "") ?? 19.8) * 1e9)
    room.free = 3_800_000_000
    room.written = [.claude: 1_200_000_000, .codex: 310_000_000]
    room.night = a.opts["--day"] == nil
    room.theme = a.opts["--theme"] ?? Theme.name
    room.agentsQuiet = a.opts["--act"] == "nap"
    let secs = Float(a.opts["--at"] ?? "") ?? 6
    var t: Float = 0
    var k = 0
    while t < secs {
        if k % 4 == 0 { room.spawn(k % 8 == 0 ? .claude : .codex, bytes: [2_000, 400_000, 2_000, 8_000_000, 900, 30_000, 200_000_000, 5_000][(k / 4) % 8]) }
        if t > 0.5, let act = a.opts["--act"], k % 30 == 0 { room.force(act) }
        room.step(1 / 30); t += 1 / 30; k += 1
    }
    room.render()
    if a.has("--bench") {
        let p = Painter()
        p.reset(cols: cols, rows: rows)
        let t0 = Date()
        var spawnK = 0
        for _ in 0..<200 {
            spawnK += 1
            if spawnK % 3 == 0 { room.spawn(.codex, bytes: 50_000) }
            room.step(1 / 20); room.render(); p.paint(room.glyphs, room.fg, room.bg)
        }
        FileHandle.standardError.write(String(format: "%.1f ms/frame\n", Date().timeIntervalSince(t0) * 1000 / 200).data(using: .utf8)!)
        return
    }
    var html = "<html><head><meta charset='utf-8'></head><body style='margin:0;background:#000'><pre style='font:13px/15px Menlo,monospace;margin:0'>"
    func hex(_ v: V3) -> String { String(format: "#%02x%02x%02x", Int(clamp01(v.x) * 255), Int(clamp01(v.y) * 255), Int(clamp01(v.z) * 255)) }
    for r in 0..<rows {
        for c in 0..<cols {
            let i = r * cols + c
            var ch = String(Unicode.Scalar(room.glyphs[i]).map(Character.init) ?? " ")
            if ch == "<" { ch = "&lt;" } else if ch == ">" { ch = "&gt;" } else if ch == "&" { ch = "&amp;" }
            let q = a.has("--256")
            html += "<span style='color:\(hex(q ? Painter.as256(room.fg[i]) : room.fg[i]));background:\(hex(q ? Painter.as256(room.bg[i]) : room.bg[i]))'>\(ch)</span>"
        }
        html += "\n"
    }
    html += "</pre></body></html>"
    try? html.write(toFile: a.opts["--snapshot"]!, atomically: true, encoding: .utf8)
}

func cmdCozy(_ a: Args) {
    if a.opts["--snapshot"] != nil { cozySnapshot(a); return }
    guard T.tty, isatty(STDIN_FILENO) != 0 else { fail("walle cozy needs a terminal") }
    let lock = NSLock()
    let tmpEnv = (ProcessInfo.processInfo.environment["TMPDIR"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let tmp = canonical(tmpEnv.isEmpty ? "/tmp" : "/" + tmpEnv)
    var footprint: Footprint?
    var pending: [(Agent, Int64)] = []
    var ticker: [String] = []
    var written: [Agent: Int64] = [:]
    var seen: [String: Int64] = [:]     // last size of each file, so a growing log counts only what it added
    var ready = LastScan.load().filter { $0.cleared }.reduce(Int64(0)) { $0 + $1.bytes }
    var scanning = false
    var lastScanCheck = Date.distantPast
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
        var biggest: (path: String, added: Int64)? = nil
        for h in hits.prefix(400) where !h.path.hasPrefix(Directive.dir) {
            let ag = agent(of: h.path)
            // New bytes only: a new file counts in full; a file we've seen counts what it grew by.
            // A file we first meet mid-edit counts nothing until it grows again (we don't know its past).
            let before = seen[h.path]
            let added = before.map { max(0, h.bytes - $0) } ?? (h.created ? h.bytes : 0)
            seen[h.path] = h.bytes
            if seen.count > 50_000 { seen.removeAll(keepingCapacity: true) }
            pending.append((ag, added))
            written[ag, default: 0] += added
            if added > (biggest?.added ?? 0) { biggest = (h.path, added) }
        }
        lastHit = Date()
        if pending.count > 200 { pending.removeFirst(pending.count - 200) }   // drips only; totals above are complete
        if let big = biggest, big.added > 50_000_000 {
            let f = DateFormatter(); f.dateFormat = "HH:mm"
            let ag = agent(of: big.path)
            ticker.append("\(f.string(from: Date()))  \(ag == .unknown ? "agent" : ag.label) wrote \(fmtBytes(big.added)) to \((big.path as NSString).lastPathComponent)")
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

    var size = termSize()
    var room = Room(cols: size.0, rows: size.1)
    let painter = Painter()
    room.ready = ready
    room.theme = Theme.name

    Screen.enter()
    T.hideCursor()
    var old = termios(); tcgetattr(STDIN_FILENO, &old); savedTermios = old
    var raw = old; raw.c_lflag &= ~tcflag_t(ICANON | ECHO)
    withUnsafeMutableBytes(of: &raw.c_cc) { $0[Int(VMIN)] = 0; $0[Int(VTIME)] = 0 }
    tcsetattr(STDIN_FILENO, TCSANOW, &raw)
    defer { tcsetattr(STDIN_FILENO, TCSANOW, &old); savedTermios = nil; watcher.stop(); T.showCursor(); Screen.leave() }
    painter.reset(cols: room.cols, rows: room.rows)

    var lastFree = (Date(), DiskStatus.current().free)
    var rate: Double = 0
    var last = Date()
    while true {
        var b: UInt8 = 0
        if read(STDIN_FILENO, &b, 1) == 1 {
            switch b {
            case 113, 81, 27:                                            // q / esc
                if ProcessInfo.processInfo.environment["WALLE_DEBUG"] != nil {
                    lock.lock(); let w = written; lock.unlock()
                    FileHandle.standardError.write("written \(w.map { "\($0.key.rawValue)=\($0.value)" }.sorted())\n".data(using: .utf8)!)
                }
                return
            case 114, 82:                                                // r: review
                watcher.stop(); tcsetattr(STDIN_FILENO, TCSANOW, &old); T.showCursor(); Screen.leave()
                review(LastScan.load())
                print(T.dim("  back to cozy in a sec…")); usleep(1_000_000)
                Screen.enter(); T.hideCursor(); tcsetattr(STDIN_FILENO, TCSANOW, &raw)
                watcher.watch(baseRoots + (footprint?.deepWorkspaces.map(\.path) ?? []))
                ready = LastScan.load().filter { $0.cleared }.reduce(Int64(0)) { $0 + $1.bytes }
                painter.reset(cols: room.cols, rows: room.rows)
            case 116, 84:                                                // t: next theme
                let names = Theme.all.map(\.0)
                let n = names[((names.firstIndex(of: Theme.name) ?? 0) + 1) % names.count]
                Theme.saved = n; var d = Directive.load(); d.theme = n; try? d.save()
                room.theme = n
                room.say("ooh, \(n).", 3)
            case 115, 83: room.scanNow(); lastScanCheck = .distantPast  // s
            default: break
            }
        }

        // resized: start a fresh room at the new size
        let now0 = termSize()
        if now0 != size {
            size = now0
            let keep = room
            room = Room(cols: size.0, rows: size.1)
            room.theme = keep.theme
            painter.reset(cols: room.cols, rows: room.rows)
        }

        let now = Date()
        let dt = Float(min(0.1, now.timeIntervalSince(last))); last = now
        // refresh the pile from a rules scan every 15 minutes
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

        lock.lock()
        for (ag, bytes) in pending.prefix(2) { room.spawn(ag, bytes: bytes) }
        pending.removeFirst(min(2, pending.count))
        room.written = written; room.ticker = ticker; room.scanning = scanning
        room.agentsQuiet = now.timeIntervalSince(lastHit) > 600
        let readyNow = ready
        lock.unlock()
        if room.ready != readyNow { room.ready = readyNow }
        room.free = lastFree.1; room.rate = rate
        let h = Calendar.current.component(.hour, from: now)
        room.night = h >= 19 || h < 7

        room.step(dt)
        room.render()
        painter.paint(room.glyphs, room.fg, room.bg)
        let spent = Date().timeIntervalSince(now)
        usleep(UInt32(max(0.01, 1.0 / 20 - spent) * 1_000_000))
    }
}
