import Foundation

/// Every disk sample and every decision, append-only in ~/.walle/ledger.jsonl.
/// It powers the burn-rate forecast, `walle report`, and learning which rules you trust.
public struct Event: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case sample      // free-space reading
        case approved    // you said yes to a candidate
        case declined    // you said no
        case compacted   // walle did it; bytes = measured freed (df before/after)
        case held        // moved to holding bay
        case rescued     // brought back from holding bay
        case purged      // holding bay emptied for real
    }
    public var at: Date
    public var kind: Kind
    public var rule: String?
    public var path: String?
    public var bytes: Int64?
    public var free: Int64?
    public var agent: Agent?
    public var mode: String?   // old ledgers only

    public init(_ kind: Kind, rule: String? = nil, path: String? = nil, bytes: Int64? = nil,
                free: Int64? = nil, agent: Agent? = nil) {
        self.at = Date(); self.kind = kind; self.rule = rule; self.path = path
        self.bytes = bytes; self.free = free; self.agent = agent
    }
}

public enum Ledger {
    public static var file: String { Directive.dir + "/ledger.jsonl" }

    public static func append(_ e: Event) {
        try? FileManager.default.createDirectory(atPath: Directive.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard var line = try? enc.encode(e) else { return }
        line.append(0x0A)
        if let h = FileHandle(forWritingAtPath: file) {
            h.seekToEndOfFile(); h.write(line); try? h.close()
        } else {
            FileManager.default.createFile(atPath: file, contents: line)
        }
    }

    public static func all() -> [Event] {
        guard let d = FileManager.default.contents(atPath: file) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return d.split(separator: 0x0A).compactMap { try? dec.decode(Event.self, from: Data($0)) }
    }

    /// Record a free-space sample (at most one per 5 minutes).
    @discardableResult
    public static func sample(_ disk: DiskStatus = .current()) -> DiskStatus {
        let last = all().last { $0.kind == .sample }
        if let last, Date().timeIntervalSince(last.at) < 300 { return disk }
        append(Event(.sample, free: disk.free))
        return disk
    }

    public static func approvals() -> [String: (yes: Int, no: Int, rescued: Int)] {
        var m: [String: (yes: Int, no: Int, rescued: Int)] = [:]
        for e in all() {
            guard let r = e.rule else { continue }
            var v = m[r] ?? (0, 0, 0)
            switch e.kind {
            case .approved: v.yes += 1
            case .declined: v.no += 1
            case .rescued: v.rescued += 1
            default: continue
            }
            m[r] = v
        }
        return m
    }
}

// MARK: - Forecast

public struct Forecast: Codable, Sendable {
    /// Bytes consumed per hour over the window (net of your cleanups).
    public var bytesPerHour: Double
    public var hoursToFull: Double?
    public var window: Double
    public var samples: Int

    public var perDay: Double { bytesPerHour * 24 }

    /// Burn rate from free-space samples. Cleanups would make the line jump up, so we
    /// add back what walle freed in the window to measure what the agents actually wrote.
    public static func compute(events: [Event] = Ledger.all(), hours: Double = 12,
                               now disk: DiskStatus = .current()) -> Forecast? {
        let since = Date().addingTimeInterval(-hours * 3600)
        let samples = events.filter { $0.kind == .sample && $0.at >= since && $0.free != nil }
        guard let first = samples.first, samples.count >= 2 else { return nil }
        let span = Date().timeIntervalSince(first.at) / 3600
        guard span >= 0.5 else { return nil }
        let freed = events.filter { ($0.kind == .compacted || $0.kind == .purged) && $0.at >= first.at }
            .reduce(Int64(0)) { $0 + max(0, $1.bytes ?? 0) }
        let consumed = Double(first.free! - disk.free + freed)
        let rate = max(0, consumed / span)
        let ttf: Double? = rate > 1 ? Double(disk.free) / rate : nil
        return Forecast(bytesPerHour: rate, hoursToFull: ttf, window: span, samples: samples.count)
    }
}
