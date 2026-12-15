// Paints the tileable surface textures for the 3D living room: floor tiles, floorboards, wall paint, wood,
// leather, curtain cloth, lace and brushed metal. Each gets a color, a roughness and a normal map.
//
//   swiftc -O Tools/bake_room_textures.swift -o /tmp/bake_room && /tmp/bake_room Host/Resources/RoomTextures
//
// The output is checked in, so the app never paints these itself.

import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - Noise

@inline(__always) func hash(_ x: Int, _ y: Int, _ seed: Int) -> Float {
    var h = UInt32(truncatingIfNeeded: x &* 374_761_393 &+ y &* 668_265_263 &+ seed &* 1_442_695_041)
    h = (h ^ (h >> 13)) &* 1_274_126_177
    h ^= h >> 16
    return Float(h & 0xFF_FFFF) / Float(0xFF_FFFF)
}

@inline(__always) func wrap(_ i: Int, _ n: Int) -> Int { ((i % n) + n) % n }

/// Smooth noise from 0 to 1 that repeats every `period` cells (or `periodY` cells down, if given).
func noise(_ x: Float, _ y: Float, period: Int, periodY: Int? = nil, seed: Int) -> Float {
    let fx = x.rounded(.down), fy = y.rounded(.down)
    let xi = Int(fx), yi = Int(fy)
    let tx = x - fx, ty = y - fy
    let u = tx * tx * (3 - 2 * tx), v = ty * ty * (3 - 2 * ty)
    let py = periodY ?? period
    let x0 = wrap(xi, period), x1 = wrap(xi + 1, period), y0 = wrap(yi, py), y1 = wrap(yi + 1, py)
    let a = hash(x0, y0, seed), b = hash(x1, y0, seed), c = hash(x0, y1, seed), d = hash(x1, y1, seed)
    return (a + (b - a) * u) + ((c + (d - c) * u) - (a + (b - a) * u)) * v
}

/// Layered noise over a tile from (0,0) to (1,1); `cells` is the coarsest grid.
func fbm(_ u: Float, _ v: Float, cells: Int, octaves: Int, seed: Int, gain: Float = 0.5) -> Float {
    var sum: Float = 0, amp: Float = 0.5, total: Float = 0, f = cells
    for o in 0..<octaves {
        sum += noise(u * Float(f), v * Float(f), period: f, seed: seed &+ o &* 101) * amp
        total += amp
        amp *= gain
        f *= 2
    }
    return sum / total
}

/// Distances to the nearest and second-nearest random points (cellular noise), tileable.
func cells(_ u: Float, _ v: Float, count: Int, seed: Int) -> (Float, Float) {
    let x = u * Float(count), y = v * Float(count)
    let xi = Int(x.rounded(.down)), yi = Int(y.rounded(.down))
    var f1: Float = 9, f2: Float = 9
    for j in -1...1 {
        for i in -1...1 {
            let cx = xi + i, cy = yi + j
            let px = Float(cx) + hash(wrap(cx, count), wrap(cy, count), seed)
            let py = Float(cy) + hash(wrap(cx, count), wrap(cy, count), seed &+ 7)
            let d = ((px - x) * (px - x) + (py - y) * (py - y)).squareRoot()
            if d < f1 { f2 = f1; f1 = d } else if d < f2 { f2 = d }
        }
    }
    return (f1, f2)
}

func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = min(max((x - a) / (b - a), 0), 1)
    return t * t * (3 - 2 * t)
}

func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }

// MARK: - Images

struct Map {
    let size: Int
    var rgb: [SIMD3<Float>]
    var rough: [Float]
    var height: [Float]

    init(size: Int) {
        self.size = size
        rgb = .init(repeating: .zero, count: size * size)
        rough = .init(repeating: 0.5, count: size * size)
        height = .init(repeating: 0, count: size * size)
    }

    mutating func paint(_ body: (Float, Float, Int, Int) -> (SIMD3<Float>, Float, Float)) {
        let n = size
        rgb.withUnsafeMutableBufferPointer { rgb in
            rough.withUnsafeMutableBufferPointer { rough in
                height.withUnsafeMutableBufferPointer { height in
                    DispatchQueue.concurrentPerform(iterations: n) { y in
                        for x in 0..<n {
                            let (c, r, h) = body((Float(x) + 0.5) / Float(n), (Float(y) + 0.5) / Float(n), x, y)
                            rgb[y * n + x] = c
                            rough[y * n + x] = r
                            height[y * n + x] = h
                        }
                    }
                }
            }
        }
    }

    func save(_ name: String, to folder: URL, normalStrength: Float, alpha: [Float]? = nil) {
        let n = size
        var color = [UInt8](repeating: 255, count: n * n * 4)
        var roughness = [UInt8](repeating: 255, count: n * n * 4)
        var normal = [UInt8](repeating: 255, count: n * n * 4)
        for y in 0..<n {
            for x in 0..<n {
                let i = y * n + x
                let c = rgb[i]
                color[i * 4] = byte(c.x); color[i * 4 + 1] = byte(c.y); color[i * 4 + 2] = byte(c.z)
                if let alpha { color[i * 4 + 3] = byte(alpha[i]) }
                let r = byte(rough[i])
                roughness[i * 4] = r; roughness[i * 4 + 1] = r; roughness[i * 4 + 2] = r
                let dx = (height[y * n + wrap(x + 1, n)] - height[y * n + wrap(x - 1, n)]) * normalStrength
                let dy = (height[wrap(y + 1, n) * n + x] - height[wrap(y - 1, n) * n + x]) * normalStrength
                let len = (dx * dx + dy * dy + 1).squareRoot()
                normal[i * 4] = byte(-dx / len * 0.5 + 0.5)
                normal[i * 4 + 1] = byte(dy / len * 0.5 + 0.5)
                normal[i * 4 + 2] = byte(1 / len * 0.5 + 0.5)
            }
        }
        write(color, size: n, to: folder.appendingPathComponent(name + (alpha == nil ? ".jpg" : ".png")), alpha: alpha != nil)
        write(roughness, size: n, to: folder.appendingPathComponent(name + "-rough.jpg"), alpha: false)
        if normalStrength > 0 {
            write(normal, size: n, to: folder.appendingPathComponent(name + "-normal.jpg"), alpha: false)
        }
    }
}

func byte(_ v: Float) -> UInt8 { UInt8(min(max(v, 0), 1) * 255 + 0.5) }

func write(_ pixels: [UInt8], size: Int, to url: URL, alpha: Bool) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let info = alpha ? CGImageAlphaInfo.last.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
    let data = Data(pixels) as CFData
    guard let provider = CGDataProvider(data: data),
          let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                              space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                              decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { fatalError("image") }
    let type = url.pathExtension == "png" ? UTType.png : UTType.jpeg
    guard let out = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { fatalError("file") }
    CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
    CGImageDestinationFinalize(out)
    print("wrote", url.lastPathComponent)
}

func rgb(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> { SIMD3(r, g, b) }

// MARK: - Surfaces

/// Beige polished 60 cm porcelain tiles, 4 × 4 of them, with grout and a little dirt.
func floorTiles() -> Map {
    var map = Map(size: 1024)
    map.paint { u, v, x, y in
        let tiles: Float = 4
        let tx = Int(u * tiles), ty = Int(v * tiles)
        let lu = u * tiles - Float(tx), lv = v * tiles - Float(ty)
        let edge = min(min(lu, 1 - lu), min(lv, 1 - lv)) * 256  // pixels from the tile's edge
        let tone = hash(tx, ty, 3) - 0.5
        // Faint clouds in the glaze; each tile's clouds start somewhere else.
        let ox = hash(tx, ty, 11), oy = hash(tx, ty, 12)
        let warp = fbm(u + ox, v + oy, cells: 3, octaves: 3, seed: 5)
        let cloud = fbm(u + ox + warp * 0.25, v + oy, cells: 6, octaves: 5, seed: 9)
        let fleck = hash(x, y, 77) > 0.992 ? Float(0.1) : 0
        var c = mix(rgb(0.80, 0.745, 0.65), rgb(0.70, 0.635, 0.54), 0.45 * smooth(0.45, 0.8, cloud))
        c *= 1 + tone * 0.07 - fleck
        let dirt = fbm(u, v, cells: 2, octaves: 4, seed: 21)
        c *= 0.93 + 0.07 * (1 - dirt)
        var rough = 0.1 + 0.16 * fbm(u, v, cells: 8, octaves: 4, seed: 31) + 0.12 * smooth(0.5, 0.8, dirt)
        var height: Float = 1
        if edge < 2.2 {
            let g = fbm(u, v, cells: 32, octaves: 2, seed: 41)
            c = rgb(0.42, 0.39, 0.34) * (0.85 + 0.3 * g)
            rough = 0.85
            height = 0.2
        } else if edge < 4 {
            height = 0.2 + 0.8 * smooth(2.2, 4, edge)
            c *= 0.92
        }
        return (c, rough, height)
    }
    return map
}

/// Honey teak floorboards under semi-gloss lacquer, the kind in many Taiwanese flats of the 2000s.
/// One image is 1.8 m square: 12 rows of 15 cm boards, each 90 cm long, with staggered ends.
/// The boards run along v, so on the floor they run away from the TV wall toward the sofa.
func woodFloor() -> Map {
    var map = Map(size: 1024)
    map.paint { u, v, x, y in
        let rows: Float = 12
        let along = v, across = u
        let row = Int(across * rows)
        let lv = across * rows - Float(row)                       // 0…1 across the board
        let shift = hash(row, 0, 131)
        let pos = along * 2 + shift
        let board = Int(pos.rounded(.down))
        let lu = pos - Float(board)                                // 0…1 along the board
        let id = wrap(board, 2)
        let side = min(lv, 1 - lv) * 1024 / rows                   // pixels from the long edge
        let end = min(lu, 1 - lu) * 512                            // pixels from the board's end
        let tone = hash(row, id, 137) - 0.5
        let ox = hash(row, id, 139) * 50, oy = hash(row, id, 141) * 50
        // Grain: long wavy stripes, fine lines, open pores.
        let warp = noise(lu * 1.5 + ox, lv * 2 + oy, period: 4096, seed: 143)
        let ring = 0.5 + 0.5 * sin((lv * 2.2 + warp * 1.8 + oy) * 2 * .pi + lu * 1.3)
        let fine = noise(lu * 6 + ox, lv * 90 + warp * 12, period: 4096, seed: 147)
        let pores = noise(lu * 40 + ox, lv * 260, period: 4096, seed: 149)
        var c = mix(rgb(0.56, 0.34, 0.17), rgb(0.40, 0.22, 0.10), pow(ring, 2) * 0.6)
        c *= 0.88 + 0.16 * fine + 0.05 * pores
        c *= 1 + tone * 0.22
        // Darker where feet walk less, worn and lighter in the middle of the room; a little dust.
        let dirt = fbm(u, v, cells: 2, octaves: 4, seed: 151)
        c *= 0.94 + 0.08 * (1 - dirt)
        var rough = 0.26 + 0.18 * smooth(0.45, 0.8, dirt) + 0.06 * fine
        var height: Float = 1
        if side < 1.3 || end < 1.0 {
            c = rgb(0.10, 0.06, 0.035)
            rough = 0.8
            height = 0
        } else if side < 3.5 || end < 2.5 {
            let t = min(smooth(1.3, 3.5, side), smooth(1.0, 2.5, end))
            height = 0.35 + 0.65 * t
            c *= 0.78 + 0.22 * t
        }
        _ = (x, y)
        return (c, rough, height * 0.85 + pores * 0.1 + fine * 0.05)
    }
    return map
}

/// Off-white wall paint over plaster: slightly uneven, orange-peel bumps, old faint stains.
func wallPaint() -> Map {
    var map = Map(size: 1024)
    map.paint { u, v, _, _ in
        let low = fbm(u, v, cells: 2, octaves: 4, seed: 51)
        let blot = smooth(0.58, 0.8, fbm(u, v, cells: 4, octaves: 5, seed: 57))
        var c = rgb(0.86, 0.835, 0.775) * (0.95 + 0.07 * low)
        c = mix(c, rgb(0.80, 0.74, 0.62), blot * 0.35)
        let peel = fbm(u, v, cells: 96, octaves: 3, seed: 61)
        let rough = 0.78 + 0.12 * peel
        return (c, rough, peel * 0.6 + low * 0.4)
    }
    return map
}

/// Dark cherry wood veneer under old lacquer. The grain runs across (along u).
func woodVeneer() -> Map {
    var map = Map(size: 1024)
    map.paint { u, v, x, y in
        let warp = fbm(u, v, cells: 2, octaves: 4, seed: 71)
        let ring = 0.5 + 0.5 * sin((v * 28 + warp * 6 + 0.6 * fbm(u, v, cells: 1, octaves: 2, seed: 73)) * 2 * .pi)
        let stripe = pow(ring, 2) * 0.6
        // Fine lines along the grain, and pores.
        let lines = noise(u * 6, v * 420 + warp * 30, period: 6, periodY: 420, seed: 77)
        let pores = noise(u * 256, v * 640, period: 256, periodY: 640, seed: 79)
        var c = mix(rgb(0.33, 0.15, 0.08), rgb(0.25, 0.10, 0.05), stripe)
        c *= 0.86 + 0.16 * lines + 0.08 * pores
        let wear = fbm(u, v, cells: 3, octaves: 4, seed: 83)
        let rough = 0.28 + 0.2 * smooth(0.45, 0.75, wear) + 0.08 * pores
        _ = (x, y)
        return (c, rough, pores * 0.5 + stripe * 0.5)
    }
    return map
}

/// Brown leather (faux, from a 2000s sofa): pebble grain, worn lighter where people sit.
func leather() -> Map {
    var map = Map(size: 1024)
    map.paint { u, v, _, _ in
        let (f1, f2) = cells(u, v, count: 72, seed: 91)
        let pebble = smooth(0.0, 0.35, f2 - f1)
        let fine = fbm(u, v, cells: 64, octaves: 2, seed: 93)
        let wear = smooth(0.5, 0.78, fbm(u, v, cells: 2, octaves: 5, seed: 97))
        var c = rgb(0.17, 0.085, 0.05) * (0.8 + 0.3 * pebble)
        c = mix(c, rgb(0.30, 0.18, 0.12), wear * 0.55)
        let rough = 0.55 - 0.18 * wear + 0.12 * (1 - pebble) + 0.05 * fine
        return (c, rough, pebble * 0.8 + fine * 0.2)
    }
    return map
}

/// Woven curtain cloth, tinted by the material.
func cloth() -> Map {
    var map = Map(size: 512)
    map.paint { u, v, _, _ in
        let threads: Float = 160
        let warpThread = 0.5 + 0.5 * sin(u * threads * 2 * .pi)
        let weftThread = 0.5 + 0.5 * sin(v * threads * 2 * .pi)
        let over = (Int(u * threads) + Int(v * threads)) % 2 == 0 ? warpThread : weftThread
        let slub = fbm(u, v, cells: 8, octaves: 3, seed: 101)
        let c = rgb(0.9, 0.9, 0.9) * (0.82 + 0.12 * over + 0.08 * slub)
        return (c, 0.9, over * 0.7 + slub * 0.3)
    }
    return map
}

/// White lace for the window: flowers in a square net, see-through between threads.
func lace() -> (Map, [Float]) {
    var map = Map(size: 1024)
    var alpha = [Float](repeating: 0, count: 1024 * 1024)
    alpha.withUnsafeMutableBufferPointer { alpha in
        map.paint { u, v, x, y in
            let repeatCount: Float = 4
            let cu = u * repeatCount - (u * repeatCount).rounded(.down) - 0.5
            let cv = v * repeatCount - (v * repeatCount).rounded(.down) - 0.5
            let r = (cu * cu + cv * cv).squareRoot()
            let angle = atan2(cv, cu)
            let petals = 0.22 + 0.07 * cos(angle * 6)
            let flower = r < petals ? smooth(petals, petals - 0.03, r) : 0
            let ringThread = abs(r - 0.36) < 0.012 ? Float(1) : 0
            let net = Float(48)
            let nx = abs((u * net).truncatingRemainder(dividingBy: 1) - 0.5)
            let ny = abs((v * net).truncatingRemainder(dividingBy: 1) - 0.5)
            let mesh: Float = (nx > 0.44 || ny > 0.44) ? 0.3 : 0
            let hole = (r < 0.07) ? Float(0.6) : 1
            let a = max(max(flower * hole * 0.95, ringThread * 0.9), mesh)
            alpha[y * 1024 + x] = a
            return (rgb(0.94, 0.93, 0.89), 0.9, a)
        }
    }
    return (map, alpha)
}

/// Brushed silver plastic-metal, for the TV and VCR.
func brushedMetal() -> Map {
    var map = Map(size: 512)
    map.paint { u, v, _, _ in
        let streak = noise(u * 6, v * 512, period: 6, seed: 111) * 0.6 + noise(u * 24, v * 256, period: 24, seed: 113) * 0.4
        let c = rgb(0.66, 0.66, 0.65) * (0.9 + 0.14 * streak)
        return (c, 0.3 + 0.15 * streak, streak)
    }
    return map
}

/// A thick knitted blanket, tinted by the material.
func knit() -> Map {
    var map = Map(size: 512)
    map.paint { u, v, _, _ in
        let rows: Float = 40, cols: Float = 28
        let ru = u * cols - (u * cols).rounded(.down) - 0.5
        let rv = v * rows - (v * rows).rounded(.down)
        let side: Float = ru < 0 ? -1 : 1
        let stitch = 1 - min(1, abs(abs(ru) * 2 - (0.3 + 0.4 * rv * side * side)) * 2.5)
        let fuzz = fbm(u, v, cells: 64, octaves: 2, seed: 121)
        let c = rgb(0.92, 0.92, 0.92) * (0.7 + 0.25 * stitch + 0.1 * fuzz)
        return (c, 0.95, stitch * 0.8 + fuzz * 0.2)
    }
    return map
}

// MARK: - Main

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "RoomTextures")
try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
floorTiles().save("floor", to: folder, normalStrength: 6)
woodFloor().save("floorwood", to: folder, normalStrength: 4)
wallPaint().save("paint", to: folder, normalStrength: 1.2)
woodVeneer().save("wood", to: folder, normalStrength: 1.0)
leather().save("leather", to: folder, normalStrength: 3.0)
cloth().save("cloth", to: folder, normalStrength: 2.0)
let (laceMap, laceAlpha) = lace()
laceMap.save("lace", to: folder, normalStrength: 0, alpha: laceAlpha)
brushedMetal().save("metal", to: folder, normalStrength: 0.8)
knit().save("knit", to: folder, normalStrength: 3.0)
