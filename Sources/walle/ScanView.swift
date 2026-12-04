import Foundation
import WalleCore

/// Live scan screen: the robot on the left, what's happening on the right, redrawn in place.
final class ScanView {
    enum Phase { case rules, engine, done }
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var tick = 0
    private var drawn = 0
    private let t0 = Date()
    private let who: String?            // "Your Claude", or nil when the engine is off
    private var phase = Phase.rules
    private var rule = "finding agent workspaces"
    private var rulesLine = ""
    private var steps = 0
    private var say = ""
    private var actions: [String] = []

    init(engine: String?) { who = engine }

    func start() {
        guard T.tty else { return }
        T.hideCursor()
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now(), repeating: .milliseconds(100))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.tick += 1; self.draw(); self.lock.unlock()
        }
        t.resume()
        timer = t
    }

    func progress(_ s: String) { lock.lock(); if phase == .rules { rule = s }; lock.unlock() }

    func rulesDone(_ r: ScanResult) {
        let ready = r.candidates.reduce(Int64(0)) { $0 + $1.bytes }
        let n = r.candidates.count + r.heldBack.count
        lock.lock()
        rulesLine = "\(r.workspaces) agent workspaces · \(n) leads · \(fmtBytes(ready)) looks ready"
        phase = who == nil ? .done : .engine
        lock.unlock()
    }

    func activity(_ s: String) {
        lock.lock(); defer { lock.unlock() }
        if s.hasPrefix("say:") { say = String(s.dropFirst(4)); return }
        steps += 1
        actions.append(humanize(s))
        if actions.count > 2 { actions.removeFirst() }
    }

    func stop() {
        guard T.tty else { return }
        timer?.cancel(); timer = nil
        lock.lock()
        var out = "\r"
        if drawn > 1 { out += "\u{1B}[\(drawn - 1)A" }
        T.write(out + "\u{1B}[J")
        drawn = 0
        lock.unlock()
        T.showCursor()
    }

    private func draw() {
        let spin = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"][tick % 10]
        let secs = Int(Date().timeIntervalSince(t0))
        let w = T.width - 20
        func fit(_ s: String) -> String { short(s, max(10, w - 4)) }

        var text: [String] = [T.bold("scanning") + T.dim(String(format: "  %d:%02d", secs / 60, secs % 60))]
        if phase == .rules {
            text.append(T.rust(spin) + " " + fit(rule))
        } else {
            text.append(T.green("✓ ") + T.dim(fit(rulesLine)))
        }
        if let who {
            switch phase {
            case .rules: text.append(T.dim("· \(who) investigates next"))
            case .engine:
                text.append(T.rust(spin) + " " + who + " is investigating" + T.dim(" · step \(steps)"))
                if !say.isEmpty { text.append(T.sand("  ❝ ") + T.sand(fit(say))) }
                for a in actions { text.append(T.dim("  ↳ " + fit(a))) }
            case .done: break
            }
        }
        let art = Art.big(.happy)
        let n = max(art.count, text.count, drawn)
        var lines: [String] = []
        for i in 0..<n {
            let a = i < art.count ? art[i] : ""
            let t = i < text.count ? text[i] : ""
            lines.append(pad(a, 14) + " " + t)
        }
        var out = "\r"
        if drawn > 1 { out += "\u{1B}[\(drawn - 1)A" }
        out += lines.map { "\u{1B}[2K" + $0 }.joined(separator: "\n")
        drawn = lines.count
        T.write(out)
    }
}

/// Turn a raw tool call into something a person can read at a glance.
func humanize(_ raw: String) -> String {
    var s = raw.replacingOccurrences(of: "\n", with: " ")
    let tmp = (ProcessInfo.processInfo.environment["TMPDIR"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if !tmp.isEmpty {
        s = s.replacingOccurrences(of: "/private/" + tmp, with: "$TMPDIR").replacingOccurrences(of: "/" + tmp, with: "$TMPDIR")
    }
    s = s.replacingOccurrences(of: home, with: "~").replacingOccurrences(of: "/private/tmp", with: "/tmp")
    // "cd X && cmd": the place is X, the verb is cmd
    var place = ""
    if s.hasPrefix("cd "), let r = s.range(of: " && ") {
        place = String(s[s.index(s.startIndex, offsetBy: 3)..<r.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        s = String(s[r.upperBound...])
    }
    let words = s.split(separator: " ").map(String.init)
    guard let verb = words.first else { return s }
    let path = words.dropFirst().first { $0.hasPrefix("/") || $0.hasPrefix("~") || $0.hasPrefix("$TMPDIR") }?
        .trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) ?? place
    let at = path.isEmpty ? "" : " " + path
    switch verb {
    case "find", "ls", "du", "stat", "Glob": return "looking around" + at
    case "cat", "head", "tail", "wc", "file", "Read": return "reading" + at
    case "grep", "rg", "Grep": return "searching" + at
    case "lsof": return "checking nothing is open" + at
    case "ps", "pgrep": return "checking running processes"
    case "git":
        let sub = words.dropFirst().first { !$0.hasPrefix("-") && !$0.hasPrefix("/") && !$0.hasPrefix("~") } ?? ""
        let repo = words.firstIndex(of: "-C").flatMap { i in i + 1 < words.count ? words[i + 1] : nil } ?? place
        return "git \(sub)" + (repo.isEmpty ? "" : " in " + repo)
    case "walle": return "asking walle " + words.dropFirst().prefix(2).joined(separator: " ")
    default:
        if raw.hasPrefix("/") || raw.hasPrefix("~") { return "reading " + s }
        return words.prefix(5).joined(separator: " ")
    }
}
