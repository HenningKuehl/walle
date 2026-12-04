import Foundation

/// walle never cleans on its own. It taps you on the shoulder when something is worth a look:
/// the disk is in trouble, or a real pile has built up. Shared by the menu bar app and the
/// background patrol so you never get two pings for the same thing.
public enum Nudge {
    static var file: String { Directive.dir + "/nudge.json" }
    struct S: Codable { var at: Date; var ready: Int64 }

    /// Ready this much and walle mentions it (once a day, or sooner if it grew a lot).
    public static let pileBytes: Int64 = 10_000_000_000

    public struct Message: Sendable { public var title: String; public var body: String }

    /// What to say now, or nil to stay quiet. Call `sent()` after showing it.
    public static func check(disk: DiskStatus, forecast: Forecast?, ready: [Candidate], directive: Directive,
                             now: Date = Date()) -> Message? {
        let readyB = ready.reduce(Int64(0)) { $0 + $1.bytes }
        let last = load()
        let since = last.map { now.timeIntervalSince($0.at) } ?? .infinity
        let hoursLeft = forecast?.hoursToFull
        let crisis = Double(disk.free) / 1e9 < directive.floorGB || (hoursLeft ?? .infinity) < 12
        let pile = readyB >= pileBytes && (since > 20 * 3600 || readyB > (last?.ready ?? 0) + 5_000_000_000)
        guard (crisis && since > 2 * 3600) || pile else { return nil }

        var title = "\(fmtBytes(disk.free)) free"
        if let h = hoursLeft, h < 48 { title += " · full in ~\(Int(h))h" }
        guard readyB > 0, let top = ready.max(by: { $0.bytes < $1.bytes }) else {
            return Message(title: title, body: "Disk is getting full, and nothing your agents left is safe to clean yet.")
        }
        let n = ready.count
        var body = "\(fmtBytes(readyB)) your agents left behind is ready to clean (\(n) item\(n == 1 ? "" : "s")). "
        body += "Biggest: \(top.title), \(fmtBytes(top.bytes)). \(top.why)"
        return Message(title: title, body: body)
    }

    public static func sent(ready: Int64, now: Date = Date()) {
        try? FileManager.default.createDirectory(atPath: Directive.dir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(S(at: now, ready: ready)).write(to: URL(fileURLWithPath: file))
    }

    static func load() -> S? {
        guard let d = FileManager.default.contents(atPath: file) else { return nil }
        return try? JSONDecoder().decode(S.self, from: d)
    }
}
