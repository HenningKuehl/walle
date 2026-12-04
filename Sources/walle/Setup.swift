import Foundation
import WalleCore

// First run: find the agents, ask before using one, set up the patrol.
// Interactive in a terminal; flag-driven for agents:
//   walle setup --yes --analyst claude|codex|off [--protect PATH] [--no-menubar]

func agentVersion(_ exe: String) -> String {
    let v = run(exe, ["--version"], timeout: 10).trimmingCharacters(in: .whitespacesAndNewlines)
    return v.split(separator: "\n").first.map { String($0.split(separator: " ").first(where: { $0.first?.isNumber == true }) ?? Substring(v)) } ?? ""
}

func appPath() -> String? {
    let candidates = [expand("~/Applications/walle.app"), "/Applications/walle.app"]
    return candidates.first(where: exists)
}

/// Starts the menu bar app now and at every login. Returns whether it's running.
@discardableResult
func enableMenuBar(_ app: String) -> Bool {
    let plist = expand("~/Library/LaunchAgents/ai.walle.bar.plist")
    try? FileManager.default.createDirectory(atPath: expand("~/Library/LaunchAgents"), withIntermediateDirectories: true)
    let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
      <key>Label</key><string>ai.walle.bar</string>
      <key>ProgramArguments</key><array><string>\(app)/Contents/MacOS/WalleBar</string></array>
      <key>RunAtLoad</key><true/>
      <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
      <key>ProcessType</key><string>Interactive</string>
    </dict></plist>
    """
    try? xml.write(toFile: plist, atomically: true, encoding: .utf8)
    let svc = "gui/\(getuid())/ai.walle.bar"
    func loaded() -> Bool { !run("/bin/launchctl", ["print", svc], timeout: 5).isEmpty }
    run("/bin/launchctl", ["bootout", svc])
    // bootout finishes in the background; bootstrap fails silently until it has.
    for _ in 0..<20 where !loaded() {
        run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", plist])
        if loaded() { break }
        usleep(250_000)
    }
    func up() -> Bool { !run("/usr/bin/pgrep", ["-x", "WalleBar"], timeout: 5).isEmpty }
    if !up() { run("/bin/launchctl", ["kickstart", svc]); usleep(800_000) }
    if !up() { run("/usr/bin/open", [app]); usleep(1_500_000) }   // last resort: just open it
    return up()
}

func cmdSetup(_ a: Args) {
    var d = Directive.load()
    let interactive = T.tty && !a.has("--yes", "-y") && !a.json

    if interactive {
        print()
        print(Art.beside(Art.big(.happy), [T.bold("hi, I'm walle."), T.dim("I clean up after your coding agents.")], width: 14, top: 2))
        print()
    }

    let sp = Spinner()
    if interactive { sp.start("looking for your agents") }
    var probe = d; probe.roots = []
    let fp = Footprints.discover(scratchDays: 0, directive: probe)
    sp.stop()
    let found = [Agent.claude, .codex].filter { fp.installed[$0] != nil }
    func name(_ a: Agent) -> String { a == .claude ? "Claude Code" : "Codex" }
    func sessions(_ a: Agent) -> Int { fp.workspaces.filter { $0.agents.contains(a) }.reduce(0) { $0 + $1.sessions } }

    if interactive {
        if found.isEmpty { print("  " + T.yellow("no Claude Code or Codex found") + T.dim(" · rules only")) }
        for ag in found { print("  " + T.green("✓ ") + pad(name(ag), 13) + T.dim("\(sessions(ag)) sessions")) }
    }

    // analyst
    if let v = a.opts["--analyst"] {
        guard ["auto", "claude", "codex", "off"].contains(v) else { fail("--analyst claude|codex|auto|off") }
        d.analyst = v
    } else if interactive && !found.isEmpty {
        var opts = found.map { (name($0), $0 == found[0] ? "recommended" : "") }
        opts.append(("Built-in rules", "no agent"))
        let i = choose("Who runs the analysis?", opts, selected: 0)
        d.analyst = i < found.count ? found[i].rawValue : "off"
        if d.analyst != "off" { print(T.dim("    headless · read-only · uses your \(name(found[i])) account")) }
    } else if !interactive {
        d.analyst = "off"   // no explicit consent, nothing leaves the machine
    }

    if let p = a.opts["--protect"] {
        for one in p.split(separator: ",") { d.protect.append(tilde((expand(String(one).trimmingCharacters(in: .whitespaces)) as NSString).standardizingPath)) }
    }

    d.onboarded = true
    do { try d.save() } catch { fail("couldn't save \(Directive.file): \(error)") }

    // patrol
    var patrol = "off"
    let wantBar: Bool
    if a.has("--no-menubar") { wantBar = false }
    else if interactive { wantBar = choose("Menu bar + background patrol?", [("Yes", "checks every 10 min, pings you when there's something worth cleaning"), ("No", "")]) == 0 }
    else { wantBar = a.has("--menubar") }
    if wantBar {
        if let app = appPath() {
            if enableMenuBar(app) {
                patrol = "menu bar"
                if interactive {
                    print("  " + T.green("✓ ") + "walle is in your menu bar, top right." + T.dim(" On a crowded menu bar it can hide behind the notch."))
                    print(T.dim("    macOS will ask once if walle can see folders like Desktop and Documents, where your agents work."))
                }
            } else {
                cmdInstall(Args(["install"])); patrol = "background"
                if interactive { print("  " + T.yellow("menu bar app didn't start") + T.dim(" · patrolling in the background instead. try: open ~/Applications/walle.app")) }
            }
        }
        else { cmdInstall(Args(["install"])); patrol = "background" }
    }

    Ledger.sample()
    if a.json {
        struct S: Encodable { let analyst: String; let protect: [String]; let patrol: String; let agents: [String] }
        emit(S(analyst: d.analyst, protect: d.protect, patrol: patrol, agents: found.map(\.rawValue))); return
    }
    if interactive {
        if choose("Scan now?", [("Yes", ""), ("Later", "")]) == 0 { cmdScan(Args(["scan"])) }
        else { print(T.dim("\n  ready when you are: walle scan\n")) }
    } else {
        print("walle is set up: analyst \(d.analyst), patrol \(patrol)")
    }
}

/// Commands that need setup first. Agents (no TTY / --json) get a clear message instead of a prompt.
func requireSetup(_ a: Args) {
    let exempt: Set<String> = ["setup", "help", "version", "--version", "statusline", "watch", "install", "uninstall"]
    guard !exempt.contains(a.cmd), !Directive.load().onboarded,
          ProcessInfo.processInfo.environment["WALLE_ENGINE"] == nil else { return }
    if T.tty && !a.json {
        cmdSetup(Args(["setup"]))
        exit(0)
    }
    FileHandle.standardError.write("""
    walle isn't set up yet. Ask the user which engine runs the analysis: their Claude Code,
    Codex, or built-in rules (claude | codex | off), then run:
      walle setup --yes --analyst <claude|codex|off> [--protect PATH,PATH] [--menubar]

    """.data(using: .utf8)!)
    exit(2)
}
