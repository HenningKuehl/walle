import Foundation
import simd
import WalleCore

/// walle's room, simulated and drawn in text every frame. Moonlight comes through the window
/// and pools on the floor; a lamp hangs over the middle; two pipes drip whatever your agents
/// write; the pile of compacted cubes is what's ready to clean.
final class Room {
    private(set) var cols: Int, rows: Int
    let buf: CellBuffer
    private(set) var cam = Camera()
    let bot = Bot()
    private(set) var t: Float = 0
    private var rng = RNG(UInt64(Date().timeIntervalSince1970))

    // live data, set by cozy
    var ready: Int64 = 0 { didSet { if pileFor(ready) != cubes.count { buildPile() } } }
    var free: Int64 = 0
    var rate: Double = 0
    var written: [Agent: Int64] = [:]
    var ticker: [String] = []
    var scanning = false
    var night = true
    var agentsQuiet = false
    var theme = "standard"

    // world
    static let wallZ: Float = -2.2
    static let win = (x0: Float(-2.55), x1: Float(-0.95), y0: Float(1.15), y1: Float(2.45))
    static let moonDir = norm(V3(0.55, -0.62, 1.0))       // light travels into the room
    static let lamp = V3(0.35, 2.45, -1.05)
    static let pileAt = V3(1.65, 0, -0.55)
    static let pipes: [(Agent, V3)] = [(.claude, V3(1.3, 2.25, -0.6)), (.codex, V3(2.0, 2.25, -0.6))]
    static let claudeTint = rgb(222, 120, 80), codexTint = rgb(120, 170, 255)

    struct Cube { var p: V3; var yaw: Float; var col: V3; var s: Float }
    private var cubes: [Cube] = []
    struct Drop { var p: V3; var v: V3; var col: V3; var size: Float; var spin: Float }
    private var drops: [Drop] = []
    private var lastDrop: Float = -1
    struct Mote { var p: V3; var ph: Float; var sp: Float }
    private var motes: [Mote] = []
    struct Puff { var p: V3; var v: V3; var life: Float; var g: UInt32; var col: V3 }
    private var puffs: [Puff] = []
    private var stars: [(Float, Float, Float)] = []

    // brain
    private var plan: [Bot.Act] = []
    private var nextThink: Float = 2
    private var bubble = "", bubbleLeft: Float = 0

    // output
    private(set) var glyphs: [UInt32] = []
    private(set) var fg: [V3] = []
    private(set) var bg: [V3] = []
    private var glowA: [V3] = [], glowB: [V3] = []

    init(cols: Int, rows: Int) {
        self.cols = max(cols, 40); self.rows = max(rows, 16)
        buf = CellBuffer(cols: self.cols, rows: self.rows)
        let n = self.cols * self.rows
        glyphs = .init(repeating: 32, count: n); fg = .init(repeating: .zero, count: n); bg = .init(repeating: .zero, count: n)
        glowA = .init(repeating: .zero, count: n); glowB = glowA
        fit()
        for _ in 0..<70 {
            motes.append(Mote(p: V3(rng.range(-3.2, 3.2), rng.range(0.1, 2.8), rng.range(-2.0, 2.2)), ph: rng.range(0, TAU), sp: rng.range(0.5, 1.6)))
        }
        for _ in 0..<26 { stars.append((rng.uni(), rng.uni(), rng.range(0, TAU))) }
        say("hi. I'll keep an eye on things.", 5)
    }

    /// Frame the room for this grid: wide terminals see more floor to the sides.
    private func fit() {
        cam.aspect = 2.05
        cam.pos = V3(0, 1.2, 5.0)
        cam.cx = Float(cols) / 2; cam.cy = Float(rows) * 0.5
        let wantHalfW: Float = 3.1, wantHalfH: Float = 1.2
        let d = cam.pos.z
        let fx = Float(cols) / 2 / (wantHalfW / d) / cam.aspect
        let fy = Float(rows) / 2 / (wantHalfH / d)
        cam.focal = min(fx, fy)
        cam.look(at: Room.focus)
    }

    static let focus = V3(0.15, 0.85, 0)

    func say(_ s: String, _ secs: Float = 4) { bubble = s; bubbleLeft = secs }

    // MARK: data in

    /// An agent wrote a file: it drips out of that agent's pipe.
    func spawn(_ agent: Agent, bytes: Int64) {
        guard drops.count < 14, t - lastDrop > 0.12 else { return }
        lastDrop = t
        let pipe = Room.pipes.first { $0.0 == agent }?.1 ?? Room.pipes[Int(rng.uni() * 2)].1
        let tint = agent == .claude ? Room.claudeTint : agent == .codex ? Room.codexTint : rgb(170, 170, 170)
        let size: Float = bytes > 100_000_000 ? 0.1 : bytes > 2_000_000 ? 0.03 : 0.0
        drops.append(Drop(p: pipe + V3(rng.range(-0.03, 0.03), -0.05, rng.range(-0.03, 0.03)),
                          v: V3(rng.range(-0.08, 0.08), -0.2, 0), col: tint, size: size, spin: rng.range(-3, 3)))
    }

    private func pileFor(_ b: Int64) -> Int {
        let gb = Double(b) / 1e9
        return gb < 0.05 ? 0 : min(30, max(1, Int((log2(gb + 1) * 5.5).rounded())))
    }

    private func buildPile() {
        var r = RNG(42)
        let n = pileFor(ready)
        cubes = []
        let s: Float = 0.27
        var layer = 0, placed = 0
        while placed < n {
            let side = max(1, 4 - layer)
            if layer > 3 { break }
            for i in 0..<side * side where placed < n {
                let gx = Float(i % side) - Float(side - 1) / 2, gz = Float(i / side) - Float(side - 1) / 2
                let p = Room.pileAt + V3(gx * s * 1.05 + r.range(-0.03, 0.03), s / 2 + Float(layer) * s * 0.95, gz * s * 1.05 + r.range(-0.03, 0.03))
                let pick = r.uni()
                let col = pick < 0.4 ? Room.claudeTint * 0.75 : pick < 0.75 ? Room.codexTint * 0.7 : rgb(150, 150, 140)
                cubes.append(Cube(p: p, yaw: r.range(-0.35, 0.35), col: col, s: s * r.range(0.85, 1.0)))
                placed += 1
            }
            layer += 1
        }
    }

    private var pileTop: Float { (cubes.map(\.p.y).max() ?? 0) + 0.12 }

    // MARK: simulation

    func step(_ dt: Float) {
        t += dt
        think()
        bot.update(dt)
        bubbleLeft -= dt

        for i in drops.indices.reversed() {
            drops[i].v.y -= 2.2 * dt
            drops[i].p += drops[i].v * dt
            let landY = simd_distance(V3(drops[i].p.x, 0, drops[i].p.z), Room.pileAt) < 0.5 ? pileTop : 0
            if drops[i].p.y <= landY {
                for _ in 0..<3 {
                    puffs.append(Puff(p: drops[i].p, v: V3(rng.range(-0.4, 0.4), rng.range(0.2, 0.6), rng.range(-0.2, 0.2)),
                                      life: 0.6, g: UInt32(gl(".")), col: drops[i].col * 0.8))
                }
                drops.remove(at: i)
            }
        }
        for i in motes.indices {
            motes[i].p.x += (0.04 + 0.03 * sin(t * 0.2 + motes[i].ph)) * dt
            motes[i].p.y += 0.02 * sin(t * 0.3 + motes[i].ph * 2) * dt - 0.006 * dt
            if motes[i].p.x > 3.3 { motes[i].p.x = -3.3 }
            if motes[i].p.y < 0.05 { motes[i].p.y = 2.8 }
        }
        for i in puffs.indices.reversed() {
            puffs[i].life -= dt
            puffs[i].p += puffs[i].v * dt
            puffs[i].v.y -= 0.4 * dt
            if puffs[i].life <= 0 { puffs.remove(at: i) }
        }
        // what the robot is up to leaves traces
        if bot.reading, Int(t * 10) % 14 == 0, rng.uni() < 0.3 {
            puffs.append(Puff(p: bot.headTop + V3(0.3, -0.1, 0.2), v: V3(0.15, 0.25, 0), life: 2.5, g: 0x266A, col: rgb(200, 170, 230)))
        }
        if bot.napping, rng.uni() < dt * 0.8 {
            puffs.append(Puff(p: bot.headTop + V3(0.25, 0, 0), v: V3(0.12, 0.2, 0), life: 3, g: UInt32(gl("z")), col: rgb(150, 160, 190)))
        }
        if bot.act == .sweep, rng.uni() < dt * 8 {
            let f = bot.pos + V3(sin(bot.yaw), 0, cos(bot.yaw)) * 0.75
            puffs.append(Puff(p: f + V3(rng.range(-0.2, 0.2), 0.02, 0), v: V3(rng.range(-0.3, 0.3), rng.range(0.1, 0.4), 0), life: 0.9,
                              g: UInt32(gl(rng.uni() < 0.5 ? "." : "'")), col: rgb(200, 180, 140)))
        }
        if puffs.count > 120 { puffs.removeFirst(puffs.count - 120) }
        bot.lookAt = drops.last?.p
    }

    private func think() {
        guard t > nextThink else { return }
        if case .walk = bot.act { return }       // let it arrive
        if !plan.isEmpty { bot.act = plan.removeFirst(); nextThink = t + duration(bot.act); return }
        let r = rng.uni()
        if agentsQuiet {
            if bot.act != .nap { plan = [.walk(V3(-1.6, 0, 0.9)), .nap]; say("agents are quiet. nap time.", 3) }
            nextThink = t + 20
            return
        }
        let gb = Double(ready) / 1e9
        if gb > 2, r < 0.3 {
            plan = [.walk(Room.pileAt + V3(-0.55, 0, 0.75)), .sweep]
            say("\(fmtBytes(ready)) in the pile. on it.", 4)
        } else if r < 0.55 {
            plan = [.walk(V3(rng.range(-2.4, 1.0), 0, rng.range(-1.2, 1.4)))]
        } else if r < 0.75 {
            plan = [.walk(V3(rng.range(-2.0, -0.6), 0, rng.range(0.4, 1.2))), .read]
            say(["good chapter.", "shh, reading.", "chapter 9: the git pack that never was."].randomElement()!, 3)
        } else if r < 0.88 {
            plan = [.scan]
            say(rate > 5_000_000 ? "busy agents: \(fmtBytes(Int64(rate)))/s" : "scanning. all quiet.", 3)
        } else {
            plan = [.idle]
        }
        bot.scanTarget = Room.pileAt + V3(0, 0.3, 0)
        bot.act = plan.removeFirst()
        nextThink = t + duration(bot.act)
    }

    private func duration(_ a: Bot.Act) -> Float {
        switch a { case .walk: return 0.5; case .sweep: return 8; case .read: return 14; case .scan: return 5; case .nap: return 30; case .idle: return 6 }
    }

    /// Make the robot do something now (snapshots, tests).
    func force(_ name: String) {
        bot.scanTarget = Room.pileAt + V3(0, 0.3, 0)
        switch name {
        case "read": bot.act = .read
        case "sweep": bot.pos = Room.pileAt + V3(-0.55, 0, 0.75); bot.act = .sweep
        case "scan": bot.act = .scan
        case "nap": bot.act = .nap
        case "walk": bot.act = .walk(V3(1.0, 0, 1.0))
        default: bot.act = .idle
        }
        plan = []; nextThink = t + 30
    }

    func scanNow() { plan = [.scan]; nextThink = 0; bot.scanTarget = Room.pileAt + V3(0, 0.3, 0); say("having a look.", 2) }

    // MARK: light

    /// Does moonlight reach this point through the window (and past the robot)?
    @inline(__always) private func moonlit(_ p: V3) -> Float {
        let L = Room.moonDir
        let back = (p.z - Room.wallZ) / L.z
        guard back > 0 else { return 0 }
        let q = p - L * back
        let w = Room.win
        let inX = smooth(w.x0, w.x0 + 0.05, q.x) * smooth(w.x1, w.x1 - 0.05, q.x)
        let inY = smooth(w.y0, w.y0 + 0.05, q.y) * smooth(w.y1, w.y1 - 0.05, q.y)
        var lit = inX * inY
        // the window's cross bars
        if abs(q.x - (w.x0 + w.x1) / 2) < 0.035 || abs(q.y - (w.y0 + w.y1) / 2) < 0.035 { lit *= 0.25 }
        // the robot's shadow: does the path back to the window pass through it?
        if lit > 0 {
            let a = V3(p.x, 0, p.z), b = V3(q.x, 0, q.z), c = V3(bot.pos.x, 0, bot.pos.z)
            let ab = b - a
            let k = clamp01(simd_dot(c - a, ab) / max(simd_dot(ab, ab), 1e-6))
            let near = a + ab * k
            let h = p.y + (q.y - p.y) * k
            if simd_distance(near, c) < 0.36 && h < 1.2 { lit *= 0.15 }
        }
        return lit
    }

    static let key = norm(V3(-0.55, 0.35, 0.8))     // soft room light from above-left-front

    private func light(_ p: V3, _ n: V3) -> Float {
        var l: Float = 0.12
        l += 0.55 * max(0, simd_dot(n, Room.key))
        let toWin = norm(V3((Room.win.x0 + Room.win.x1) / 2, (Room.win.y0 + Room.win.y1) / 2, Room.wallZ) - p)
        l += 0.35 * max(0, simd_dot(n, toWin)) * (0.3 + 0.7 * moonlit(p))
        l += 0.3 * moonlit(p) * max(0, simd_dot(n, -Room.moonDir))
        let lp = Room.lamp - p, d = simd_length(lp)
        l += 0.5 * max(0, simd_dot(n, lp / d)) / (1 + d * d * 0.3)
        l += 0.1 * max(0, simd_dot(n, norm(cam.pos - p)))
        l *= 0.62 + 0.38 * smooth(0, 0.45, p.y)        // darker near the floor
        return min(l, 1)
    }

    // MARK: drawing

    func render() {
        cam.pos.x = 0.22 * sin(t * 0.05)
        cam.pos.y = 1.2 + 0.035 * sin(t * 0.041)
        cam.look(at: Room.focus)
        buf.clear()
        let lit = { [unowned self] (p: V3, n: V3) in self.light(p, n) }

        for c in cubes {
            let ax = V3(cos(c.yaw), 0, -sin(c.yaw)), az = V3(sin(c.yaw), 0, cos(c.yaw))
            drawBox(Box(c: c.p, h: V3(repeating: c.s / 2), ax: ax, ay: V3(0, 1, 0), az: az), buf, cam, color: c.col, oid: 100, light: lit)
        }
        bot.palette = Mascot.colors(agentsQuiet ? .sleepy : .happy, theme: theme)
        bot.draw(buf, cam, light: lit)
        drawPipes(lit)
        drawLamp()
        drawPlant(lit)
        drawWindow()
        drawParticles()
        resolve()
        glow()
        hud()
    }

    private func drawPipes(_ lit: @escaping (V3, V3) -> Float) {
        for (ag, m) in Room.pipes {
            let tint = ag == .claude ? Room.claudeTint : Room.codexTint
            drawBox(Box(c: m + V3(0, 1.2, 0), h: V3(0.055, 1.2, 0.055)), buf, cam, color: rgb(110, 112, 122), oid: 200, light: lit)
            drawBox(Box(c: m + V3(0, 0.04, 0), h: V3(0.085, 0.045, 0.085)), buf, cam, color: tint, oid: 201, light: lit)
        }
    }

    private func drawLamp() {
        let top = cam.project(Room.lamp + V3(0, 2, 0)), b = cam.project(Room.lamp + V3(0, 0.12, 0))
        buf.stroke(top, b, rgb(70, 70, 76))
        let shadeL = cam.project(Room.lamp + V3(-0.22, 0, 0)), shadeR = cam.project(Room.lamp + V3(0.22, 0, 0))
        let shadeT = cam.project(Room.lamp + V3(0, 0.14, 0))
        buf.stroke(shadeT, shadeL, rgb(160, 120, 70)); buf.stroke(shadeT, shadeR, rgb(160, 120, 70))
        buf.stroke(shadeL, shadeR, rgb(255, 200, 120), glyph: gl("_"))
        var bulb = cam.project(Room.lamp + V3(0, -0.04, 0)); bulb.z -= 0.05
        buf.plot(bulb, gl("o"), rgb(255, 225, 160), mat: Mat.glow)
    }

    private func drawPlant(_ lit: @escaping (V3, V3) -> Float) {
        let base = V3(-2.05, 0, 0.3)
        drawBox(Box(c: base + V3(0, 0.15, 0), h: V3(0.17, 0.15, 0.17)), buf, cam, color: rgb(170, 90, 60), oid: 300, light: lit)
        for k in 0..<7 {
            let a = Float(k) / 7 * TAU + 0.3
            let sway = 0.05 * sin(t * 0.7 + Float(k))
            let mid = base + V3(cos(a) * 0.18 + sway, 0.55, sin(a) * 0.12)
            let tip = base + V3(cos(a) * 0.38 + sway * 2, 0.75 + 0.1 * sin(Float(k) * 2.1), sin(a) * 0.25)
            let g = rgb(90, 160, 100) * (0.5 + 0.5 * moonlit(tip) + 0.2)
            buf.stroke(cam.project(base + V3(0, 0.3, 0)), cam.project(mid), g)
            buf.stroke(cam.project(mid), cam.project(tip), g * 1.1)
        }
    }

    private func drawWindow() {
        let w = Room.win, z = Room.wallZ + 0.01
        let frame = rgb(120, 110, 100) * 0.8
        let c = [V3(w.x0, w.y0, z), V3(w.x1, w.y0, z), V3(w.x1, w.y1, z), V3(w.x0, w.y1, z)].map { cam.project($0) }
        for k in 0..<4 { buf.stroke(c[k], c[(k + 1) % 4], frame) }
        let mx = (w.x0 + w.x1) / 2, my = (w.y0 + w.y1) / 2
        buf.stroke(cam.project(V3(mx, w.y0, z)), cam.project(V3(mx, w.y1, z)), frame)
        buf.stroke(cam.project(V3(w.x0, my, z)), cam.project(V3(w.x1, my, z)), frame)
        buf.stroke(cam.project(V3(w.x0 - 0.08, w.y0 - 0.03, z + 0.1)), cam.project(V3(w.x1 + 0.08, w.y0 - 0.03, z + 0.1)), frame * 1.2, glyph: gl("="))
        // the sky through the glass
        for (sx, sy, ph) in stars {
            let p = V3(w.x0 + 0.06 + sx * (w.x1 - w.x0 - 0.12), w.y0 + 0.08 + sy * (w.y1 - w.y0 - 0.16), z - 0.02)
            let tw = 0.5 + 0.5 * sin(t * 1.3 + ph)
            if night { buf.plot(cam.project(p), tw > 0.75 ? gl("*") : tw > 0.35 ? gl("+") : gl("."), rgb(170, 190, 255) * (0.3 + 0.6 * tw)) }
        }
        let moon = cam.project(V3(w.x0 + 0.42, w.y1 - 0.32, z - 0.02))
        if night {
            for dy in -1...1 { for dx in -2...2 where abs(dx) + abs(dy) * 2 <= 3 {
                buf.plot(V3(moon.x + Float(dx), moon.y + Float(dy), moon.z), abs(dx) + abs(dy) * 2 <= 1 ? gl("@") : gl("o"), rgb(255, 245, 210), mat: Mat.glow)
            } }
        } else {
            for k in 0..<3 {
                let cx = w.x0 + 0.2 + fmodf(t * 0.03 + Float(k) * 0.5, w.x1 - w.x0 - 0.3)
                buf.stroke(cam.project(V3(cx, w.y1 - 0.3 - Float(k) * 0.3, z - 0.02)), cam.project(V3(cx + 0.2, w.y1 - 0.3 - Float(k) * 0.3, z - 0.02)), rgb(235, 240, 250), glyph: gl("~"))
            }
        }
    }

    private func drawParticles() {
        for m in motes {
            let lit = moonlit(m.p)
            let p = cam.project(m.p)
            let tw = 0.5 + 0.5 * sin(t * m.sp + m.ph)
            let b = (0.12 + 0.88 * lit) * (0.4 + 0.6 * tw)
            if b < 0.18 { continue }
            buf.plot(p, b > 0.7 ? gl("*") : b > 0.4 ? gl("+") : gl("."), rgb(200, 215, 255) * b)
        }
        for d in drops {
            if d.size > 0.06 {
                let a = t * d.spin
                drawBox(Box(c: d.p, h: V3(repeating: d.size / 2), ax: V3(cos(a), 0, -sin(a)), ay: V3(0, 1, 0), az: V3(sin(a), 0, cos(a))),
                        buf, cam, color: d.col, oid: 400, light: { [unowned self] p, n in self.light(p, n) })
            } else {
                let p = cam.project(d.p)
                buf.plot(p, d.size > 0.02 ? gl("o") : gl("."), d.col)
                buf.plot(V3(p.x, p.y - 1, p.z + 0.01), gl("'"), d.col * 0.4)
            }
        }
        for f in puffs {
            let p = cam.project(f.p)
            if f.g < 128 { buf.plot(p, UInt8(f.g), f.col * clamp01(f.life * 1.5)) }
        }
    }

    /// What shows where nothing was drawn: the back wall, the floor, the air in the moonbeam.
    @inline(__always) private func background(_ c: Int, _ r: Int) -> (UInt8, V3) {
        let fc = Float(c) + 0.5, fr = Float(r) + 0.5
        // the air: walk the view ray and gather moonlight; it shows as slanted lanes of dust
        if (c + r) % 3 == 0 {
            if let end = cam.ground(fc, fr) ?? cam.wall(fc, fr, z: Room.wallZ) {
                var acc: Float = 0
                for k in 1...7 {
                    let p = mix(cam.pos, end, Float(k) / 8)
                    if p.z > Room.wallZ && p.y > 0 && p.y < 3 { acc += moonlit(p) }
                }
                if acc > 0.45 && night {
                    let shift = Int(t * 1.1)
                    if hash01(c + r, (r - shift) >> 2) < 0.55 {
                        return (gl("/"), rgb(110, 130, 190) * min(0.6, 0.16 + 0.13 * acc))
                    }
                }
            }
        }
        if let g = cam.ground(fc, fr), g.z > Room.wallZ, g.z < 9 {
            // floorboards running toward you, lit by the moon and the lamp
            let moon = moonlit(g)
            let ld = simd_distance(g, V3(Room.lamp.x, 0, Room.lamp.z))
            let lamp = 0.9 / (1 + ld * ld * 0.5)
            var b = 0.08 + 0.75 * moon * (night ? 1 : 0.7) + 0.5 * lamp
            b *= 0.75 + 0.5 * vnoise(g.x * 2.2, g.z * 6)
            // soft contact shadows under the robot and the pile
            let rb = simd_distance(V3(g.x, 0, g.z), V3(bot.pos.x, 0, bot.pos.z))
            let pb = simd_distance(V3(g.x, 0, g.z), Room.pileAt)
            b *= (0.35 + 0.65 * smooth(0.2, 0.55, rb)) * (0.4 + 0.6 * smooth(0.35, 0.75, pb))
            let seam = abs(fmodf(g.x + 10.2, 0.42) - 0.21) > 0.19
            let col = mix(rgb(120, 100, 85), rgb(180, 195, 240), moon * 0.7) * min(1, b)
            // texture only where light falls; the dark stays dark
            if b < 0.2 { return (c % 4 == 0 && r % 2 == 0 && hash01(c, r) < 0.35 ? gl(".") : 0, col * 0.7) }
            if seam && c & 1 == 0 { return (gl("|"), col * 0.7) }
            if c & 1 == 0 { return (b > 0.55 ? gl(":") : gl("."), col) }
            return (0, .zero)
        }
        if let w = cam.wall(fc, fr, z: Room.wallZ), w.y >= 0, w.y < 3.4 {
            // the back wall: dark plaster, warm where the lamp reaches
            let ld = simd_distance(w, Room.lamp)
            let lamp = 0.8 / (1 + ld * ld * 0.6)
            let b = 0.05 + lamp
            if w.y < 0.12 { return (gl("_"), rgb(120, 100, 80) * (0.3 + b)) }
            // faint vertical wallpaper stripes, only where the lamp reaches
            if c % 7 == 0 && hash01(c, r >> 1) < b * 0.9 - 0.08 {
                return (b > 0.3 ? gl(":") : gl("."), rgb(150, 120, 95) * min(0.55, b))
            }
        }
        return (0, .zero)
    }

    private static let ramp: [UInt8] = Array("-=+*#%&8B$@".utf8)

    private func resolve() {
        for r in 0..<rows {
            for c in 0..<cols {
                let i = r * cols + c
                var g: UInt8 = 0, col = V3.zero
                switch buf.mat[i] {
                case Mat.empty: (g, col) = background(c, r)
                case Mat.direct: g = buf.glyph[i]; col = buf.color[i]
                case Mat.glow:
                    g = buf.glyph[i] != 0 ? buf.glyph[i] : gl("#")
                    col = buf.glyph[i] != 0 ? buf.color[i] : buf.base[i]
                default:
                    let l = buf.lum[i]
                    let e = buf.edge(c, r)
                    if (e.rim || e.crease) && l < 0.6 && !(abs(e.gx) + abs(e.gy) < 0.5) {
                        g = rimGlyph(e.gx, e.gy)
                        col = buf.base[i] * (0.3 + 0.7 * l)
                    } else {
                        // a little texture, like light moving over brushed metal
                        let lt = l * (0.9 + 0.2 * vnoise(Float(c) * 0.35 + t * 0.3, Float(r) * 0.7))
                        let k = min(Int(powf(clamp01(lt), 1.2) * Float(Room.ramp.count)), Room.ramp.count - 1)
                        g = Room.ramp[k]
                        col = buf.base[i] * (0.28 + 0.9 * l)
                    }
                }
                glyphs[i] = g == 0 ? 32 : UInt32(g)
                fg[i] = col
                let isGlow = buf.mat[i] == Mat.glow
                let ink: Float = g == 0 ? 0 : (g == gl(".") || g == gl("'")) ? 0.3 : 1
                glowA[i] = col * ink * (isGlow ? 1.6 : 0.18)
            }
        }
    }

    /// Soft light around bright characters: blur what they emit into the cell backgrounds.
    private func glow() {
        blurH(&glowA, &glowB, 3); blurH(&glowB, &glowA, 3)
        blurV(&glowA, &glowB, 1); blurV(&glowB, &glowA, 1)
        let room = night ? rgb(8, 9, 15) : rgb(16, 15, 18)
        for i in 0..<(cols * rows) { bg[i] = room + glowA[i] * 0.42 }
    }

    private func blurH(_ s: inout [V3], _ d: inout [V3], _ rad: Int) {
        let k = 1 / Float(2 * rad + 1)
        for r in 0..<rows {
            let o = r * cols
            var sum = V3.zero
            for c in -rad...rad { sum += s[o + min(max(c, 0), cols - 1)] }
            for c in 0..<cols { d[o + c] = sum * k; sum += s[o + min(c + rad + 1, cols - 1)] - s[o + max(c - rad, 0)] }
        }
    }

    private func blurV(_ s: inout [V3], _ d: inout [V3], _ rad: Int) {
        let k = 1 / Float(2 * rad + 1)
        for c in 0..<cols {
            var sum = V3.zero
            for r in -rad...rad { sum += s[min(max(r, 0), rows - 1) * cols + c] }
            for r in 0..<rows { d[r * cols + c] = sum * k; sum += s[min(r + rad + 1, rows - 1) * cols + c] - s[max(r - rad, 0) * cols + c] }
        }
    }

    // MARK: text on top

    private func text(_ s: String, _ c0: Int, _ r: Int, _ col: V3) {
        guard r >= 0, r < rows else { return }
        var c = c0
        for u in s.unicodeScalars {
            if c >= 0 && c < cols { glyphs[r * cols + c] = u.value; fg[r * cols + c] = col }
            c += 1
        }
    }

    private func hud() {
        let dim = rgb(120, 125, 140), soft = rgb(185, 190, 205)
        let tf = DateFormatter(); tf.dateFormat = "h:mm a"
        text("walle", 2, 0, Room.claudeTint)
        var x = 8
        func seg(_ s: String, _ col: V3) { text(s, x, 0, col); x += s.count }
        seg(" · cozy", dim)
        let ws = [Agent.claude, .codex].compactMap { a -> (String, V3)? in
            written[a].map { ("\(a.label) \(fmtBytes($0))", a == .claude ? Room.claudeTint : Room.codexTint) }
        }
        if !ws.isEmpty {
            seg("   written since you sat down: ", dim)
            for (k, w) in ws.enumerated() { if k > 0 { seg(" · ", dim) }; seg(w.0, w.1 * 0.9) }
        }
        let clock = tf.string(from: Date())
        text(clock, cols - clock.count - 2, 0, dim)

        // what's in the pile, over the pile
        let top = cam.project(Room.pileAt + V3(0, pileTop + 0.35, 0))
        let label = ready > 0 ? "\(fmtBytes(ready)) ready" : "pile's empty"
        text(label, Int(top.x) - label.count / 2, Int(top.y), soft)
        if scanning { text("rescanning", Int(top.x) - 5, Int(top.y) - 1, dim) }
        for (ag, m) in Room.pipes {
            let p = cam.project(m + V3(0, -0.12, 0.2))
            text(ag.label, Int(p.x) + (ag == .claude ? -ag.label.count - 1 : 2), Int(p.y), (ag == .claude ? Room.claudeTint : Room.codexTint) * 0.8)
        }

        for f in puffs where f.g >= 128 {
            let p = cam.project(f.p)
            if p.x >= 0, p.y >= 0, Int(p.x) < cols, Int(p.y) < rows {
                let i = Int(p.y) * cols + Int(p.x)
                glyphs[i] = f.g; fg[i] = f.col * clamp01(f.life)
            }
        }

        // the speech bubble floats over the head
        if bubbleLeft > 0, !bubble.isEmpty {
            let h = cam.project(bot.headTop + V3(0, 0.25, 0))
            let bx = max(1, min(cols - bubble.count - 2, Int(h.x) - bubble.count / 2))
            text(bubble, bx, Int(h.y) - 1, soft * clamp01(bubbleLeft))
        }

        // the bottom: disk, big writes, keys
        let rateS = rate > 1_000_000 ? "filling \(fmtBytes(Int64(rate)))/s" : rate < -1_000_000 ? "freeing \(fmtBytes(Int64(-rate)))/s" : "steady"
        text("\(fmtBytes(free)) free · \(rateS)", 2, rows - 1, dim)
        let keys = "r review   s scan   t theme   q leave"
        text(keys, cols - keys.count - 2, rows - 1, dim)
        for (k, s) in ticker.suffix(2).enumerated() { text(String(s.prefix(cols - 4)), 2, rows - 3 + k, dim) }
    }
}
