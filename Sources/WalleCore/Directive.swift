import Foundation

/// A folder of versioned tool installs: keep the newest N.
public struct VersionStore: Codable, Sendable {
    public var path: String
    public var keep: Int
    /// Folder is write-protected on purpose; only clean it if you said so.
    public var allowReadOnly: Bool

    public init(path: String, keep: Int, allowReadOnly: Bool) {
        self.path = path; self.keep = keep; self.allowReadOnly = allowReadOnly
    }
}

/// A folder of per-run session dirs that go stale.
public struct SessionStore: Codable, Sendable {
    public var path: String
    public var olderThanHours: Double

    public init(path: String, olderThanHours: Double) {
        self.path = path; self.olderThanHours = olderThanHours
    }
}

/// Your standing orders. Lives at ~/.walle/directive.json; edit with `walle directive`.
public struct Directive: Codable, Sendable {
    /// Never touch anything with a file modified in this window.
    public var quietHours: Double = 24
    /// Below this much free space walle considers it a crisis.
    public var floorGB: Double = 20
    /// Leftovers in the old holding bay get freed after this long.
    public var holdHours: Double = 72
    /// Extra agent workspaces. Normally empty: walle learns where Claude Code and Codex
    /// work from their own session records.
    public var roots: [String] = []
    /// Who reviews walle's findings: "auto" (claude, then codex), "claude", "codex", or "off".
    public var analyst: String = "auto"
    /// Optional model override for the analyst (passed as --model / -m).
    public var analystModel: String? = nil
    /// Finished first-run setup (or was configured non-interactively).
    public var onboarded: Bool = false
    public var theme: String = "standard"
    /// Your own markdown files walle's agent reads as context (project notes, what to keep).
    public var contextFiles: [String] = []
    /// Never touched, never proposed. Prefix match.
    public var protect: [String] = []
    /// Per-rule switch. Missing = rule default.
    public var rules: [String: Bool] = [:]
    public var versionStores: [VersionStore] = []
    public var sessionStores: [SessionStore] = []
    /// Stale work dirs: untouched this many days...
    public var staleDays: Double = 7
    /// ...and at least this big.
    public var staleMinGB: Double = 1
    /// Identical files at least this big get clone-merged.
    public var dupeMinMB: Double = 32

    public init() {}

    /// Places walle refuses to touch no matter what you configure.
    public static let hardProtect: [String] = [
        "~/Library/Messages", "~/Library/Mail", "~/Library/Keychains", "~/.ssh", "~/.gnupg",
        "~/Library/Mobile Documents", "~/Library/CloudStorage", "~/Library/Photos",
        "~/Pictures/Photos Library.photoslibrary",
        "~/Library/Group Containers/group.com.apple.notes", "~/Library/Containers/com.apple.Notes",
        "~/Library/Calendars", "~/Library/Application Support/AddressBook",
        "~/.walle/directive.json",
    ]

    public var quiet: TimeInterval { quietHours * 3600 }

    public func isProtected(_ path: String) -> String? {
        for p in Directive.hardProtect + protect {
            let e = expand(p)
            if path == e || path.hasPrefix(e + "/") || e.hasPrefix(path + "/") { return p }
        }
        return nil
    }

    public func enabled(_ rule: String, default d: Bool = true) -> Bool {
        if let v = rules[rule] { return v }
        // prefix switches: "cache": false disables cache.*
        if let dot = rule.firstIndex(of: "."), let v = rules[String(rule[..<dot])] { return v }
        return d
    }

    // MARK: persistence

    public static var dir: String { ProcessInfo.processInfo.environment["WALLE_HOME"] ?? expand("~/.walle") }
    public static var file: String { dir + "/directive.json" }

    public static func load() -> Directive {
        guard let d = FileManager.default.contents(atPath: file),
              let v = try? JSONDecoder().decode(Directive.self, from: d) else { return Directive() }
        return v
    }

    public func save() throws {
        try FileManager.default.createDirectory(atPath: Directive.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: URL(fileURLWithPath: Directive.file), options: .atomic)
    }
}

extension Directive {
    // Tolerate older/partial files: every field optional on decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Directive()
        quietHours = try c.decodeIfPresent(Double.self, forKey: .quietHours) ?? d.quietHours
        floorGB = try c.decodeIfPresent(Double.self, forKey: .floorGB) ?? d.floorGB
        holdHours = try c.decodeIfPresent(Double.self, forKey: .holdHours) ?? d.holdHours
        roots = try c.decodeIfPresent([String].self, forKey: .roots) ?? d.roots
        protect = try c.decodeIfPresent([String].self, forKey: .protect) ?? d.protect
        rules = try c.decodeIfPresent([String: Bool].self, forKey: .rules) ?? d.rules
        versionStores = try c.decodeIfPresent([VersionStore].self, forKey: .versionStores) ?? d.versionStores
        sessionStores = try c.decodeIfPresent([SessionStore].self, forKey: .sessionStores) ?? d.sessionStores
        staleDays = try c.decodeIfPresent(Double.self, forKey: .staleDays) ?? d.staleDays
        staleMinGB = try c.decodeIfPresent(Double.self, forKey: .staleMinGB) ?? d.staleMinGB
        dupeMinMB = try c.decodeIfPresent(Double.self, forKey: .dupeMinMB) ?? d.dupeMinMB
        analyst = try c.decodeIfPresent(String.self, forKey: .analyst) ?? d.analyst
        analystModel = try c.decodeIfPresent(String.self, forKey: .analystModel)
        onboarded = try c.decodeIfPresent(Bool.self, forKey: .onboarded) ?? false
        theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? "standard"
        contextFiles = try c.decodeIfPresent([String].self, forKey: .contextFiles) ?? []
    }
}
