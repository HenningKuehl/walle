import Foundation

/// walle, pixel-art edition: a little bin-bot with a hinged lid, a visor with glowing
/// eyes, a belly hatch, two wheels, and a compacted cube at its side. Original design.
/// One pixel grid drives both the terminal (half-block truecolor) and the menu bar app.
public enum Mascot {
    public enum Face: Sendable { case happy, fine, worried, panic, sleepy }

    public struct RGB: Sendable, Equatable { public let r, g, b: UInt8 }

    // . transparent  A antenna  B bulb  L lid  l lid shade  O body  o body shade  h hatch
    // V visor  E eye  e eye glint  W wheel  w hub  C cube  c cube shade
    static let base: [String] = [
        "..LLLLLLL..",
        ".LVVVVVVVL.",
        ".LVEVVVEVL.",
        ".LVVVVVVVL.",
        "..LLLLLLL..",
        "...GGGGG...",
        "..aGYGGGa..",
        "..aGGGGGa..",
        "...GGGGG...",
    ]

    public enum Pose: Sendable { case normal, blink, lookLeft, lookRight, read, sweep, scan }

    public static let themes = ["standard", "noir", "cyberpunk", "martian", "contrast"]

    static func palette(_ face: Face, theme: String) -> [Character: RGB] {
        func g(_ v: UInt8) -> RGB { RGB(r: v, g: v, b: v) }
        let eye: RGB
        switch face {
        case .panic: eye = RGB(r: 215, g: 0, b: 0)
        case .sleepy: eye = g(58)
        default: eye = g(238)
        }
        var p: [Character: RGB] = [
            "L": g(168), "l": g(118), "V": g(18), "E": eye, "G": g(138), "Y": RGB(r: 255, g: 215, b: 0), "a": g(168),
            "K": RGB(r: 135, g: 95, b: 0), "P": g(238), "S": RGB(r: 215, g: 175, b: 95), "C": RGB(r: 0, g: 255, b: 255),
        ]
        switch theme {
        case "noir":
            p["Y"] = g(238); p["K"] = g(78); p["S"] = g(198); p["C"] = g(238)
        case "cyberpunk":
            p["L"] = RGB(r: 175, g: 0, b: 255); p["a"] = RGB(r: 175, g: 0, b: 255); p["G"] = g(58)
            p["Y"] = RGB(r: 255, g: 0, b: 175); if face != .panic { p["E"] = RGB(r: 0, g: 255, b: 255) }
        case "martian":
            p["L"] = RGB(r: 215, g: 95, b: 0); p["a"] = RGB(r: 215, g: 95, b: 0); p["G"] = RGB(r: 135, g: 95, b: 0)
            p["V"] = RGB(r: 95, g: 0, b: 0); p["Y"] = RGB(r: 255, g: 175, b: 0); if face != .panic { p["E"] = RGB(r: 255, g: 175, b: 0) }
        case "contrast":
            p["L"] = g(238); p["a"] = g(238); p["V"] = RGB(r: 0, g: 0, b: 0); p["G"] = g(168)
            p["Y"] = RGB(r: 255, g: 255, b: 0); if face != .panic { p["E"] = RGB(r: 255, g: 255, b: 0) }
        default: break
        }
        return p
    }

    /// The pixel grid for a mood, theme and pose.
    public static func pixels(_ face: Face, theme: String = "standard", pose: Pose = .normal) -> [[RGB?]] {
        var rows = base.map { Array($0) }
        func eyes(row: Int, cols: [Int], _ c: Character = "E") {
            for x in [3, 7] { rows[2][x] = "V" }
            for x in cols { rows[row][x] = c }
        }
        switch pose {
        case .normal: break
        case .blink: eyes(row: 2, cols: [3, 7], "l")
        case .lookLeft: eyes(row: 2, cols: [2, 6])
        case .lookRight: eyes(row: 2, cols: [4, 8])
        case .read:
            eyes(row: 3, cols: [3, 7])
            rows[6] = Array("..aKPPPKa..")
            rows[7] = Array("..aKPPPKa..")
        case .scan: eyes(row: 2, cols: [3, 7], "C")
        case .sweep:
            rows = rows.map { $0 + Array("..") }
            rows[5][11] = "K"; rows[6][10] = "K"; rows[7][10] = "K"; rows[8][9] = "S"; rows[8][10] = "S"; rows[8][11] = "S"
            rows[6][8] = "a"
        }
        if face == .sleepy && pose != .read { eyes(row: 2, cols: [3, 7], "l") }
        let pal = palette(face, theme: theme)
        return rows.map { $0.map { pal[$0] } }
    }

    /// The colours of each part (L lid, V visor, E eyes, G body, Y belly lamp, a arms) for a mood and theme.
    public static func colors(_ face: Face, theme: String) -> [Character: RGB] { palette(face, theme: theme) }

    /// The bare pixel grid, for monochrome uses like the menu bar icon.
    public static var grid: [String] { base }

    public static func face(free: Int64, total: Int64, floorGB: Double) -> Face {
        let fr = Double(free) / 1e9
        let used = total > 0 ? 1 - Double(free) / Double(total) : 0
        if fr < floorGB / 4 || used > 0.98 { return .panic }
        if fr < floorGB || used > 0.92 { return .worried }
        if used > 0.80 { return .fine }
        return .happy
    }
}
