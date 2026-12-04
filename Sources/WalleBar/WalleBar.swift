import AppKit
import SwiftUI
import UserNotifications
import WalleCore

// walle in the menu bar: the robot and how much is free. Click for what's ready to clean and why.
// Patrols every 10 minutes. Never cleans on its own: it pings you when something is worth a look.

@MainActor
final class Patrol: ObservableObject {
    @Published var disk = DiskStatus.current()
    @Published var forecast: Forecast?
    @Published var result: ScanResult?
    @Published var scanning = false
    @Published var working: String?
    @Published var lastFreed: Int64?
    @Published var lastCheck: Date?
    @Published var directive = Directive.load()

    private var timer: Timer?
    private var lastDeep = Date.distantPast

    init() {
        refreshCheap()
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // light clock for the number in the menu bar
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshCheap() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.tick() }
    }

    var crisis: Bool {
        Double(disk.free) / 1e9 < directive.floorGB || (forecast?.hoursToFull ?? .infinity) < 12
    }

    func refreshCheap() {
        disk = DiskStatus.current()
        forecast = Forecast.compute(now: disk)
    }

    /// The 10-minute patrol: sample, scan, and ping if something is worth a look.
    func tick() {
        directive = Directive.load()
        Ledger.sample()
        PatrolState.mark("menu bar")
        let dir = directive
        let deep = Date().timeIntervalSince(lastDeep) > 86400
        scanning = true
        Task.detached(priority: .utility) {
            Holding.purge(directive: dir)   // leftovers from older versions
            // Rules only. Your agent runs only when you start it (walle scan / review, or asking it):
            // a background agent run costs tokens and pokes through your folders unannounced.
            let r = Scanner.scan(deep: deep, directive: dir, review: false)
            await MainActor.run {
                self.result = r
                self.scanning = false
                self.lastCheck = Date()
                if deep { self.lastDeep = Date() }
                self.refreshCheap()
                self.maybeNotify()
            }
        }
    }

    func rescan() {
        guard !scanning else { return }
        scanning = true
        let dir = Directive.load()
        Task.detached(priority: .userInitiated) {
            let r = Scanner.scan(deep: false, directive: dir, review: false)
            await MainActor.run { self.result = r; self.scanning = false; self.lastCheck = Date(); self.refreshCheap() }
        }
    }

    func clean(_ c: Candidate) {
        guard working == nil else { return }
        working = c.title
        let dir = Directive.load()
        Task.detached(priority: .userInitiated) {
            Ledger.append(Event(.approved, rule: c.rule, path: c.path, bytes: c.bytes, agent: c.agent))
            let o = Compactor.run(c, hold: false, directive: dir, open: OpenFiles())
            await MainActor.run {
                self.working = nil
                if o.ok { self.lastFreed = o.freed }
                self.result?.candidates.removeAll { $0.id == c.id }
                self.refreshCheap()
            }
        }
    }

    func skip(_ c: Candidate) {
        Ledger.append(Event(.declined, rule: c.rule, path: c.path, bytes: c.bytes, agent: c.agent))
        result?.candidates.removeAll { $0.id == c.id }
        LastScan.drop([c.id])
    }

    /// Until the first patrol finishes, show what the last scan found.
    private let cached = LastScan.load()
    var ready: [Candidate] { (result?.candidates ?? cached).filter { $0.cleared && !$0.needsForce }.sorted { $0.bytes > $1.bytes } }
    var readyBytes: Int64 { ready.reduce(0) { $0 + $1.bytes } }

    func maybeNotify() {
        let safe = ready.filter { $0.tier != .judgment }
        guard let m = Nudge.check(disk: disk, forecast: forecast, ready: safe, directive: directive) else { return }
        Nudge.sent(ready: safe.reduce(0) { $0 + $1.bytes })
        let content = UNMutableNotificationContent()
        content.title = "walle · " + m.title
        content.body = m.body
        content.categoryIdentifier = "WALLE_READY"
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

// MARK: - notifications with buttons

final class NoteDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    weak var patrol: Patrol?

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let action = r.actionIdentifier
        await MainActor.run {
            _ = self.patrol
            switch action {
            case "ASK": openTerminal(askCommand())
            default: openTerminal("walle review")   // REVIEW, or a click on the banner
            }
        }
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    static func register() {
        let review = UNNotificationAction(identifier: "REVIEW", title: "Review", options: [.foreground])
        let ask = UNNotificationAction(identifier: "ASK", title: "Ask \(engineName())", options: [.foreground])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: "WALLE_READY", actions: [review, ask], intentIdentifiers: []),
        ])
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
}

/// The user's own agent, the one walle uses for analysis.
func engineName() -> String { Directive.load().analyst == "codex" ? "Codex" : "Claude" }

func askCommand() -> String {
    let q = "Use walle to show me what is ready to clean, one item at a time, with the rationale, and clean only what I approve."
    return (Directive.load().analyst == "codex" ? "codex" : "claude") + " '" + q + "'"
}

func openTerminal(_ cmd: String) {
    let esc = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    let src = "tell application \"Terminal\" to activate\ntell application \"Terminal\" to do script \"\(esc)\""
    NSAppleScript(source: src)?.executeAndReturnError(nil)
}

// MARK: - views

let rust = Color(red: 0.80, green: 0.45, blue: 0.16)
let sand = Color(red: 0.84, green: 0.72, blue: 0.53)

struct Face: View {
    let face: Mascot.Face
    var px: CGFloat = 5
    var body: some View {
        let grid = Mascot.pixels(face, theme: Directive.load().theme)
        Canvas { ctx, _ in
            for (y, row) in grid.enumerated() {
                for (x, c) in row.enumerated() {
                    guard let c else { continue }
                    ctx.fill(Path(CGRect(x: CGFloat(x) * px, y: CGFloat(y) * px, width: px, height: px)),
                             with: .color(Color(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)))
                }
            }
        }
        .frame(width: CGFloat(grid[0].count) * px, height: CGFloat(grid.count) * px)
    }
}

/// The robot as a one-color menu bar icon: lid frame, eyes, body; the visor and belly light are see-through.
func menuIcon() -> NSImage {
    let grid = Mascot.grid
    let px: CGFloat = 2
    let size = NSSize(width: CGFloat(grid[0].count) * px, height: CGFloat(grid.count) * px)
    let img = NSImage(size: size, flipped: true) { _ in
        NSColor.black.setFill()
        for (y, row) in grid.enumerated() {
            for (x, ch) in row.enumerated() where ch != "." && ch != "V" && ch != "Y" {
                NSRect(x: CGFloat(x) * px, y: CGFloat(y) * px, width: px, height: px).fill()
            }
        }
        return true
    }
    img.isTemplate = true
    return img
}

func plainTier(_ t: Tier) -> (String, Color) {
    switch t {
    case .lossless: return ("nothing lost", .green)
    case .regenerable: return ("rebuilds itself", .mint)
    case .orphan: return ("nothing uses it", sand)
    case .judgment: return ("your call", .orange)
    }
}

struct Row: View {
    let c: Candidate
    let busy: Bool
    let clean: () -> Void
    let skip: () -> Void
    @State private var armed = false
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(c.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    let (t, col) = plainTier(c.tier)
                    Text(t).font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(col.opacity(0.18), in: Capsule()).foregroundStyle(col)
                }
                Text(c.why).font(.system(size: 10)).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(tilde(c.path) + " · " + c.agent.label).font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 4) {
                Button {
                    if armed { armed = false; clean() } else {
                        armed = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { armed = false }
                    }
                } label: {
                    Text(armed ? "Sure?" : "Clean \(fmtBytes(c.bytes))")
                        .font(.system(size: 11, weight: .semibold)).frame(minWidth: 84)
                }
                .buttonStyle(.borderedProminent).tint(armed ? .red : rust).disabled(busy)
                Button("Skip", action: skip).buttonStyle(.link).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}

struct Panel: View {
    @ObservedObject var p: Patrol

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                Face(face: Mascot.face(free: p.disk.free, total: p.disk.total, floorGB: p.directive.floorGB))
                VStack(alignment: .leading, spacing: 5) {
                    Text(headline).font(.system(size: 18, weight: .semibold, design: .rounded))
                    ProgressView(value: p.disk.fraction).tint(diskColor)
                    Text(diskLine).font(.system(size: 11)).foregroundStyle(p.crisis ? Color.red : .secondary)
                }
            }
            HStack(spacing: 6) {
                Circle().fill(.green).frame(width: 6, height: 6)
                Text(patrolLine).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                if p.scanning || p.working != nil {
                    ProgressView().controlSize(.mini)
                    Text(p.working.map { "cleaning \($0)…" } ?? "checking…").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Button("Check now") { p.rescan() }.buttonStyle(.link).font(.system(size: 11))
                }
            }

            Divider()
            if p.ready.isEmpty {
                Text(p.result == nil ? "First check is running…" : "Nothing to clean right now.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(p.ready.prefix(4)) { c in
                        Row(c: c, busy: p.working != nil, clean: { p.clean(c) }, skip: { p.skip(c) })
                        Divider().opacity(0.4)
                    }
                }
                if p.ready.count > 4 {
                    Text("\(p.ready.count - 4) more in Review").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Button { openTerminal("walle review") } label: {
                        Text("Review").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(rust).controlSize(.large)
                    Button { openTerminal(askCommand()) } label: {
                        Text("Ask \(engineName())").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(.accentColor).controlSize(.large)
                }
            }
            if let f = p.lastFreed {
                Text("Just freed \(fmtBytes(f)).").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let adv = p.result?.advisories.first {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Why your disk keeps filling up").font(.system(size: 13, weight: .semibold))
                    Text(adv.title).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                    if !adv.detail.isEmpty {
                        Text(adv.detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Fix: " + adv.fix).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            HStack {
                Button("What's using space?") { openTerminal("walle top") }.buttonStyle(.link)
                Button("Your notes") {
                    if !exists(Prefs.contextFile) { Prefs.addNote("(write anything walle should know: what to keep, what your projects are)") }
                    NSWorkspace.shared.open(URL(fileURLWithPath: Prefs.contextFile))
                }.buttonStyle(.link).help("Tell walle what to keep. Your agent re-checks everything against it.")
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.link)
            }
            .font(.system(size: 11))
        }
        .padding(16)
        .frame(width: 400)
    }

    var headline: String {
        p.ready.isEmpty ? "Nothing to clean" : "\(fmtBytes(p.readyBytes)) can be cleaned"
    }

    var diskColor: Color { p.crisis ? .red : p.disk.fraction > 0.85 ? .orange : .green }

    var diskLine: String {
        var s = "\(fmtBytes(p.disk.free)) free of \(fmtBytes(p.disk.total))"
        if let f = p.forecast, let h = f.hoursToFull, f.bytesPerHour > 50e6 {
            s += " · full in ~" + (h < 48 ? "\(Int(h))h" : "\(Int(h / 24))d")
        } else if p.crisis {
            s += " · running low"
        }
        return s
    }

    var patrolLine: String {
        let ago = p.lastCheck.map { max(0, Int(Date().timeIntervalSince($0) / 60)) }
        return "Checks every 10 min" + (ago.map { $0 == 0 ? " · just now" : " · \($0)m ago" } ?? "")
    }
}

@main
struct WalleBarApp: App {
    @StateObject private var patrol = Patrol()
    private let delegate = NoteDelegate()

    init() {
        NSApplication.shared.setActivationPolicy(.accessory)
        UNUserNotificationCenter.current().delegate = delegate
        NoteDelegate.register()
    }

    var body: some Scene {
        MenuBarExtra {
            Panel(p: patrol).onAppear { delegate.patrol = patrol }
        } label: {
            // Narrow on purpose: a crowded menu bar hides wide items behind the notch.
            HStack(spacing: 4) {
                Image(nsImage: menuIcon())
                // What can be cleaned right now; just the robot when there's nothing.
                if patrol.readyBytes >= 1_000_000_000 {
                    Text(String(format: "%.0f GB", Double(patrol.readyBytes) / 1e9))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}
