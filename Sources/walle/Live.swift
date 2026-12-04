import Foundation
import WalleCore

/// Terminal state to restore on ctrl-c.
nonisolated(unsafe) var savedTermios: termios?

/// `walle live`: stays open, shows disk changes as they happen, sweeps every 10 minutes.
/// Keys: c clean what's ready · s sweep now · q quit.
func cmdLive(_ a: Args, sweepNow: Bool = true) {
    guard T.tty else { fail("walle live needs a terminal. for background patrol: walle install") }
    let dir = Directive.load()
    let every: TimeInterval = 600
    let start = DiskStatus.current().free
    var last = start
    var lastMinute = (Date(), start)
    var nextSweep = sweepNow ? Date() : Date().addingTimeInterval(every)
    var ready: [Candidate] = LastScan.load().filter { $0.cleared && $0.tier != .judgment && !$0.needsForce }
    var sweeping = false
    let q = DispatchQueue(label: "walle.live")
    let lock = NSLock()

    let stamp = { () -> String in
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return T.dim(f.string(from: Date()))
    }
    let sp = Spinner()
    print()
    print("  " + T.bold("watching") + T.dim("  ·  ") + "c" + T.dim(" clean ready  ") + "s" + T.dim(" sweep now  ") + "q" + T.dim(" quit"))
    print()

    // raw, non-blocking keys
    var old = termios(); tcgetattr(STDIN_FILENO, &old); savedTermios = old
    var raw = old; raw.c_lflag &= ~tcflag_t(ICANON | ECHO)
    withUnsafeMutableBytes(of: &raw.c_cc) { $0[Int(VMIN)] = 0; $0[Int(VTIME)] = 0 }
    tcsetattr(STDIN_FILENO, TCSANOW, &raw)
    defer { tcsetattr(STDIN_FILENO, TCSANOW, &old); savedTermios = nil }

    sp.start("")
    func status() {
        let now = DiskStatus.current().free
        let delta = now - start
        let sign = delta >= 0 ? "+" : "−"
        let readyB = ready.reduce(Int64(0)) { $0 + $1.bytes }
        var s = T.bold(fmtBytes(now)) + T.dim(" free · \(sign)\(fmtBytes(abs(delta))) since start")
        if readyB > 0 { s += T.dim(" · ") + T.green(fmtBytes(readyB) + " ready") }
        if sweeping { s += T.dim(" · sweeping…") }
        else {
            let left = max(0, Int(nextSweep.timeIntervalSinceNow))
            s += T.dim(String(format: " · next sweep %d:%02d", left / 60, left % 60))
        }
        sp.update(s)
    }

    func sweep() {
        sweeping = true
        q.async {
            let purged = Holding.purge(directive: dir)
            let r = Scanner.scan(deep: false, directive: dir, review: false)
            var lines: [String] = []
            if purged > 0 { lines.append(T.green("▣ ") + "emptied holding bay " + T.dim("· ") + T.bold(fmtBytes(purged))) }
            let left = r.candidates.filter { $0.tier != .judgment && !$0.needsForce }
            let newB = left.reduce(Int64(0)) { $0 + $1.bytes }
            lines.append(T.dim("swept · ") + (newB > 0 ? T.green(fmtBytes(newB) + " ready") + T.dim(" · press c") : T.dim("nothing new")))
            lock.lock()
            ready = left
            sweeping = false
            nextSweep = Date().addingTimeInterval(every)
            lock.unlock()
            for l in lines { sp.event("  " + stamp() + "  " + l) }
        }
    }

    func compactReady() {
        lock.lock(); let items = ready; lock.unlock()
        guard !items.isEmpty, !sweeping else { sp.event("  " + stamp() + "  " + T.dim(sweeping ? "sweeping, one sec" : "nothing ready")); return }
        sweeping = true
        q.async {
            let open = OpenFiles()
            for c in items {
                Ledger.append(Event(.approved, rule: c.rule, path: c.path, bytes: c.bytes, agent: c.agent))
                let o = Compactor.run(c, hold: false, directive: dir, open: open)
                let amt = o.ok ? T.bold(fmtBytes(o.held ? c.bytes : o.freed)) + (o.held ? T.dim(" held") : "") : T.red("skipped") + T.dim(" " + short(o.note, 40))
                sp.event("  " + stamp() + "  " + (o.ok ? T.green("▣ ") : T.red("✗ ")) + short(c.title, T.width - 34) + T.dim(" · ") + amt)
            }
            lock.lock(); ready = []; sweeping = false; lock.unlock()
        }
    }

    while true {
        var b: UInt8 = 0
        if read(STDIN_FILENO, &b, 1) == 1 {
            switch b {
            case 113, 81: sp.stop(); print("  " + T.dim("stopped watching.") + "\n"); return   // q
            case 99, 67: compactReady()                                                     // c
            case 115, 83: if !sweeping { nextSweep = Date() }                               // s
            default: break
            }
        }
        if !sweeping && Date() >= nextSweep { sweep() }
        // Big moves get a line of their own.
        let now = DiskStatus.current().free
        if Date().timeIntervalSince(lastMinute.0) >= 60 {
            let d = now - lastMinute.1
            if abs(d) >= 500_000_000 {
                let txt = d < 0 ? T.yellow("⇣ ") + "disk " + T.bold("−" + fmtBytes(-d)) + T.dim(" in the last minute")
                                : T.green("⇡ ") + "disk " + T.bold("+" + fmtBytes(d)) + T.dim(" in the last minute")
                sp.event("  " + stamp() + "  " + txt)
            }
            lastMinute = (Date(), now)
        }
        last = now
        status()
        usleep(200_000)
    }
    _ = last
}
