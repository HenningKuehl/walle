import Foundation

/// "What is actually eating my disk": bytes written in the last N hours, by folder.
public struct Eater: Codable, Sendable {
    public var path: String
    public var bytes: Int64
    public var files: Int
}

public enum Top {
    /// Walks home, /tmp and $TMPDIR for files modified in the window, then drills down:
    /// a folder is split into its children unless one child dominates it.
    /// Agent footprint only: agent homes, the workspaces they ran in, scratch they used.
    public static func agentRoots(_ fp: Footprint) -> [String] {
        var roots = Footprint.homes.map { expand($0.0) }.filter(isDir)
        roots += fp.deepWorkspaces.map(\.path)
        roots += fp.scratchRefs.keys.filter(exists)
        roots += fp.workspaces.filter(\.broad).map { $0.path + "/.git" }.filter(isDir)
        // drop roots nested in other roots
        let sorted = Set(roots).sorted()
        return sorted.filter { r in !sorted.contains { r != $0 && r.hasPrefix($0 + "/") } }
    }

    public static func eaters(hours: Double = 24, limit: Int = 12, roots: [String],
                              progress: (String) -> Void = { _ in }) -> [Eater] {
        let since = Date().addingTimeInterval(-hours * 3600).timeIntervalSince1970
        final class Node { var bytes: Int64 = 0; var files = 0; var kids: [String: Node] = [:] }
        let root = Node()
        for r in roots {
            progress("sniffing \(tilde(r))")
            let c = strdup(r); defer { free(c) }
            var argv: [UnsafeMutablePointer<CChar>?] = [c, nil]
            guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { continue }
            defer { fts_close(fts) }
            let skipTop = Set(["/Library/Containers/com.apple", "/.Trash"])
            _ = skipTop
            while let e = fts_read(fts) {
                guard Int32(e.pointee.fts_info) == FTS_F, let sp = e.pointee.fts_statp else { continue }
                let s = sp.pointee
                guard Double(s.st_mtimespec.tv_sec) >= since, s.st_blocks > 0 else { continue }
                let b = Int64(s.st_blocks) * 512
                let path = String(cString: e.pointee.fts_path)
                var n = root
                n.bytes += b; n.files += 1
                let comps = path.split(separator: "/").dropLast()
                for comp in comps.prefix(12) {
                    let k = String(comp)
                    if n.kids[k] == nil { n.kids[k] = Node() }
                    n = n.kids[k]!
                    n.bytes += b; n.files += 1
                }
            }
        }
        // Drill: expand the biggest node into children until we have `limit` rows.
        var rows: [(String, Node)] = []
        func descend(_ path: String, _ n: Node) -> (String, Node) {
            var p = path, cur = n
            while let (k, child) = cur.kids.max(by: { $0.value.bytes < $1.value.bytes }), Double(child.bytes) >= 0.7 * Double(cur.bytes), cur.kids.count > 0 {
                p += "/" + k; cur = child
                if cur.kids.isEmpty { break }
            }
            return (p, cur)
        }
        rows = [descend("", root)]
        let minRow = max(Int64(50 * 1_048_576), root.bytes / 200)
        while rows.count < limit {
            guard let i = rows.indices.filter({ !rows[$0].1.kids.isEmpty }).max(by: { rows[$0].1.bytes < rows[$1].1.bytes }) else { break }
            let (p, n) = rows.remove(at: i)
            let kids = n.kids.filter { $0.value.bytes >= minRow }.map { descend(p + "/" + $0.key, $0.value) }
            let covered = kids.reduce(Int64(0)) { $0 + $1.1.bytes }
            if kids.isEmpty { rows.append((p, Node())); rows[rows.count - 1].1.bytes = n.bytes; rows[rows.count - 1].1.files = n.files; continue }
            rows += kids
            if n.bytes - covered >= minRow {
                let rest = Node(); rest.bytes = n.bytes - covered; rest.files = n.files
                rows.append((p + "/…other", rest))
            }
        }
        return rows.sorted { $0.1.bytes > $1.1.bytes }.prefix(limit).map { Eater(path: $0.0, bytes: $0.1.bytes, files: $0.1.files) }
    }
}
