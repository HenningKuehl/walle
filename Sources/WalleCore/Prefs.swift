import Foundation

/// What walle knows about the user's taste: their past yes/no choices (from the ledger) plus
/// free-text notes they or their agent wrote with `walle note`. The engine reads all of it.
public enum Prefs {
    /// Free-form markdown: one-line notes, or whole paragraphs about your projects.
    public static var contextFile: String { Directive.dir + "/context.md" }
    static var oldNotesFile: String { Directive.dir + "/notes.md" }

    static func migrate() {
        if !exists(contextFile), exists(oldNotesFile) { try? FileManager.default.moveItem(atPath: oldNotesFile, toPath: contextFile) }
    }

    public static func notes() -> [String] {
        migrate()
        return ((try? String(contentsOfFile: contextFile, encoding: .utf8)) ?? "")
            .split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "- ").union(.whitespaces)) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    public static func addNote(_ s: String) {
        migrate()
        try? FileManager.default.createDirectory(atPath: Directive.dir, withIntermediateDirectories: true)
        let line = "- " + s.replacingOccurrences(of: "\n", with: " ") + "\n"
        if let h = FileHandle(forWritingAtPath: contextFile) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? ("# What walle should know\n\n" + line).write(toFile: contextFile, atomically: true, encoding: .utf8)
        }
    }

    /// Paths in a note that says to leave them alone. These become hard protections,
    /// so they hold even when no agent is around to read the note.
    public static func keepPaths(in note: String) -> [String] {
        let l = note.lowercased()
        let words = Set(l.split(whereSeparator: { !$0.isLetter && $0 != "'" }).map(String.init))
        let keep: Set<String> = ["never", "don't", "dont", "keep", "leave", "protect", "important", "need", "needed", "careful"]
        guard !words.isDisjoint(with: keep) || l.contains("do not") || l.contains("not touch") else { return [] }
        let trim = CharacterSet(charactersIn: "\"'`,.;:()[]")
        return note.split(whereSeparator: { $0 == " " }).map { String($0).trimmingCharacters(in: trim) }
            .filter { $0.hasPrefix("~/") || ($0.hasPrefix("/") && $0.count > 1) }
            .map { tilde((expand($0) as NSString).standardizingPath) }
            .filter { exists(expand($0)) }
    }

    /// Everything the user told walle, as one document for the engine: context.md, any files
    /// they linked, and WALLE.md files at the root of agent workspaces.
    public static func context(workspaces: [String] = [], directive d: Directive = .load(), limit: Int = 24_000) -> String {
        migrate()
        var parts: [String] = []
        if let t = try? String(contentsOfFile: contextFile, encoding: .utf8), !t.isEmpty { parts.append(t) }
        for f in d.contextFiles {
            if let t = try? String(contentsOfFile: expand(f), encoding: .utf8) { parts.append("## from \(f)\n" + t) }
        }
        for w in workspaces where exists(w + "/WALLE.md") {
            if let t = try? String(contentsOfFile: w + "/WALLE.md", encoding: .utf8) { parts.append("## \(tilde(w))/WALLE.md (applies inside \(tilde(w)))\n" + t) }
        }
        let all = parts.joined(separator: "\n\n")
        return all.count > limit ? String(all.prefix(limit)) + "\n…(truncated)" : all
    }

    /// Changes whenever context.md or a linked file changes. Cheap: sizes and dates only.
    public static func contextStamp(directive d: Directive = .load()) -> String {
        migrate()
        return ([contextFile] + d.contextFiles.map(expand)).map { p -> String in
            var st = stat()
            guard lstat(p, &st) == 0 else { return "-" }
            return "\(st.st_size):\(st.st_mtimespec.tv_sec)"
        }.joined(separator: "|")
    }

    /// Paths the user said no to, most recent first.
    public static func declined(days: Double = 60) -> [String: Date] {
        declinedSizes(days: days).mapValues(\.at)
    }

    /// Paths the user skipped, with when and how big they were then.
    public static func declinedSizes(days: Double = 60) -> [String: (at: Date, bytes: Int64)] {
        let since = Date().addingTimeInterval(-days * 86400)
        var out: [String: (at: Date, bytes: Int64)] = [:]
        let all = Ledger.all()
        for e in all where e.kind == .declined && e.at > since {
            if let p = e.path, e.at > (out[p]?.at ?? .distantPast) { out[p] = (e.at, e.bytes ?? 0) }
        }
        // A later approval of the same path cancels the no.
        for e in all where e.kind == .approved { if let p = e.path, let d = out[p], e.at > d.at { out[p] = nil } }
        return out
    }

    /// Short lines for the engine prompt.
    public static func summary() -> [String] {
        var yes: [String: Int] = [:], no: [String: Int] = [:]
        for e in Ledger.all() {
            guard let r = e.rule else { continue }
            if e.kind == .approved { yes[r, default: 0] += 1 }
            if e.kind == .declined { no[r, default: 0] += 1 }
        }
        var out: [String] = []
        for r in Set(yes.keys).union(no.keys).sorted() {
            out.append("\(r): approved \(yes[r] ?? 0)×, declined \(no[r] ?? 0)×")
        }
        let f = ISO8601DateFormatter()
        for (p, d) in declined().sorted(by: { $0.value > $1.value }).prefix(25) {
            out.append("declined \(p) on \(f.string(from: d))")
        }
        return out
    }
}

/// When the background patrol last ran, so the CLI can say whether anyone's watching.
public enum PatrolState {
    static var file: String { Directive.dir + "/patrol.json" }
    struct S: Codable { var at: Date; var by: String }

    public static func mark(_ by: String) {
        try? FileManager.default.createDirectory(atPath: Directive.dir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(S(at: Date(), by: by)).write(to: URL(fileURLWithPath: file))
    }

    public static func last() -> (at: Date, by: String)? {
        guard let d = FileManager.default.contents(atPath: file), let s = try? JSONDecoder().decode(S.self, from: d) else { return nil }
        return (s.at, s.by)
    }
}
