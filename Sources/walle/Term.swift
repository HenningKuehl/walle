import Foundation
import WalleCore

/// Terminal styling. Respects NO_COLOR and non-TTY output.
enum T {
    static let tty = isatty(STDOUT_FILENO) != 0
    static let color = tty && ProcessInfo.processInfo.environment["NO_COLOR"] == nil
    static let animate = tty && ProcessInfo.processInfo.environment["WALLE_NO_ANIM"] == nil

    static func c(_ code: String, _ s: String) -> String { color ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
    static func bold(_ s: String) -> String { c("1", s) }
    static func dim(_ s: String) -> String { c("2", s) }
    static func rust(_ s: String) -> String { c("38;5;\(Theme.code(0))", s) }
    static func sand(_ s: String) -> String { c("38;5;\(Theme.code(1))", s) }
    static func green(_ s: String) -> String { c("38;5;\(Theme.code(2))", s) }
    static func yellow(_ s: String) -> String { c("38;5;\(Theme.code(3))", s) }
    static func red(_ s: String) -> String { c("38;5;\(Theme.code(4))", s) }
    static func blue(_ s: String) -> String { c("38;5;\(Theme.code(5))", s) }
    static func plant(_ s: String) -> String { c("38;5;\(Theme.code(6))", s) }

    static var width: Int {
        var w = winsize()
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &w) == 0, w.ws_col > 20 { return min(Int(w.ws_col) - 1, 110) }
        return 80
    }

    static func write(_ s: String) { FileHandle.standardOutput.write(s.data(using: .utf8)!); fflush(stdout) }
    static func clearLine() { if tty { write("\r\u{1B}[2K") } }
    static func hideCursor() { if tty { write("\u{1B}[?25l") } }
    static func showCursor() { if tty { write("\u{1B}[?25h") } }

    static func ask(_ prompt: String) -> String {
        write(prompt)
        return (readLine() ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Visible width (ignores ANSI codes; counts each scalar as 1 column).
func vis(_ s: String) -> Int {
    var n = 0, esc = false
    for u in s.unicodeScalars {
        if esc { if u == "m" { esc = false }; continue }
        if u == "\u{1B}" { esc = true; continue }
        n += 1
    }
    return n
}

func plain(_ s: String) -> String {
    s.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
}

func pad(_ s: String, _ w: Int, right: Bool = false) -> String {
    let p = String(repeating: " ", count: max(0, w - vis(s)))
    return right ? p + s : s + p
}

func short(_ s: String, _ n: Int) -> String {
    s.count <= n ? s : String(s.prefix(n - 1)) + "…"
}

/// Spinner with a short rolling log above it, so you can see what's happening.
final class Spinner {
    private var msg = ""
    private var log: [String] = []
    private var drawn = 0
    private var timer: DispatchSourceTimer?
    private var i = 0
    private let frames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
    private let lock = NSLock()
    var keep = 4

    func start(_ m: String) {
        guard T.tty else { return }
        msg = m
        T.hideCursor()
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now(), repeating: .milliseconds(100))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            self.i += 1
            self.draw()
        }
        t.resume()
        timer = t
    }

    /// Caller holds the lock.
    private func draw() {
        var out = "\r"
        if drawn > 1 { out += "\u{1B}[\(drawn - 1)A" }
        let w = T.width - 6
        var lines = log.map { "    " + T.dim(short($0, w - 2)) }
        lines.append("  " + T.rust(frames[i % frames.count]) + " " + (vis(msg) <= w ? msg : short(plain(msg), w)))
        // Never shrink: blank lines keep the block height stable.
        while lines.count < drawn { lines.insert("", at: 0) }
        out += lines.map { "\u{1B}[2K" + $0 }.joined(separator: "\n")
        drawn = lines.count
        T.write(out)
    }

    func update(_ m: String) { lock.lock(); msg = m; lock.unlock() }

    /// Add a line to the rolling log (last `keep` lines stay visible).
    func note(_ m: String) {
        lock.lock(); log.append(m); if log.count > keep { log.removeFirst() }; lock.unlock()
    }

    /// Print a permanent line above the spinner.
    func event(_ m: String) {
        guard T.tty else { print(m); return }
        lock.lock(); defer { lock.unlock() }
        var out = "\r"
        if drawn > 1 { out += "\u{1B}[\(drawn - 1)A" }
        out += "\u{1B}[J" + m + "\n"
        T.write(out)
        drawn = 0
        draw()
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
}

// MARK: - arrow-key picker

/// Vertical picker: ↑/↓ (or j/k) to move, enter to pick. Falls back to the default without a TTY.
func choose(_ title: String, _ options: [(String, String)], selected start: Int = 0) -> Int {
    guard T.tty, isatty(STDIN_FILENO) != 0 else { return start }
    var old = termios()
    tcgetattr(STDIN_FILENO, &old)
    var raw = old
    raw.c_lflag &= ~tcflag_t(ICANON | ECHO)
    tcsetattr(STDIN_FILENO, TCSANOW, &raw)
    T.hideCursor()
    defer { tcsetattr(STDIN_FILENO, TCSANOW, &old); T.showCursor() }

    var i = start
    func draw(first: Bool) {
        if !first { T.write("\u{1B}[\(options.count)A") }
        for (k, (label, hint)) in options.enumerated() {
            T.clearLine()
            let on = k == i
            let mark = on ? T.rust("❯ ") : "  "
            let text = on ? T.bold(label) : T.dim(label)
            T.write("    " + mark + pad(text, 16) + (hint.isEmpty ? "" : T.dim(hint)) + "\n")
        }
    }
    T.write("\n  " + T.bold(title) + "\n")
    draw(first: true)
    while true {
        var b: UInt8 = 0
        guard read(STDIN_FILENO, &b, 1) == 1 else { return i }
        switch b {
        case 13, 10: // enter: collapse to one line
            T.write("\u{1B}[\(options.count + 1)A")
            for _ in 0...options.count { T.clearLine(); T.write("\n") }
            T.write("\u{1B}[\(options.count + 1)A")
            T.clearLine()
            T.write("  " + T.bold(title) + "  " + T.rust(options[i].0) + "\n")
            return i
        case 3: tcsetattr(STDIN_FILENO, TCSANOW, &old); T.showCursor(); print(); exit(130)
        case 106, 66: i = min(options.count - 1, i + 1)   // j / ↓
        case 107, 65: i = max(0, i - 1)                   // k / ↑
        default: continue
        }
        draw(first: false)
    }
}
