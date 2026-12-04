import Foundation
import simd
import WalleCore

/// walle in 3D: a boxy bin-bot with a lid-coloured head, a dark visor with two glowing eyes,
/// a belly lamp, and arms that swing, sweep and hold a book. Same colours as the pixel robot.
final class Bot {
    enum Act: Equatable { case idle, walk(V3), sweep, read, scan, nap }

    var pos = V3(-0.3, 0, 0.7)
    var yaw: Float = 0.35         // 0 = facing the viewer (+z)
    var act: Act = .idle
    var lookAt: V3? = nil         // something worth glancing at
    var scanTarget = V3.zero

    private var walkPhase: Float = 0
    private var speed: Float = 0
    private var headYaw: Float = 0, headPitch: Float = 0, bob: Float = 0
    private var armL: Float = 0, armR: Float = 0     // swing angle, forward is positive
    private var raise: Float = 0                     // both arms up (book)
    private var sweepPhase: Float = 0
    private var blink: Float = 0, nextBlink: Float = 3
    private var sleepy: Float = 0
    private var scanGlow: Float = 0
    private var t: Float = 0

    var palette: [Character: Mascot.RGB] = Mascot.colors(.happy, theme: "standard")

    func update(_ dt: Float) {
        t += dt
        var wantYaw = yaw, wantSpeed: Float = 0
        var wantHeadYaw: Float = 0.25 * sin(t * 0.21) + 0.1 * sin(t * 0.67)
        var wantHeadPitch: Float = 0
        var wantRaise: Float = 0, wantSleepy: Float = 0, wantScan: Float = 0

        switch act {
        case .walk(let to):
            let d = V3(to.x - pos.x, 0, to.z - pos.z)
            let dist = simd_length(d)
            if dist < 0.06 { act = .idle } else {
                wantYaw = atan2(d.x, d.z)
                wantSpeed = clampf(dist * 1.2, 0.15, 0.55)
            }
            wantHeadYaw = 0.08 * sin(t * 1.3)
        case .sweep:
            sweepPhase += dt * 4.2
            wantYaw = atan2(scanTarget.x - pos.x, scanTarget.z - pos.z)
            wantHeadPitch = 0.22
            wantHeadYaw = 0.15 * sin(sweepPhase * 0.5)
        case .read:
            wantYaw = 0.25 * sin(t * 0.05)
            wantRaise = 1
            wantHeadPitch = 0.32
            wantHeadYaw = 0.05 * sin(t * 0.4)
        case .scan:
            wantYaw = atan2(scanTarget.x - pos.x, scanTarget.z - pos.z)
            wantScan = 1
            wantHeadYaw = 0.3 * sin(t * 1.7)
        case .nap:
            wantSleepy = 1
            wantHeadPitch = 0.38
            wantHeadYaw = 0.04 * sin(t * 0.3)
        case .idle:
            if let l = lookAt {
                // glance at it: the head turns first, the body follows if it's far round
                let a = atan2(l.x - pos.x, l.z - pos.z)
                let rel = wrap(a - yaw)
                wantHeadYaw = clampf(rel, -0.9, 0.9)
                wantHeadPitch = clampf(-0.35 * (l.y - 1.0), -0.35, 0.3)
                if abs(rel) > 1.1 { wantYaw = a }
            }
        }

        yaw += clampf(wrap(wantYaw - yaw), -2.4 * dt, 2.4 * dt)
        speed += (wantSpeed - speed) * min(1, dt * 3)
        pos += V3(sin(yaw), 0, cos(yaw)) * speed * dt
        pos.x = clampf(pos.x, -2.9, 2.6); pos.z = clampf(pos.z, -1.6, 1.5)
        walkPhase += dt * (2 + 13 * speed)
        bob = speed > 0.05 ? abs(sin(walkPhase)) * 0.035 : 0.006 * sin(t * 1.6)

        headYaw += (wantHeadYaw - headYaw) * min(1, dt * 4)
        headPitch += (wantHeadPitch - headPitch) * min(1, dt * 2.5)
        raise += (wantRaise - raise) * min(1, dt * 3)
        sleepy += (wantSleepy - sleepy) * min(1, dt * 0.8)
        scanGlow += (wantScan - scanGlow) * min(1, dt * 4)

        let swing = speed > 0.05 ? 0.55 * sin(walkPhase) * min(1, speed * 4) : 0
        var l = swing, r = -swing
        if act == .sweep { r = 0.6 + 0.45 * sin(sweepPhase); l = 0.15 }
        armL += (l - armL) * min(1, dt * 6); armR += (r - armR) * min(1, dt * 6)

        if t > nextBlink { blink = 1; nextBlink = t + Float.random(in: 2.5...6) }
        blink = max(0, blink - dt * 7)
    }

    var eyeOpen: Float { (1 - sleepy * 0.85) * (blink > 0.5 ? 0.15 : 1) }
    var napping: Bool { sleepy > 0.6 }
    var reading: Bool { raise > 0.6 }
    var headTop: V3 { pos + V3(0, 1.25 + bob, 0) }

    private func wrap(_ a: Float) -> Float { var x = a; while x > .pi { x -= TAU }; while x < -.pi { x += TAU }; return x }

    private func col(_ k: Character) -> V3 {
        guard let c = palette[k] else { return V3(0.63, 0.63, 0.63) }
        return V3(Float(c.r), Float(c.g), Float(c.b)) / 255
    }

    // MARK: drawing

    func draw(_ buf: CellBuffer, _ cam: Camera, light: @escaping (V3, V3) -> Float) {
        let fwd = V3(sin(yaw), 0, cos(yaw)), side = V3(cos(yaw), 0, -sin(yaw)), up = V3(0, 1, 0)
        let root = pos + V3(0, bob, 0)
        func at(_ x: Float, _ y: Float, _ z: Float) -> V3 { root + side * x + up * y + fwd * z }
        func box(_ c: V3, _ h: V3, _ ax: V3 = V3(1, 0, 0), _ ay: V3 = V3(0, 1, 0), _ az: V3 = V3(0, 0, 1)) -> Box {
            Box(c: c, h: h, ax: ax, ay: ay, az: az)
        }
        let body = col("G"), lid = col("L"), visor = col("V"), arm = col("a")
        var eye = col("E"), belly = col("Y")
        if scanGlow > 0.05 { eye = mix(eye, rgb(80, 240, 255), scanGlow) }
        if napping { belly = belly * 0.5 }

        // feet and torso
        for s in [Float(-1), 1] { drawBox(box(at(0.17 * s, 0.05, 0.02) - V3(0, bob, 0), V3(0.11, 0.05, 0.15), side, up, fwd), buf, cam, color: lid * 0.6, oid: 10, light: light) }
        drawBox(box(at(0, 0.4, 0), V3(0.3, 0.28, 0.22), side, up, fwd), buf, cam, color: body, oid: 11, light: light)
        // belly lamp: emits, so it is drawn as light, not lit
        drawBox(box(at(-0.11, 0.47, 0.226), V3(0.055, 0.05, 0.008), side, up, fwd), buf, cam, color: belly, oid: 12, mat: Mat.glow, light: { _, _ in 1 })
        drawBox(box(at(0.0, 0.74, 0), V3(0.07, 0.05, 0.07), side, up, fwd), buf, cam, color: arm * 0.7, oid: 13, light: light)

        // arms hang from the shoulders and swing about the side axis
        for (s, swing) in [(Float(-1), armL), (Float(1), armR)] {
            let lift = raise * 1.25
            let a = swing + lift
            let dir = norm(up * -cos(a) + fwd * sin(a))
            let shoulder = at(0.37 * s, 0.6, 0)
            let inward = raise * 0.08 * -s
            let mid = shoulder + dir * 0.2 + side * inward
            let axz = norm(simd_cross(side, dir))
            drawBox(box(mid, V3(0.06, 0.2, 0.07), side, -dir, axz), buf, cam, color: arm, oid: 14 + UInt16(s > 0 ? 1 : 0), light: light)
        }

        // the head turns and nods on the neck
        let hy = yaw + headYaw
        let hf0 = V3(sin(hy), 0, cos(hy)), hs = V3(cos(hy), 0, -sin(hy))
        let hf = norm(hf0 * cos(headPitch) - up * sin(headPitch))
        let hu = simd_cross(hf, hs) * -1
        let hc = at(0, 0.99, 0)
        func hat(_ x: Float, _ y: Float, _ z: Float) -> V3 { hc + hs * x + hu * y + hf * z }
        drawBox(Box(c: hc, h: V3(0.41, 0.22, 0.27), ax: hs, ay: hu, az: hf), buf, cam, color: lid, oid: 20, light: light)
        for s in [Float(-1), 1] {
            drawBox(Box(c: hat(0.44 * s, 0, -0.02), h: V3(0.035, 0.1, 0.1), ax: hs, ay: hu, az: hf), buf, cam, color: lid * 0.75, oid: 21, light: light)
        }
        drawBox(Box(c: hat(0, 0, 0.262), h: V3(0.34, 0.135, 0.02), ax: hs, ay: hu, az: hf), buf, cam, color: visor, oid: 22,
                light: { p, n in 0.35 + 0.6 * light(p, n) })
        let open = eyeOpen
        let eyeY: Float = reading ? -0.05 : 0.01
        for s in [Float(-1), 1] {
            let ec = hat(0.165 * s, eyeY, 0.286)
            drawBox(Box(c: ec, h: V3(0.055, max(0.008, 0.045 * open), 0.006), ax: hs, ay: hu, az: hf), buf, cam,
                    color: eye * (0.35 + 0.65 * open), oid: 23, mat: Mat.glow, light: { _, _ in 1 })
            // a sure mark, in case the eye falls between cells
            if simd_dot(hf, cam.pos - ec) > 0 {
                var p = cam.project(ec); p.z -= 0.03
                buf.plot(p, open > 0.5 ? gl("@") : gl("-"), eye * (0.4 + 0.6 * open), mat: Mat.glow)
            }
        }

        // a book, held up to the visor
        if raise > 0.3 {
            let bc = at(0, 0.78, 0.42)
            let bu = norm(up * 0.85 + fwd * 0.5), bf = simd_cross(side, bu)
            drawBox(Box(c: bc, h: V3(0.2, 0.15, 0.025), ax: side, ay: bu, az: bf), buf, cam, color: rgb(150, 70, 40), oid: 30, light: light)
            drawBox(Box(c: bc + bf * 0.03, h: V3(0.18, 0.135, 0.012), ax: side, ay: bu, az: bf), buf, cam, color: rgb(236, 228, 205), oid: 31, light: light)
        }

        // a broom in the right hand, sweeping the floor ahead
        if act == .sweep {
            let a = armR, dir = norm(up * -cos(a) + fwd * sin(a))
            let hand = at(0.37, 0.6, 0) + dir * 0.4
            let foot = at(0.25 + 0.12 * sin(sweepPhase), 0.02, 0.75) - V3(0, bob, 0)
            let wood = rgb(160, 110, 50) * 0.9
            buf.stroke(cam.project(hand + (hand - foot) * 0.25), cam.project(foot), wood)
            for k in -2...2 {
                let tip = foot + side * (Float(k) * 0.05) + fwd * 0.06
                buf.stroke(cam.project(foot + up * 0.07), cam.project(V3(tip.x, 0.0, tip.z)), rgb(215, 175, 95))
            }
        }

        // scanning: a fan of light from the visor to the pile
        if scanGlow > 0.3 {
            let from = hat(0, 0, 0.3)
            for k in 0..<7 {
                let w = Float(k) / 6 - 0.5
                let to = scanTarget + side * (w * 0.9) + V3(0, 0.15 * sin(t * 3 + Float(k)), 0)
                if Int(t * 12 + Float(k)) % 3 == 0 { continue }
                buf.stroke(cam.project(from), cam.project(to), rgb(60, 200, 230) * (0.35 * scanGlow))
            }
        }
    }
}
