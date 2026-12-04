import Foundation
import WalleCore

/// Color themes. Each has a dark and a light variant; walle follows the system appearance.
enum Theme {
    struct Spec { let blurb: String; let dark: [Int]; let light: [Int] }
    // roles: accent, sand, ok, warn, bad, info, plant
    static let all: [(String, Spec)] = [
        ("standard",  Spec(blurb: "warm orange, the default", dark: [172, 180, 108, 179, 167, 110, 71],  light: [166, 137, 28, 136, 160, 25, 22])),
        ("noir",      Spec(blurb: "black and white",          dark: [255, 250, 252, 248, 231, 245, 250], light: [232, 238, 236, 240, 16, 242, 238])),
        ("cyberpunk", Spec(blurb: "neon magenta and cyan",    dark: [201, 51, 48, 226, 197, 45, 87],     light: [127, 30, 29, 136, 161, 25, 30])),
        ("martian",   Spec(blurb: "rust, red and brown",      dark: [202, 180, 179, 214, 160, 137, 173], light: [130, 94, 94, 130, 88, 95, 131])),
        ("contrast",  Spec(blurb: "high contrast",            dark: [226, 231, 46, 226, 196, 51, 46],    light: [16, 16, 22, 130, 124, 19, 22])),
    ]

    /// Set while previewing in `walle theme`.
    nonisolated(unsafe) static var override: String?
    nonisolated(unsafe) static var saved: String = Directive.load().theme
    static var name: String { override ?? saved }

    static let dark: Bool = {
        if let fgbg = ProcessInfo.processInfo.environment["COLORFGBG"], let bg = fgbg.split(separator: ";").last, let n = Int(bg) {
            return n < 7 || n == 8
        }
        if let m = ProcessInfo.processInfo.environment["WALLE_APPEARANCE"] { return m != "light" }
        return run("/usr/bin/defaults", ["read", "-g", "AppleInterfaceStyle"], timeout: 2).contains("Dark")
    }()

    static func code(_ role: Int) -> Int {
        let spec = all.first { $0.0 == name }?.1 ?? all[0].1
        return (dark ? spec.dark : spec.light)[role]
    }
}

func cmdTheme(_ a: Args) {
    let names = Theme.all.map(\.0)
    if let want = a.pos.first {
        guard names.contains(want) else { fail("themes: " + names.joined(separator: ", ")) }
        var d = Directive.load(); d.theme = want; try? d.save(); Theme.saved = want
        print("  " + T.rust("▣ ") + "theme " + T.bold(want)); return
    }
    guard T.tty, isatty(STDIN_FILENO) != 0 else {
        print("  current: \(Theme.saved)  ·  options: " + names.joined(separator: ", ")); return
    }
    var i = names.firstIndex(of: Theme.saved) ?? 0
    var drawn = 0
    func draw() {
        Theme.override = names[i]
        var left: [String] = []
        for (k, (n, spec)) in Theme.all.enumerated() {
            left.append((k == i ? T.rust("❯ ") + T.bold(pad(n, 11)) : "  " + T.dim(pad(n, 11))) + T.dim(k == i ? spec.blurb : ""))
        }
        let art = Art.big(.happy)
        let sample = [
            T.bold("walle") + T.dim(" · ") + "all clear",
            T.green("✓ ") + T.bold("11.9 GB") + T.dim("  safe to delete"),
            T.yellow("? ") + T.bold("1.4 GB") + T.dim("  needs your ok"),
            T.rust("▣ ") + T.sand("~/Documents/ChatGPT") + "  " + T.blue("codex"),
            T.red("✗ ") + T.dim("held back"),
        ]
        let right = Art.beside(art, sample, width: 14).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var lines = [T.bold("theme") + T.dim("  ↑ ↓ to try, enter to keep, q to cancel  ·  \(Theme.dark ? "dark" : "light") mode"), ""]
        lines += left + [""] + right
        var out = "\r"
        if drawn > 1 { out += "\u{1B}[\(drawn - 1)A" }
        out += lines.map { "\u{1B}[2K  " + $0 }.joined(separator: "\n")
        drawn = lines.count
        T.write(out)
    }
    print()
    T.hideCursor()
    var result: String? = nil
    Screen.withKeys { key in
        draw()
        loop: while true {
            switch key() {
            case "down", "j": i = (i + 1) % names.count
            case "up", "k": i = (i + names.count - 1) % names.count
            case "enter": result = names[i]; break loop
            case "q", "esc", "ctrl-c": break loop
            default: continue
            }
            draw()
        }
    }
    T.write("\n"); T.showCursor()
    Theme.override = nil
    if let r = result {
        var d = Directive.load(); d.theme = r; try? d.save(); Theme.saved = r
        print("\n  " + T.rust("▣ ") + "theme " + T.bold(r) + "\n")
    } else { print(T.dim("\n  kept \(Theme.saved)\n")) }
}
