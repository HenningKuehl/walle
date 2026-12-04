import Foundation

/// What your agent decided last time it read your context, remembered so the 10-minute
/// rules-only patrol follows it too. A verdict lapses when your context changes, after a
/// week, or when the thing grows a lot (then it's worth a fresh look).
public enum Verdicts {
    struct V: Codable { var keep: Bool; var why: String; var by: String; var bytes: Int64; var at: Date }
    struct File: Codable { var stamp: String; var at: Date; var items: [String: V] }

    static var file: String { Directive.dir + "/verdicts.json" }

    static func load() -> File? {
        guard let d = FileManager.default.contents(atPath: file) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(File.self, from: d)
    }

    /// The context stamp the engine last reviewed against (nil = never reviewed).
    public static func reviewedStamp() -> String? { load()?.stamp }

    /// True when your notes changed since the agent last looked: time for a fresh review.
    public static func contextChanged(directive d: Directive = .load()) -> Bool {
        let now = Prefs.contextStamp(directive: d)
        guard let last = reviewedStamp() else { return !Prefs.notes().isEmpty || !d.contextFiles.isEmpty }
        return last != now
    }

    /// Remember the engine's calls on the rule leads.
    static func record(_ rev: Review, leads: [String: Candidate], directive d: Directive) {
        var items: [String: V] = [:]
        for rj in rev.rejected { if let c = leads[rj.lead] { items[c.path] = V(keep: true, why: rj.rationale, by: rev.analyst, bytes: c.bytes, at: Date()) } }
        for f in rev.findings where !f.lead.isEmpty {
            if let c = leads[f.lead] { items[c.path] = V(keep: false, why: f.rationale, by: rev.analyst, bytes: c.bytes, at: Date()) }
        }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(atPath: Directive.dir, withIntermediateDirectories: true)
        try? enc.encode(File(stamp: Prefs.contextStamp(directive: d), at: Date(), items: items)).write(to: URL(fileURLWithPath: file))
    }

    /// Apply what you and your agent already decided. Kept items move to held-back with the reason.
    static func apply(ready: inout [Candidate], held: inout [Candidate], directive d: Directive, now: Date = Date()) {
        let skipped = Prefs.declinedSizes(days: 30)
        let f = load()
        let fresh = f.map { $0.stamp == Prefs.contextStamp(directive: d) } ?? false
        let df = DateFormatter(); df.dateFormat = "MMM d"
        var keep: [Candidate] = []
        for var c in ready {
            if let s = skipped[c.path], c.bytes < max(s.bytes, 1) * 3 / 2 {
                c.proofs.append(Proof(false, "you", "you skipped this on \(df.string(from: s.at)); walle asks again if it grows by half"))
                held.append(c); continue
            }
            if fresh, let v = f?.items[c.path], now.timeIntervalSince(v.at) < 7 * 86400, c.bytes < max(v.bytes, 1) * 5 / 4 {
                if v.keep {
                    c.proofs.append(Proof(false, v.by, v.why))
                    held.append(c); continue
                }
                if !c.proofs.contains(where: { $0.check == v.by }) { c.proofs.append(Proof(true, v.by, v.why)) }
            }
            keep.append(c)
        }
        ready = keep
    }
}
