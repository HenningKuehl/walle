import Foundation
import WalleCore

// MARK: - full-screen views (alternate screen: your scrollback stays where it was)

enum Screen {
    static var height: Int {
        var w = winsize()
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &w) == 0, w.ws_row > 5 { return Int(w.ws_row) }
        return 24
    }
    static func enter() { T.write("\u{1B}[?1049h\u{1B}[?25l") }
    static func leave() { T.write("\u{1B}[?25h\u{1B}[?1049l") }
    static func paint(_ lines: [String], footer: [String]) {
        let room = height - footer.count - 1
        var body = lines
        if body.count > room { body = Array(body.prefix(room - 1)) + [T.dim("  … (more than fits, make the window taller)")] }
        while body.count < room { body.append("") }
        let w = T.width
        body = body.map { vis($0) <= w ? $0 : short(plain($0), w) }
        T.write("\u{1B}[H" + (body + [""] + footer).map { "\u{1B}[2K" + $0 }.joined(separator: "\n"))
    }

    /// Raw keys. Arrow keys come back as "left"/"right"/"up"/"down".
    static func withKeys(_ body: (() -> String) -> Void) {
        var old = termios(); tcgetattr(STDIN_FILENO, &old); savedTermios = old
        var raw = old; raw.c_lflag &= ~tcflag_t(ICANON | ECHO)
        tcsetattr(STDIN_FILENO, TCSANOW, &raw)
        defer { tcsetattr(STDIN_FILENO, TCSANOW, &old); savedTermios = nil }
        body {
            var b: UInt8 = 0
            guard read(STDIN_FILENO, &b, 1) == 1 else { return "q" }
            if b == 27 {
                var seq = [UInt8](repeating: 0, count: 2)
                if read(STDIN_FILENO, &seq, 2) == 2, seq[0] == 91 {
                    switch seq[1] { case 67: return "right"; case 68: return "left"; case 65: return "up"; case 66: return "down"; default: break }
                }
                return "esc"
            }
            if b == 3 { return "ctrl-c" }
            if b == 13 || b == 10 { return "enter" }
            if b == 32 { return "space" }
            return String(UnicodeScalar(b))
        }
    }
}

// MARK: - review: one item at a time

let mechanical: [String: String] = [
    "agent": "agent-made", "quiet": "quiet 24h+", "idle": "not open", "git": "pushed",
    "unprotected": "unprotected", "writer": "no git running", "unreachable": "unreferenced",
    "regenerable": "reinstallable", "writable": "writable",
]

/// Chip text that says what was actually measured, not a generic threshold.
func chip(_ p: Proof) -> String {
    if p.check == "quiet" {
        if let r = p.detail.range(of: #"(\d+[mhd]) old"#, options: .regularExpression) {
            return "quiet " + p.detail[r].replacingOccurrences(of: " old", with: "")
        }
        if p.detail.contains("older than") { return "all 24h+ old" }
    }
    return mechanical[p.check] ?? p.check
}

func review(_ pool: [Candidate]) {
    let items = pool.filter { $0.cleared && $0.action.touched.contains(where: exists) }.sorted { ($0.tier == .judgment ? 1 : 0, -$0.bytes) < ($1.tier == .judgment ? 1 : 0, -$1.bytes) }
    guard !items.isEmpty else { print(T.dim("  nothing to review.")); return }
    enum St { case open, done(Int64, Bool), skipped, never, gone, failed(String) }
    var st = [St](repeating: .open, count: items.count)
    var i = 0, expanded = false, flash = ""
    let dir = Directive.load()
    let declined = Prefs.declined()
    let open = OpenFiles()
    let before = DiskStatus.current().free
    let df = DateFormatter(); df.dateFormat = "MMM d"

    func card(_ k: Int) -> [String] {
        let c = items[k]
        let w = T.width - 4
        var L: [String] = []
        let progress = (0..<items.count).map { j -> String in
            switch st[j] {
            case .done: return T.green("■")
            case .skipped, .never, .gone: return T.dim("■")
            case .failed: return T.red("■")
            case .open: return j == k ? T.rust("■") : T.dim("□")
            }
        }.joined()
        L.append("")
        L.append("  " + T.bold("review") + T.dim("  \(k + 1) of \(items.count)   ") + progress)
        L.append("")
        let art = Art.big(.happy)
        var head: [String] = [
            T.bold(fmtBytes(c.bytes)) + "  " + T.bold(c.title),
            T.sand(short(tilde(c.path == "2 places" ? (c.action.touched.first ?? c.path) : c.path), w - 18)),
            T.dim(c.agent.label + " · " + (c.tier == .judgment ? "your call" : Art.tierBadge[c.tier]!)),
        ]
        switch st[k] {
        case .done(let b, let held): head.append(T.green(held ? "✓ moved to holding (\(fmtBytes(b))), walle rescue brings it back" : "✓ cleaned, freed \(fmtBytes(b))"))
        case .skipped: head.append(T.dim("skipped"))
        case .never: head.append(T.dim("skipped, and walle won't propose this path again"))
        case .gone: head.append(T.dim("already gone, nothing to do"))
        case .failed(let n): head.append(T.red("✗ not cleaned: ") + T.dim(n))
        case .open:
            if let d = declined[c.path] { head.append(T.yellow("you skipped this on \(df.string(from: d))")) }
        }
        L += Art.beside(art, head, width: 14).split(separator: "\n").map(String.init)
        L.append("")

        // Why it's safe: the engine's rationale first, else the rule's.
        let notes = c.proofs.filter { mechanical[$0.check] == nil && $0.ok }
        L.append("  " + T.rust("▣ ") + T.bold("why it's safe"))
        let why = notes.isEmpty ? [c.why] : notes.map(\.detail)
        for n in why { for l in wrap(n, w - 4) { L.append("    " + l) } }
        if let ag = c.proofs.first(where: { $0.check == "agent" }) { for l in wrap(ag.detail, w - 4) { L.append("    " + T.dim(l)) } }
        L.append("")
        let chips = c.proofs.filter { mechanical[$0.check] != nil }
            .map { ($0.ok ? T.green("✓ ") : T.red("✗ ")) + T.dim(chip($0)) }
        var line = "    ", shown = 0
        for ch in chips {
            let more = chips.count - shown - 1
            let tail = more > 0 ? T.dim("  +\(more)") : ""
            if vis(line) + vis(ch) + vis(tail) + 3 > w { line += T.dim("  +\(chips.count - shown)"); break }
            line += (shown == 0 ? "" : "   ") + ch
            shown += 1
        }
        L.append(line)

        if expanded {
            L.append("")
            L.append("  " + T.rust("▣ ") + T.bold("details"))
            for p in c.proofs { for (j, l) in wrap(p.detail, w - 18).enumerated() { L.append("    " + (j == 0 ? pad(T.dim(p.check), 12) : String(repeating: " ", count: 12)) + l) } }
            let paths = c.action.touched
            L.append("    " + pad(T.dim("paths"), 12) + "\(paths.count)")
            for p in paths.prefix(8) { L.append(String(repeating: " ", count: 16) + T.sand(short(tilde(p), w - 16))) }
            if paths.count > 8 { L.append(String(repeating: " ", count: 16) + T.dim("+\(paths.count - 8) more")) }
            if let np = c.newestPath { L.append("    " + pad(T.dim("newest"), 12) + short(tilde(np), w - 16)) }
            L.append("    " + pad(T.dim("id"), 12) + c.id + T.dim("  ·  rule " + c.rule))
        }
        return L
    }

    func footer() -> [String] {
        let keys = "  " + T.bold("c") + T.dim(" clean up   ") + T.bold("n") + T.dim(" skip   ") + T.bold("x") + T.dim(" never   ")
            + T.bold("space") + T.dim(expanded ? " less   " : " details   ") + T.bold("← →") + T.dim(" move   ") + T.bold("q") + T.dim(" done")
        return [flash.isEmpty ? "" : "  " + flash, keys]
    }

    Screen.enter()
    Screen.withKeys { key in
        loop: while true {
            Screen.paint(card(i), footer: footer())
            flash = ""
            let k = key()
            let c = items[i]
            func next() { if let n = (i + 1 ..< items.count).first(where: { if case .open = st[$0] { return true }; return false }) { i = n } else if i + 1 < items.count { i += 1 } }
            switch k {
            case "c":
                guard case .open = st[i] else { next(); continue }
                let verb = "delete"
                Screen.paint(card(i), footer: ["  " + T.yellow("? ") + T.bold("\(verb) \(fmtBytes(c.bytes)): \(short(c.title, T.width - 30))"),
                                               "  " + T.bold("enter") + T.dim(" confirm   any other key cancels")])
                guard key() == "enter" else { flash = T.dim("cancelled"); continue }
                Screen.paint(card(i), footer: ["  " + T.rust("⠿ ") + "cleaning up " + c.title + "…", ""])
                Ledger.append(Event(.approved, rule: c.rule, path: c.path, bytes: c.bytes, agent: c.agent))
                let o = Compactor.run(c, hold: false, directive: dir, open: open)
                st[i] = o.ok ? .done(o.held ? c.bytes : o.freed, o.held) : o.note == "already gone" ? .gone : .failed(o.note)
                flash = o.ok ? T.green("✓ ") + (o.held ? "held " + fmtBytes(c.bytes) : "freed " + fmtBytes(o.freed)) : T.red("✗ ") + o.note
                next()
            case "n", "s":
                if case .open = st[i] { Ledger.append(Event(.declined, rule: c.rule, path: c.path, bytes: c.bytes, agent: c.agent)); st[i] = .skipped }
                next()
            case "x":
                if case .open = st[i] {
                    Ledger.append(Event(.declined, rule: c.rule, path: c.path, bytes: c.bytes, agent: c.agent))
                    var d = Directive.load()
                    for p in c.action.touched where !d.protect.contains(p) { d.protect.append(tilde(p)) }
                    try? d.save()
                    st[i] = .never
                    flash = T.dim("protected: walle won't propose it again (walle directive unprotect to undo)")
                }
                next()
            case "space", "d", "e": expanded.toggle()
            case "right", "l", "down", "j": i = min(items.count - 1, i + 1)
            case "left", "h", "up", "k": i = max(0, i - 1)
            case "q", "esc", "ctrl-c": break loop
            default: continue
            }
            if (0..<items.count).allSatisfy({ if case .open = st[$0] { return false }; return true }) {
                Screen.paint(card(i), footer: ["  " + T.green("all reviewed."), T.dim("  any key to finish")])
                _ = key(); break loop
            }
        }
    }
    Screen.leave()

    var freed: Int64 = 0, held: Int64 = 0, cleaned = 0, skipped = 0
    for s in st {
        switch s {
        case .done(let b, let h): cleaned += 1; if h { held += b } else { freed += b }
        case .skipped, .never: skipped += 1
        default: break
        }
    }
    let now = DiskStatus.current().free
    if cleaned == 0 && skipped == 0 { print(T.dim("  nothing changed.")); return }
    var line = "  " + T.green("✓ ") + T.bold("cleaned \(cleaned)") + T.dim(", skipped \(skipped)")
    if freed > 0 || now > before { line += T.dim(" · freed ") + T.bold(fmtBytes(max(freed, now - before))) }
    if held > 0 { line += T.dim(" · \(fmtBytes(held)) in holding (walle rescue)") }
    line += T.dim(" · \(fmtBytes(now)) free now")
    print(line)
    if skipped > 0 { print(T.dim("  walle remembers what you skip and won't push it again.")) }
}

// MARK: - why it keeps filling up

func showLeaks(_ advs: [Advisory]) {
    guard !advs.isEmpty else { return }
    let w = T.width - 6
    var L: [String] = ["", "  " + T.bold("why your disk keeps filling up") + T.dim("  · walle cleans the mess; these stop it coming back"), ""]
    for (n, a) in advs.enumerated() {
        for (j, l) in wrap(a.title, w).enumerated() { L.append((j == 0 ? "  " + T.yellow("\(n + 1). ") : "     ") + T.bold(l)) }
        if !a.detail.isEmpty { for l in wrap(a.detail, w) { L.append("     " + T.dim(l)) } }
        for (j, l) in wrap(a.fix, w - 2).enumerated() { L.append("     " + (j == 0 ? T.plant("→ ") : "  ") + l) }
        L.append("")
    }
    var top = 0
    Screen.enter()
    Screen.withKeys { key in
        while true {
            let room = Screen.height - 3
            Screen.paint(Array(L.dropFirst(top).prefix(room)), footer: ["", "  " + T.bold("↑ ↓") + T.dim(" scroll   ") + T.bold("q") + T.dim(" back")])
            switch key() {
            case "down", "j", "space": top = min(max(0, L.count - room), top + 1)
            case "up", "k": top = max(0, top - 1)
            case "q", "esc", "ctrl-c", "enter": return
            default: continue
            }
        }
    }
    Screen.leave()
}
