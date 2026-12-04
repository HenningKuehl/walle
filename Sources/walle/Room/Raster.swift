import Foundation
import simd

// A tiny depth-buffered 3D rasterizer whose pixels are text cells. Surfaces are lit,
// then each cell becomes a character: denser glyphs for brighter light, and outline
// glyphs (/ \ | _ ( )) that follow the edge they sit on. (Technique after ascii-reef, MIT.)

typealias V3 = SIMD3<Float>

let TAU: Float = 2 * .pi

@inline(__always) func clamp01(_ x: Float) -> Float { min(max(x, 0), 1) }
@inline(__always) func clampf(_ x: Float, _ a: Float, _ b: Float) -> Float { min(max(x, a), b) }
@inline(__always) func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
@inline(__always) func mix(_ a: V3, _ b: V3, _ t: Float) -> V3 { a + (b - a) * t }
@inline(__always) func smooth(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
    let t = clamp01((x - e0) / (e1 - e0)); return t * t * (3 - 2 * t)
}
@inline(__always) func rgb(_ r: Float, _ g: Float, _ b: Float) -> V3 { V3(r, g, b) / 255 }
@inline(__always) func norm(_ v: V3, _ fb: V3 = V3(0, 1, 0)) -> V3 {
    let l = simd_length_squared(v); return l > 1e-12 ? v / l.squareRoot() : fb
}
@inline(__always) func gl(_ s: Unicode.Scalar) -> UInt8 { UInt8(s.value) }

struct RNG {
    private var s: UInt64
    init(_ seed: UInt64) { s = (seed &+ 0x9E37_79B9_7F4A_7C15) | 1; for _ in 0..<8 { _ = next() } }
    mutating func next() -> UInt64 { s ^= s >> 12; s ^= s << 25; s ^= s >> 27; return s &* 2_685_821_657_736_338_717 }
    mutating func uni() -> Float { Float(next() >> 40) / 16_777_216 }
    mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * uni() }
}

@inline(__always) func hash01(_ x: Int, _ y: Int) -> Float {
    var h = UInt32(truncatingIfNeeded: x) &* 0x85EB_CA6B
    h ^= UInt32(truncatingIfNeeded: y) &* 0xC2B2_AE35
    h ^= h >> 15; h = h &* 0x2C1B_3C6D; h ^= h >> 12; h = h &* 0x297A_2D39; h ^= h >> 15
    return Float(h >> 8) / 16_777_216
}

func vnoise(_ x: Float, _ y: Float) -> Float {
    let xi = x.rounded(.down), yi = y.rounded(.down)
    let fx = x - xi, fy = y - yi, ix = Int(xi), iy = Int(yi)
    let u = fx * fx * (3 - 2 * fx), v = fy * fy * (3 - 2 * fy)
    return mix(mix(hash01(ix, iy), hash01(ix + 1, iy), u), mix(hash01(ix, iy + 1), hash01(ix + 1, iy + 1), u), v)
}

/// The eye. Screen space is the character grid: x columns, y rows (down), z distance.
struct Camera {
    var pos = V3(0, 1.25, 6.2)
    var right = V3(1, 0, 0), up = V3(0, 1, 0), fwd = V3(0, 0, -1)
    var focal: Float = 10, aspect: Float = 2, cx: Float = 0, cy: Float = 0

    mutating func look(at t: V3) {
        fwd = norm(t - pos)
        right = norm(simd_cross(fwd, V3(0, 1, 0)), V3(1, 0, 0))
        up = simd_cross(right, fwd)
    }

    @inline(__always) func project(_ p: V3) -> V3 {
        let d = p - pos
        let z = max(simd_dot(d, fwd), 0.05)
        let k = focal / z
        return V3(cx + simd_dot(d, right) * k * aspect, cy - simd_dot(d, up) * k, z)
    }

    /// The world point on the plane y = h seen through a cell, or nil if the ray misses it.
    func ground(_ c: Float, _ r: Float, h: Float = 0) -> V3? {
        let dir = norm(fwd + right * ((c - cx) / (focal * aspect)) - up * ((r - cy) / focal))
        guard dir.y < -1e-4 else { return nil }
        let t = (h - pos.y) / dir.y
        return t > 0 ? pos + dir * t : nil
    }

    /// The world point on the plane z = w seen through a cell.
    func wall(_ c: Float, _ r: Float, z w: Float) -> V3? {
        let dir = norm(fwd + right * ((c - cx) / (focal * aspect)) - up * ((r - cy) / focal))
        guard dir.z < -1e-4 else { return nil }
        let t = (w - pos.z) / dir.z
        return t > 0 ? pos + dir * t : nil
    }
}

enum Mat {
    static let empty: UInt8 = 0
    static let direct: UInt8 = 1    // glyph and colour already final
    static let solid: UInt8 = 2     // lit surface, turned into a glyph later
    static let glow: UInt8 = 3      // emits light: eyes, belly lamp
}

struct Vtx { var s: V3; var lum: Float }

final class CellBuffer {
    let cols: Int, rows: Int, count: Int
    var depth: [Float], mat: [UInt8], oid: [UInt16], face: [UInt16], lum: [Float]
    var base: [V3]        // surface colour before light
    var glyph: [UInt8], color: [V3]

    init(cols: Int, rows: Int) {
        self.cols = cols; self.rows = rows; count = cols * rows
        depth = .init(repeating: .greatestFiniteMagnitude, count: count)
        mat = .init(repeating: 0, count: count); oid = .init(repeating: 0, count: count)
        face = .init(repeating: 0, count: count); lum = .init(repeating: 0, count: count)
        base = .init(repeating: .zero, count: count)
        glyph = .init(repeating: 0, count: count); color = .init(repeating: .zero, count: count)
    }

    func clear() {
        for i in 0..<count { depth[i] = .greatestFiniteMagnitude; mat[i] = 0; oid[i] = 0; face[i] = 0; glyph[i] = 0; color[i] = .zero }
    }

    @inline(__always) func plot(_ s: V3, _ g: UInt8, _ c: V3, mat m: UInt8 = Mat.direct) {
        guard s.x >= 0, s.y >= 0, s.x < Float(cols), s.y < Float(rows) else { return }
        let i = Int(s.y) * cols + Int(s.x)
        if s.z >= depth[i] { return }
        depth[i] = s.z; mat[i] = m; oid[i] = 0; glyph[i] = g; color[i] = c
    }

    /// A line drawn with the character that follows its direction.
    func stroke(_ a: V3, _ b: V3, _ c: V3, glyph g: UInt8 = 0) {
        let dx = b.x - a.x, dy = b.y - a.y
        guard dx.isFinite, dy.isFinite else { return }
        let span = max(abs(dx), abs(dy))
        if span > 2000 { return }
        let n = max(Int(span.rounded(.up)), 1)
        let ch = g != 0 ? g : strokeGlyph(dx, dy)
        for k in 0...n {
            let t = Float(k) / Float(n)
            plot(V3(a.x + dx * t, a.y + dy * t, a.z + (b.z - a.z) * t), ch, c)
        }
    }

    /// A filled triangle sampled at cell centres.
    func tri(_ a: Vtx, _ b: Vtx, _ c: Vtx, base col: V3, mat m: UInt8, oid id: UInt16, face f: UInt16) {
        let x0 = a.s.x, y0 = a.s.y, x1 = b.s.x, y1 = b.s.y, x2 = c.s.x, y2 = c.s.y
        let area = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0)
        guard abs(area) > 1e-5, area.isFinite else { return }
        let c0 = max(0, Int((min(x0, x1, x2) - 0.5).rounded(.up)))
        let c1 = min(cols - 1, Int((max(x0, x1, x2) - 0.5).rounded(.down)))
        let r0 = max(0, Int((min(y0, y1, y2) - 0.5).rounded(.up)))
        let r1 = min(rows - 1, Int((max(y0, y1, y2) - 0.5).rounded(.down)))
        if c0 > c1 || r0 > r1 { return }
        let inv = 1 / area, e: Float = -1e-4
        for r in r0...r1 {
            let py = Float(r) + 0.5
            for cc in c0...c1 {
                let px = Float(cc) + 0.5
                let w0 = ((x1 - px) * (y2 - py) - (x2 - px) * (y1 - py)) * inv
                let w1 = ((x2 - px) * (y0 - py) - (x0 - px) * (y2 - py)) * inv
                let w2 = 1 - w0 - w1
                if w0 < e || w1 < e || w2 < e { continue }
                let z = w0 * a.s.z + w1 * b.s.z + w2 * c.s.z
                let i = r * cols + cc
                if z >= depth[i] { continue }
                depth[i] = z; mat[i] = m; oid[i] = id; face[i] = f
                lum[i] = w0 * a.lum + w1 * b.lum + w2 * c.lum
                base[i] = col
            }
        }
    }

    /// Is this cell on the outline of its object (or on a crease between two of its faces)?
    /// The gradient points into the shape.
    func edge(_ c: Int, _ r: Int) -> (rim: Bool, crease: Bool, gx: Float, gy: Float) {
        let i = r * cols + c
        let id = oid[i], z = depth[i], f = face[i]
        var crease = false
        @inline(__always) func inside(_ dc: Int, _ dr: Int) -> Float {
            let cc = c + dc, rr = r + dr
            if cc < 0 || rr < 0 || cc >= cols || rr >= rows { return 1 }
            let j = rr * cols + cc
            if oid[j] == id && mat[j] == mat[i] {
                if face[j] != f && dc >= 0 && dr >= 0 { crease = true }
                return 1
            }
            if mat[j] != Mat.empty && depth[j] < z - 0.02 { return 1 }   // something nearer covers it
            return 0
        }
        let l = inside(-1, 0), rt = inside(1, 0), u = inside(0, -1), d = inside(0, 1)
        let ul = inside(-1, -1), ur = inside(1, -1), dl = inside(-1, 1), dr = inside(1, 1)
        let rim = l == 0 || rt == 0 || u == 0 || d == 0
        let gx = (ur + 2 * rt + dr) - (ul + 2 * l + dl)
        let gy = (dl + 2 * d + dr) - (ul + 2 * u + ur)
        return (rim, crease, gx, gy)
    }
}

@inline(__always) func strokeGlyph(_ dx: Float, _ dy: Float) -> UInt8 {
    let ax = abs(dx), ay = abs(dy)
    if ay < 0.42 * ax { return gl("-") }
    if ax < 0.42 * ay { return gl("|") }
    return dx * dy < 0 ? gl("/") : gl("\\")
}

/// Outline character for a rim cell, given the inward gradient.
@inline(__always) func rimGlyph(_ gx: Float, _ gy: Float) -> UInt8 {
    let tx = -gy, ty = gx, ax = abs(tx), ay = abs(ty)
    if ay < 0.42 * ax { return gy > 0 ? gl("_") : gl("-") }
    if ax < 0.42 * ay { return gl("|") }
    return tx * ty < 0 ? gl("/") : gl("\\")
}

/// A box in world space: centre, half sizes, and an orientation basis.
struct Box {
    var c: V3, h: V3
    var ax = V3(1, 0, 0), ay = V3(0, 1, 0), az = V3(0, 0, 1)
}

/// Light the six faces of a box flatly and rasterize them.
func drawBox(_ b: Box, _ buf: CellBuffer, _ cam: Camera, color: V3, oid: UInt16, mat: UInt8 = Mat.solid,
             light: (V3, V3) -> Float) {
    let sx = b.ax * b.h.x, sy = b.ay * b.h.y, sz = b.az * b.h.z
    var p = [V3](repeating: .zero, count: 8)
    for k in 0..<8 {
        p[k] = b.c + sx * (k & 1 == 0 ? -1 : 1) + sy * (k & 2 == 0 ? -1 : 1) + sz * (k & 4 == 0 ? -1 : 1)
    }
    // faces as corner indices (counter-clockwise seen from outside) and their normals
    let faces: [([Int], V3)] = [
        ([1, 3, 7, 5], b.ax), ([0, 4, 6, 2], -b.ax),
        ([2, 6, 7, 3], b.ay), ([0, 1, 5, 4], -b.ay),
        ([4, 5, 7, 6], b.az), ([0, 2, 3, 1], -b.az),
    ]
    for (fi, (q, n)) in faces.enumerated() {
        let mid = (p[q[0]] + p[q[2]]) * 0.5
        if simd_dot(n, cam.pos - mid) <= 0 { continue }   // facing away
        // soft corners: each vertex leans its normal toward the corner it sits on
        let v = q.map { k -> Vtx in
            let corner = norm(p[k] - b.c)
            return Vtx(s: cam.project(p[k]), lum: light(p[k], norm(n * 0.7 + corner * 0.3)))
        }
        let f = UInt16(fi + 1)
        buf.tri(v[0], v[1], v[2], base: color, mat: mat, oid: oid, face: f)
        buf.tri(v[0], v[2], v[3], base: color, mat: mat, oid: oid, face: f)
    }
}
