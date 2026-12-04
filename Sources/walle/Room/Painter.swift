import Foundation
import simd

/// Puts frames on the terminal. Only cells that changed since the last frame are written,
/// so a full-screen scene stays smooth. Truecolor where the terminal has it, else the
/// nearest of the 256 xterm colours.
final class Painter {
    private var cols = 0, rows = 0
    private var prevG: [UInt32] = [], prevF: [UInt32] = [], prevB: [UInt32] = []
    let truecolor: Bool

    init() {
        let env = ProcessInfo.processInfo.environment
        let ct = (env["COLORTERM"] ?? "").lowercased()
        let prog = env["TERM_PROGRAM"] ?? ""
        truecolor = ct.contains("truecolor") || ct.contains("24bit")
            || ["iTerm.app", "WezTerm", "ghostty", "vscode", "Hyper", "Tabby", "WarpTerminal"].contains(prog)
            || (env["TERM"] ?? "").contains("kitty") || (env["TERM"] ?? "").contains("ghostty")
    }

    /// Forget what's on screen (after a resize or coming back from another view).
    func reset(cols: Int, rows: Int) {
        self.cols = cols; self.rows = rows
        prevG = .init(repeating: 0xFFFF_FFFF, count: cols * rows)
        prevF = prevG; prevB = prevG
        T.write("\u{1B}[0m\u{1B}[2J")
    }

    @inline(__always) private func pack(_ c: V3) -> UInt32 {
        // 5 bits a channel: invisible steps, far fewer redraws
        let r = UInt32(clamp01(c.x) * 31), g = UInt32(clamp01(c.y) * 31), b = UInt32(clamp01(c.z) * 31)
        return r << 10 | g << 5 | b
    }

    private func sgr(_ v: UInt32, bg: Bool) -> String {
        let r = Int(v >> 10 & 31) * 255 / 31, g = Int(v >> 5 & 31) * 255 / 31, b = Int(v & 31) * 255 / 31
        if truecolor { return "\u{1B}[\(bg ? 48 : 38);2;\(r);\(g);\(b)m" }
        return "\u{1B}[\(bg ? 48 : 38);5;\(xterm256(r, g, b))m"
    }

    /// What a colour becomes on a 256-colour terminal (for previews).
    static func as256(_ c: V3) -> V3 {
        let p = Painter(), r = Int(clamp01(c.x) * 255), g = Int(clamp01(c.y) * 255), b = Int(clamp01(c.z) * 255)
        let i = p.xterm256(r, g, b)
        if i >= 232 { let v = Float(8 + (i - 232) * 10) / 255; return V3(v, v, v) }
        let steps: [Float] = [0, 95, 135, 175, 215, 255]
        let k = i - 16
        return V3(steps[k / 36], steps[k / 6 % 6], steps[k % 6]) / 255
    }

    private func xterm256(_ r: Int, _ g: Int, _ b: Int) -> Int {
        let steps = [0, 95, 135, 175, 215, 255]
        func idx(_ v: Int) -> Int { var best = 0; for (k, s) in steps.enumerated() where abs(s - v) < abs(steps[best] - v) { best = k }; return best }
        let ri = idx(r), gi = idx(g), bi = idx(b)
        let cube = 16 + 36 * ri + 6 * gi + bi
        let cd = (steps[ri] - r) * (steps[ri] - r) + (steps[gi] - g) * (steps[gi] - g) + (steps[bi] - b) * (steps[bi] - b)
        let avg = (r + g + b) / 3
        let gi2 = max(0, min(23, (avg - 8) / 10)), gv = 8 + gi2 * 10
        let gd = (gv - r) * (gv - r) + (gv - g) * (gv - g) + (gv - b) * (gv - b)
        return gd < cd ? 232 + gi2 : cube
    }

    func paint(_ glyphs: [UInt32], _ fg: [V3], _ bg: [V3]) {
        var out = "\u{1B}[?7l"
        out.reserveCapacity(cols * rows * 4)
        var penF: UInt32 = 0xFFFF_FFFF, penB: UInt32 = 0xFFFF_FFFF
        var cursor = -1
        for i in 0..<(cols * rows) {
            let g = glyphs[i]
            let f = pack(fg[i]), b = pack(bg[i])
            // a blank cell's ink doesn't matter
            let fEff = g == 32 ? prevF[i] : f
            if g == prevG[i] && fEff == prevF[i] && b == prevB[i] { continue }
            if cursor != i { out += "\u{1B}[\(i / cols + 1);\(i % cols + 1)H" }
            if b != penB { out += sgr(b, bg: true); penB = b }
            if g != 32 && f != penF { out += sgr(f, bg: false); penF = f }
            out.unicodeScalars.append(Unicode.Scalar(g) ?? " ")
            prevG[i] = g; prevF[i] = fEff; prevB[i] = b
            cursor = (i % cols == cols - 1) ? -1 : i + 1
        }
        out += "\u{1B}[0m\u{1B}[?7h"
        T.write(out)
    }
}
