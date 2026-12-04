import Foundation
import WalleCore

/// walle: a little trash-compactor robot. One body, a few moods.
enum Mood {
    case sunny, fine, worried, panic, sleepy

    static func of(_ d: DiskStatus, floorGB: Double) -> Mood {
        let free = Double(d.free) / 1e9
        if free < floorGB / 4 || d.fraction > 0.98 { return .panic }
        if free < floorGB || d.fraction > 0.92 { return .worried }
        if d.fraction > 0.80 { return .fine }
        return .sunny
    }

    var eyes: String {
        switch self {
        case .sunny: return "◕ ◕"
        case .fine: return "• •"
        case .worried: return "° °"
        case .panic: return "⊙ ⊙"
        case .sleepy: return "- -"
        }
    }

    var line: String {
        switch self {
        case .sunny: return "all clear. lots of room."
        case .fine: return "tidy enough. watching."
        case .worried: return "getting cramped in here."
        case .panic: return "disk nearly full! clean up!"
        case .sleepy: return "nothing to do. zzz."
        }
    }
}

enum Art {
    /// Bot on the left, text lines on the right.
    static func beside(_ art: [String], _ text: [String], width: Int = 12, top: Int = 0) -> String {
        let n = max(art.count, text.count + top)
        return (0..<n).map { i in
            let a = i < art.count ? art[i] : ""
            let t = i - top
            return pad(a, width) + " " + (t >= 0 && t < text.count ? text[t] : "")
        }.joined(separator: "\n")
    }

    static func gauge(_ d: DiskStatus, width: Int = 30) -> String {
        let filled = Int((d.fraction * Double(width)).rounded())
        let color: (String) -> String = d.fraction > 0.95 ? T.red : d.fraction > 0.85 ? T.yellow : T.green
        return color(String(repeating: "█", count: filled)) + T.dim(String(repeating: "░", count: max(0, width - filled)))
    }

    static func bar(_ part: Int64, of whole: Int64, width: Int = 18) -> String {
        guard whole > 0 else { return "" }
        let f = Double(part) / Double(whole) * Double(width)
        let full = Int(f)
        let eighths = ["", "▏", "▎", "▍", "▌", "▋", "▊", "▉"]
        let rem = eighths[min(7, Int((f - Double(full)) * 8))]
        return T.rust(String(repeating: "█", count: full) + rem)
    }

    static func sparkline(_ v: [Double]) -> String {
        guard let lo = v.min(), let hi = v.max(), hi > lo else { return String(repeating: "▄", count: v.count) }
        let ticks = Array("▁▂▃▄▅▆▇█")
        return String(v.map { ticks[Int(($0 - lo) / (hi - lo) * 7)] })
    }

    static let tierBadge: [Tier: String] = [.lossless: "lossless", .regenerable: "regen", .orphan: "orphan", .judgment: "judgment"]

    static func tier(_ t: Tier) -> String {
        let s = pad(tierBadge[t]!, 8)
        switch t {
        case .lossless: return T.plant(s)
        case .regenerable: return T.green(s)
        case .orphan: return T.sand(s)
        case .judgment: return T.yellow(s)
        }
    }

    /// Spinner while one item compacts.
    static func chug(_ label: String, work: @escaping () -> Outcome) -> Outcome {
        let sp = Spinner()
        sp.start("cleaning " + label)
        defer { sp.stop() }
        return work()
    }
}

extension Art {
    /// Two pixel rows per text row with ▀/▄ and truecolor. Plain blocks without color.
    static func big(_ face: Mascot.Face, pose: Mascot.Pose = .normal) -> [String] {
        let px = Mascot.pixels(face, theme: Theme.name, pose: pose)
        // Terminal.app has no 24-bit color; only use it when the terminal says so.
        let truecolor = ["truecolor", "24bit"].contains(ProcessInfo.processInfo.environment["COLORTERM"] ?? "")
        // Every palette color is an exact xterm-256 entry, so no lossy conversion.
        func idx(_ c: Mascot.RGB) -> Int {
            let levels: [UInt8] = [0, 95, 135, 175, 215, 255]
            if let r = levels.firstIndex(of: c.r), let g = levels.firstIndex(of: c.g), let b = levels.firstIndex(of: c.b),
               !(c.r == c.g && c.g == c.b && !levels.contains(c.r)) {
                return 16 + 36 * r + 6 * g + b
            }
            let v = Int(c.r)
            return 232 + max(0, min(23, (v - 8) / 10))
        }
        func fg(_ c: Mascot.RGB) -> String { truecolor ? "38;2;\(c.r);\(c.g);\(c.b)" : "38;5;\(idx(c))" }
        func bg(_ c: Mascot.RGB) -> String { truecolor ? "48;2;\(c.r);\(c.g);\(c.b)" : "48;5;\(idx(c))" }
        var out: [String] = []
        for y in stride(from: 0, to: px.count, by: 2) {
            var line = ""
            for x in 0..<px[y].count {
                let top = px[y][x], bot = y + 1 < px.count ? px[y + 1][x] : nil
                switch (top, bot) {
                case (nil, nil): line += " "
                case (let t?, nil): line += T.color ? T.c(fg(t), "▀") : "▀"
                case (nil, let b?): line += T.color ? T.c(fg(b), "▄") : "▄"
                case (let t?, let b?): line += T.color ? T.c(fg(t) + ";" + bg(b), "▀") : "█"
                }
            }
            out.append("  " + line)
        }
        return out
    }
}
