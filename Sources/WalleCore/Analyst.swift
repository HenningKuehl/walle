import Foundation

/// The engine: Claude Code (or Codex) does the investigation.
///
/// walle starts a headless, read-only session of your agent and has it investigate the disk
/// the way you'd do it by hand: where are the agents writing, what's dead, what's duplicated,
/// what's a final artifact vs. an intermediate. walle's built-in rules go in as *leads*.
///
/// The engine proposes. walle disposes: every proposal is re-measured and must pass walle's
/// own guards (agent-made, quiet, idle, git-clean, unprotected) before it can be compacted.
public struct EngineFinding: Codable, Sendable {
    public var lead: String          // rule candidate id it confirms, or ""
    public var paths: [String]
    public var action: String        // remove | git-prune | empty
    public var title: String
    public var tier: String          // orphan | regenerable | judgment
    public var rationale: String
    public var evidence: [String]
}

public struct EngineReject: Codable, Sendable {
    public var lead: String
    public var rationale: String
}

public struct EngineLeak: Codable, Sendable {
    public var title: String
    public var fix: String
}

public struct Review: Codable, Sendable {
    public var analyst: String
    public var model: String?
    public var summary: String
    public var findings: [EngineFinding]
    public var rejected: [EngineReject]
    public var leaks: [EngineLeak]
    public var seconds: Double
    public var steps: Int
    public var error: String?
}

public enum Analyst {
    public static func pick(_ d: Directive, installed: [Agent: String]) -> (Agent, String)? {
        switch d.analyst {
        case "off": return nil
        case "claude": return installed[.claude].map { (.claude, $0) }
        case "codex": return installed[.codex].map { (.codex, $0) }
        default:
            if let c = installed[.claude] { return (.claude, c) }
            if let c = installed[.codex] { return (.codex, c) }
            return nil
        }
    }

    static let schema = """
    {"type":"object","additionalProperties":false,"required":["summary","findings","rejected","leaks"],"properties":{
      "summary":{"type":"string"},
      "findings":{"type":"array","items":{"type":"object","additionalProperties":false,
        "required":["lead","paths","action","title","tier","rationale","evidence"],
        "properties":{"lead":{"type":"string"},"paths":{"type":"array","items":{"type":"string"}},
          "action":{"type":"string","enum":["remove","git-prune","empty"]},"title":{"type":"string"},
          "tier":{"type":"string","enum":["orphan","regenerable","judgment"]},"rationale":{"type":"string"},
          "evidence":{"type":"array","items":{"type":"string"}}}}},
      "rejected":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["lead","rationale"],
        "properties":{"lead":{"type":"string"},"rationale":{"type":"string"}}}},
      "leaks":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["title","fix"],
        "properties":{"title":{"type":"string"},"fix":{"type":"string"}}}}
    }}
    """

    static func prompt(context: String, quietHours: Double) -> String {
        """
        You are the engine of walle, a disk janitor for people who run Claude Code and Codex hard.
        Investigate this Mac and find disk space wasted by coding-agent exhaust: things Claude Code or
        Codex created that nobody needs anymore. Work like a careful senior engineer doing this by hand.

        SCOPE: only agent output. That means the agent workspaces listed below, the agents' own folders
        (~/.claude, ~/.codex, ~/.local/share/claude), and /tmp or $TMPDIR scratch that agents used.
        Ignore everything else on the disk, even if it's big.

        HOW TO WORK
        - Start with `du -sh` on the biggest workspaces and agent folders, then drill down where the
          bytes are. Look at what grew recently (find -mtime -1 -size +50M).
        - Typical agent exhaust: Codex checkpoint repos (.git with refs/codex/*) and their dead
          tmp_pack_* or unreachable objects; superseded attempt/stage/run folders; duplicated large
          files across stage folders; venvs/node_modules/build output from finished runs; zips sitting
          next to their unzipped contents; scratch clones in /tmp; finished Codex worktrees.
        - Check the facts before proposing anything: the newest file *inside* (not the folder date),
          whether anything references it (configs, registries, scripts), and git status for checkouts.
          Nothing modified in the last \(Int(quietHours))h is eligible.
        - Read-only. Never delete, move, chmod or write anything. No git gc/prune/repack.
        - Be efficient: aim for under 40 tool calls.

        THE USER'S CONTEXT: context.userContext is what the user wrote about their work: notes, project
        descriptions, what matters to them. It outranks every rule. If it says or implies something should
        be kept (a deliverable, an active project, a reference they come back to), reject that lead and
        quote the line from their context in the rationale. A WALLE.md section applies only inside its folder.
        context.history is their past yes/no choices. Don't re-propose a path they declined unless it grew
        a lot since; say so in the rationale if you do.
        Lean toward the kinds of things they keep approving.

        LEADS: walle's built-in rules already found the candidates below (ids in "leads"). For each lead,
        either confirm it (a finding with "lead" set to its id, same paths) or reject it with a reason.

        OUTPUT (JSON only, per the schema):
        - findings: each with absolute paths, action ("remove" deletes the paths; "git-prune" runs
          `git prune` in the repo whose work tree is paths[0]; "empty" clears a folder's contents),
          a short title in plain words (what it is, not how it was found), tier ("orphan": nothing references it; "regenerable": rebuilds itself;
          "judgment": might be someone's deliverable, the user decides), a rationale (one or two plain sentences a non-expert can follow: what it is, who made it, why nothing needs it),
          and evidence lines (sizes, dates, refs you actually checked). No hedging words like "probably".
          Each finding should be at least 100 MB unless it confirms a lead.
        - rejected: leads you checked and believe should be kept.
        - leaks: root causes worth fixing at the source (one line each, with the fix).
        - summary: two sentences for the user: what's eating the disk, and what's safe to reclaim.

        CONTEXT (JSON):
        \(context)
        """
    }

    struct Ctx: Encodable {
        struct L: Encodable { let id, rule, title, path, tier, why: String; let gb: Double; let proofs: [String] }
        struct W: Encodable { let path: String; let agents: [String]; let lastSeen: String; let sessions: Int; let broad: Bool }
        let disk: String
        let quietHours: Double
        let leads: [L]
        let workspaces: [W]
        let agentFolders: [String]
        let agentScratch: [String]
        let protected: [String]
        let userContext: String
        let history: [String]
    }

    public static func context(_ r: ScanResult, footprint fp: Footprint, directive d: Directive) -> String {
        let f = ISO8601DateFormatter()
        func l(_ x: Candidate) -> Ctx.L {
            .init(id: x.id, rule: x.rule, title: x.title, path: x.path, tier: x.tier.rawValue, why: x.why,
                  gb: (Double(x.bytes) / 1e9 * 100).rounded() / 100,
                  proofs: x.proofs.map { ($0.ok ? "✓ " : "✗ ") + $0.check + ": " + $0.detail })
        }
        // Top-level workspaces first (nested ones roll up), most sessions first.
        let tops = fp.workspaces.filter { w in !fp.workspaces.contains { $0.path != w.path && !$0.broad && w.path.hasPrefix($0.path + "/") } }
        let e = Ctx(
            disk: "\(fmtBytes(r.disk.free)) free of \(fmtBytes(r.disk.total))",
            quietHours: d.quietHours,
            leads: (r.candidates + r.heldBack.prefix(10)).map(l),
            workspaces: tops.sorted { $0.sessions > $1.sessions }.prefix(40).map {
                .init(path: $0.path, agents: $0.agents.map(\.label).sorted(), lastSeen: f.string(from: $0.lastSeen), sessions: $0.sessions, broad: $0.broad)
            },
            agentFolders: Footprint.homes.map { expand($0.0) }.filter(isDir),
            agentScratch: fp.scratchRefs.keys.sorted().prefix(80).map { $0 },
            protected: Directive.hardProtect.map(expand) + d.protect.map(expand),
            userContext: Prefs.context(workspaces: tops.map(\.path), directive: d),
            history: Prefs.summary())
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        return String(decoding: try! enc.encode(e), as: UTF8.self)
    }

    /// Run the engine. `activity` gets a short line for each step it takes (for the live feed).
    public static func investigate(_ r: ScanResult, footprint fp: Footprint, directive d: Directive,
                                   timeout: Double = 900, activity: @escaping (String) -> Void = { _ in }) -> Review? {
        guard let (agent, exe) = pick(d, installed: fp.installed) else { return nil }
        let t0 = Date()
        let text = prompt(context: context(r, footprint: fp, directive: d), quietHours: d.quietHours)
        let work = Directive.dir + "/engine"
        try? FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        let tmpdir = (NSTemporaryDirectory() as NSString).standardizingPath
        let addDirs = Array(Set(fp.deepWorkspaces.sorted { $0.sessions > $1.sessions }.prefix(25).map(\.path)
                                + Footprint.homes.map { expand($0.0) }.filter(isDir) + ["/private/tmp", tmpdir]))
        var raw = ""
        var err: String?
        var steps = 0
        switch agent {
        case .claude:
            var args = ["-p", text, "--output-format", "stream-json", "--verbose", "--json-schema", schema,
                        "--no-session-persistence", "--strict-mcp-config",
                        "--tools", "Bash,Read,Glob,Grep",
                        "--allowedTools", "Bash(ls:*)", "Bash(du:*)", "Bash(find:*)", "Bash(stat:*)", "Bash(file:*)",
                        "Bash(head:*)", "Bash(tail:*)", "Bash(wc:*)", "Bash(sort:*)", "Bash(shasum:*)", "Bash(cat:*)",
                        "Bash(git status:*)", "Bash(git log:*)", "Bash(git for-each-ref:*)", "Bash(git count-objects:*)",
                        "Bash(git worktree list:*)", "Bash(git -C:*)", "Bash(git rev-parse:*)", "Bash(git prune -n:*)",
                        "Bash(walle why:*)", "Bash(walle top:*)", "Bash(lsof:*)", "Read", "Glob", "Grep",
                        "--disallowedTools", "Edit", "Write", "NotebookEdit", "Bash(rm:*)", "Bash(mv:*)",
                        "Bash(git gc:*)", "Bash(git repack:*)", "Bash(walle compact:*)", "Bash(walle scan:*)"]
            args += ["--add-dir"] + addDirs
            if let m = d.analystModel { args += ["--model", m] }
            var final: [String: Any]?
            _ = runStreaming(exe, args, cwd: work, timeout: timeout) { line in
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                if obj["type"] as? String == "result" { final = obj; return }
                guard obj["type"] as? String == "assistant",
                      let msg = obj["message"] as? [String: Any], let content = msg["content"] as? [[String: Any]] else { return }
                for c in content where c["type"] as? String == "text" {
                    if let t = c["text"] as? String, let first = t.split(separator: "\n").first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        activity("say:" + first.trimmingCharacters(in: .whitespaces))
                    }
                }
                for c in content where c["type"] as? String == "tool_use" {
                    steps += 1
                    let input = c["input"] as? [String: Any] ?? [:]
                    let s = (input["command"] as? String) ?? (input["file_path"] as? String) ?? (input["pattern"] as? String) ?? (c["name"] as? String ?? "")
                    activity(s)
                }
            }
            if let obj = final {
                if let so = obj["structured_output"], let sd = try? JSONSerialization.data(withJSONObject: so) {
                    raw = String(decoding: sd, as: UTF8.self)
                } else if let res = obj["result"] as? String { raw = res }
                if (obj["is_error"] as? Bool) == true { err = (obj["result"] as? String) ?? "claude reported an error" }
            }
        case .codex:
            let schemaFile = work + "/schema.json", out = work + "/last.json"
            try? schema.write(toFile: schemaFile, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(atPath: out)
            var args = ["exec", "--json", "--ephemeral", "-s", "read-only", "--skip-git-repo-check", "--color", "never",
                        "--output-schema", schemaFile, "-o", out, "-C", work]
            for dir in addDirs { args += ["--add-dir", dir] }
            if let m = d.analystModel { args += ["-m", m] }
            args.append(text)
            _ = runStreaming(exe, args, cwd: work, timeout: timeout) { line in
                if line.contains("\"agent_message\""), let d = line.data(using: .utf8),
                   let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let item = o["item"] as? [String: Any], let t = item["text"] as? String,
                   let first = t.split(separator: "\n").first {
                    activity("say:" + first.trimmingCharacters(in: .whitespaces)); return
                }
                // any event carrying a "command" is a step
                if let r = line.range(of: "\"command\":\"") {
                    let rest = line[r.upperBound...]
                    if let end = rest.firstIndex(of: "\"") { steps += 1; activity(String(rest[..<end])) }
                }
            }
            raw = (try? String(contentsOfFile: out, encoding: .utf8)) ?? ""
        default: return nil
        }
        struct Out: Decodable { let summary: String; let findings: [EngineFinding]; let rejected: [EngineReject]; let leaks: [EngineLeak] }
        let parsed = extractJSON(raw).flatMap { try? JSONDecoder().decode(Out.self, from: Data($0.utf8)) }
        let secs = Date().timeIntervalSince(t0)
        guard let parsed else {
            return Review(analyst: agent.label, model: d.analystModel, summary: "", findings: [], rejected: [], leaks: [],
                          seconds: secs, steps: steps,
                          error: err ?? (raw.isEmpty ? "\(agent.label) gave no answer (timed out or not signed in?)" : "couldn't read \(agent.label)'s answer"))
        }
        return Review(analyst: agent.label, model: d.analystModel, summary: parsed.summary, findings: parsed.findings,
                      rejected: parsed.rejected, leaks: parsed.leaks, seconds: secs, steps: steps, error: nil)
    }

    static func extractJSON(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("{") { return t }
        guard let a = t.firstIndex(of: "{"), let b = t.lastIndex(of: "}") else { return nil }
        return String(t[a...b])
    }

    /// Turn the engine's proposals into candidates, each re-measured and guarded by walle.
    public static func merge(_ rev: Review, into r: inout ScanResult, ctx: Context) {
        guard rev.error == nil else { return }
        let who = rev.analyst
        let leads = Dictionary((r.candidates + r.heldBack).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var ready: [Candidate] = [], held: [Candidate] = r.heldBack
        var used = Set<String>()

        Verdicts.record(rev, leads: leads, directive: ctx.directive)

        for rj in rev.rejected {
            guard var c = leads[rj.lead], !used.contains(c.id) else { continue }
            used.insert(c.id)
            c.proofs.append(Proof(false, who, rj.rationale))
            held.removeAll { $0.id == c.id }
            held.append(c)
        }

        for f in rev.findings {
            if !f.lead.isEmpty, var c = leads[f.lead] {
                guard !used.contains(c.id) else { continue }
                used.insert(c.id)
                c.proofs.append(Proof(true, who, f.rationale))
                if f.tier == "judgment" { c.tier = .judgment }
                if c.cleared { ready.append(c) } else { held.removeAll { $0.id == c.id }; held.append(c) }
                continue
            }
            // A new finding: walle measures and guards it from scratch.
            let paths = f.paths.map { canonical((expand($0) as NSString).standardizingPath) }.filter { $0.hasPrefix("/") && exists($0) }
            guard !paths.isEmpty else { continue }
            let action: Action
            let anchor = paths[0]
            switch f.action {
            case "git-prune":
                let work = anchor.hasSuffix("/.git") ? (anchor as NSString).deletingLastPathComponent : anchor
                guard isDir(work + "/.git") else { continue }
                action = .gitPrune(repo: work, expire: "\(Int(ctx.directive.quietHours)).hours.ago")
            case "empty": action = .empty(dir: anchor)
            default: action = .remove(paths: paths)
            }
            var bytes: Int64 = 0, newest = Date.distantPast, newestPath = ""
            if case .gitPrune = action {
                bytes = 0 // measured by git; leave unknown rather than guess
            } else {
                for p in paths { let i = measure(p); bytes += i.bytes; if i.newest > newest { newest = i.newest; newestPath = i.newestPath } }
            }
            let tier: Tier = f.tier == "regenerable" ? .regenerable : f.tier == "orphan" ? .orphan : .judgment
            var c = Candidate(rule: "engine", title: f.title, path: paths.count == 1 ? anchor : (anchor as NSString).deletingLastPathComponent,
                              bytes: bytes, tier: tier, agent: ctx.footprint.agentFor(anchor) ?? .unknown,
                              why: f.evidence.prefix(2).joined(separator: " · "),
                              action: action, newest: newest == .distantPast ? nil : newest, newestPath: newestPath)
            guard let attributed = Guard.agent(anchor, ctx) else { continue }   // out of scope: drop silently
            var proofs = [attributed, Proof(true, who, f.rationale)]
            for p in paths {
                if case .gitPrune = action { proofs += [Guard.noWriter(repo: p, ctx), Guard.unprotected(p, ctx)]; break }
                let i = measure(p)
                proofs += Guard.standard(p, i, ctx, git: isDir(p))
                if let w = Guard.writable(i, allowed: false) { proofs.append(w); c.needsForce = true }
            }
            // collapse duplicate checks across several paths: keep failures, one pass per check
            var seen = Set<String>()
            c.proofs = proofs.filter { !$0.ok || seen.insert($0.check).inserted }
            if case .gitPrune = action, bytes == 0 { c.why = "engine-measured: " + c.why }
            if c.cleared { ready.append(c) } else { held.append(c) }
        }

        // Leads the engine didn't mention stay as the rules found them.
        for c in r.candidates where !used.contains(c.id) { ready.append(c) }

        // de-dup by touched paths
        var seenPaths = Set<String>()
        ready = ready.sorted { $0.bytes > $1.bytes }.filter { c in
            let key = c.action.touched.sorted().joined(separator: "|")
            return seenPaths.insert(key).inserted
        }
        r.candidates = ready.sorted { ($0.tier, -$0.bytes) < ($1.tier, -$1.bytes) }
        r.heldBack = held
        r.advisories += rev.leaks.map { Advisory(title: $0.title, detail: "", fix: $0.fix, bytes: 0, agent: .unknown) }
        r.review = rev
        LastScan.save(r.candidates + r.heldBack)
    }
}
