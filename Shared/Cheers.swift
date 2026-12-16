import AVFoundation
import Combine
import SceneKit
#if os(macOS)
import AppKit
typealias CheersColor = NSColor
#else
import UIKit
typealias CheersColor = UIColor
#endif

struct CheersSnapshot: Codable, Equatable {
    enum Phase: String, Codable { case gathering, clinking }

    let id: UUID
    let count: Int
    let phase: Phase
    /// Seconds on the receiving device until the animation should begin.
    let startsIn: TimeInterval
}

struct CheersPerformance {
    let id: UUID
    let count: Int
    let start: TimeInterval
}

/// A short window for guests to raise their glasses. All callers run on the main queue.
final class CheersCenter: ObservableObject {
    enum Guest: Hashable { case mac, phone(UInt64), browser(UUID) }

    static let shared = CheersCenter()
    static let contact: TimeInterval = 0.72
    static let duration: TimeInterval = 2.5
    static let gatherTime: TimeInterval = 1.15
    private static let cueTime: TimeInterval = 0.23

    @Published private(set) var gatheringCount = 0
    @Published private(set) var playing: CheersPerformance?
    @Published private(set) var revision: UInt64 = 0
    /// The virtual glass is open on the phone.
    @Published var raising = false

    private struct Gathering {
        let id: UUID
        let closes: TimeInterval
        var guests: Set<Guest>
    }

    private var gathering: Gathering?
    private var latest: CheersPerformance?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func cheer() { join(as: .mac) }

    @discardableResult
    func join(as guest: Guest) -> UUID {
        if var gathering {
            if gathering.guests.insert(guest).inserted { publish(gathering) }
            return gathering.id
        }
        let id = UUID()
        let nextAvailable = latest.map { $0.start + Self.duration + 0.1 } ?? 0
        let closes = max(now + Self.gatherTime, nextAvailable)
        publish(Gathering(id: id, closes: closes, guests: [guest]))
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, closes - now)) { [weak self] in
            self?.finishGathering(id)
        }
        return id
    }

    func snapshot(for id: UUID) -> CheersSnapshot? {
        if let gathering, gathering.id == id {
            return CheersSnapshot(id: id, count: gathering.guests.count, phase: .gathering,
                                  startsIn: max(0, gathering.closes - now + Self.cueTime))
        }
        if let latest, latest.id == id {
            return CheersSnapshot(id: id, count: latest.count, phase: .clinking, startsIn: latest.start - now)
        }
        return nil
    }

    private func publish(_ round: Gathering) {
        gathering = round
        gatheringCount = round.guests.count
        revision &+= 1
    }

    private func finishGathering(_ id: UUID) {
        guard let gathering, gathering.id == id else { return }
        let performance = CheersPerformance(id: id, count: gathering.guests.count, start: now + Self.cueTime)
        self.gathering = nil
        latest = performance
        gatheringCount = 0
        playing = performance
        revision &+= 1
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.cueTime + Self.duration) { [weak self] in
            if self?.playing?.id == id { self?.playing = nil }
        }
    }
}

// MARK: - The glass

/// A short 台啤 glass from a 熱炒 or a KTV: thick bottom, slightly flared, cold enough to fog, with a little
/// too much foam. Real size: 6.4 cm across the top, 9.5 cm tall. The base sits at y = 0.
enum CheersGlass {
    static let height: Float = 0.095
    static let topRadius: Float = 0.032

    /// The glass, the beer and its foam, with bubbles rising. `fill` is how high the beer comes, 0–1.
    static func make(fill: Float = 0.74, seed: UInt64 = 1) -> SCNNode {
        let node = SCNNode()
        node.name = "cheers-glass"

        // The beer and its head.
        let base: Float = 0.0108
        let level = base + (height - 0.006 - base) * fill
        func inner(_ y: Float) -> Float { 0.0262 + (y - 0.012) / (height - 0.012) * (0.0306 - 0.0262) - 0.0004 }
        let beer = SCNNode(geometry: lathe([(0, base), (inner(0.012) - 0.0015, base), (inner(0.012), base + 0.0015),
                                            (inner(level), level), (0, level)]))
        beer.geometry?.firstMaterial = beerMaterial()
        beer.name = "beer"
        node.addChildNode(beer)
        let head: Float = 0.016
        let foam = SCNNode(geometry: lathe([(0, level - 0.002), (inner(level - 0.002), level - 0.002),
                                            (inner(level + head) + 0.0003, level + head),
                                            (inner(level + head) * 0.92, level + head + 0.0022),
                                            (inner(level + head) * 0.55, level + head + 0.0036),
                                            (0, level + head + 0.004)], smooth: true))
        foam.geometry?.firstMaterial = foamMaterial(seed: seed)
        foam.name = "foam"
        node.addChildNode(foam)

        // Bubbles in the beer.
        let bubbles = SCNParticleSystem()
        bubbles.birthRate = 28
        bubbles.particleLifeSpan = CGFloat((level - base) / 0.03)
        bubbles.particleLifeSpanVariation = 0.3
        bubbles.emitterShape = SCNCylinder(radius: CGFloat(inner(base) * 0.85), height: 0.002)
        bubbles.birthLocation = .volume
        bubbles.particleVelocity = 0.03
        bubbles.particleVelocityVariation = 0.01
        bubbles.emittingDirection = SCNVector3(0, 1, 0)
        bubbles.particleSize = 0.00045
        bubbles.particleSizeVariation = 0.0002
        bubbles.particleColor = CheersColor(red: 1, green: 0.9, blue: 0.65, alpha: 0.4)
        bubbles.particleImage = dot()
        bubbles.blendMode = .additive
        bubbles.isLightingEnabled = false
        bubbles.isLocal = true
        bubbles.warmupDuration = 3
        let source = SCNNode()
        source.name = "bubbles"
        source.position = SCNVector3(0, base + 0.002, 0)
        source.addParticleSystem(bubbles)
        node.addChildNode(source)

        // The glass: one closed outline turned around its axis, so the wall and the heavy base have thickness.
        let glass = SCNNode(geometry: lathe([(0, 0), (0.0268, 0), (0.0281, 0.0022), (0.0285, 0.006),
                                             (topRadius, height), (topRadius - 0.0004, height + 0.0011),
                                             (topRadius - 0.0013, height + 0.0009), (0.0306, height - 0.0004),
                                             (0.0262, 0.012), (0.0248, 0.0108), (0, 0.0108)], smooth: true))
        glass.geometry?.firstMaterial = glassMaterial(seed: seed)
        glass.renderingOrder = 10
        node.addChildNode(glass)
        return node
    }

    /// A surface made by turning an outline (radius, height) once around the y axis.
    static func lathe(_ outline: [(Float, Float)], segments: Int = 48, smooth: Bool = false) -> SCNGeometry {
        var positions: [SCNVector3] = [], normals: [SCNVector3] = [], uvs: [CGPoint] = []
        var lengths: [Float] = [0]
        for i in 1..<outline.count {
            let a = outline[i - 1], b = outline[i]
            lengths.append(lengths[i - 1] + hypot(b.0 - a.0, b.1 - a.1))
        }
        // Each point's normal in the outline's plane: across its segments, outward.
        func normal(_ i: Int) -> (Float, Float) {
            func across(_ a: (Float, Float), _ b: (Float, Float)) -> (Float, Float) {
                let dr = b.0 - a.0, dy = b.1 - a.1, length = max(1e-6, hypot(dr, dy))
                return (dy / length, -dr / length)
            }
            let before = i > 0 ? across(outline[i - 1], outline[i]) : nil
            let after = i < outline.count - 1 ? across(outline[i], outline[i + 1]) : nil
            guard smooth, let before, let after else { return after ?? before ?? (0, 1) }
            let r = before.0 + after.0, y = before.1 + after.1, length = max(1e-6, hypot(r, y))
            return (r / length, y / length)
        }
        // Without smoothing every corner is sharp: each segment gets its own two rows.
        var rows: [(point: (Float, Float), normal: (Float, Float), v: Float)] = []
        if smooth {
            for i in outline.indices { rows.append((outline[i], normal(i), lengths[i] / lengths.last!)) }
        } else {
            for i in 1..<outline.count {
                let n = normal(i - 1)
                rows.append((outline[i - 1], n, lengths[i - 1] / lengths.last!))
                rows.append((outline[i], n, lengths[i] / lengths.last!))
            }
        }
        for row in rows {
            for j in 0...segments {
                let angle = Float(j) / Float(segments) * 2 * .pi
                let c = cos(angle), s = sin(angle)
                positions.append(SCNVector3(row.point.0 * c, row.point.1, row.point.0 * s))
                normals.append(SCNVector3(row.normal.0 * c, row.normal.1, row.normal.0 * s))
                uvs.append(CGPoint(x: Double(j) / Double(segments), y: Double(row.v)))
            }
        }
        var indices: [UInt32] = []
        let stride = UInt32(segments + 1)
        let pairs = smooth ? Array(0..<(rows.count - 1)) : Array(Swift.stride(from: 0, to: rows.count, by: 2))
        for r in pairs {
            for j in 0..<UInt32(segments) {
                let a = UInt32(r) * stride + j, b = a + stride
                indices += [a, b, a + 1, b, b + 1, a + 1]  // Counterclockwise from outside.
            }
        }
        return SCNGeometry(sources: [SCNGeometrySource(vertices: positions), SCNGeometrySource(normals: normals),
                                     SCNGeometrySource(textureCoordinates: uvs)],
                           elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
    }

    // MARK: Materials

    private static func glassMaterial(seed: UInt64) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        // Clear glass shows almost only what it reflects, added over what's behind it.
        m.diffuse.contents = CheersColor(red: 0.03, green: 0.035, blue: 0.033, alpha: 1)
        m.metalness.contents = 0.0
        m.roughness.contents = 0.06
        m.normal.contents = condensation(seed: seed)
        m.normal.intensity = 0.55
        m.normal.wrapS = .repeat
        m.normal.wrapT = .repeat
        m.normal.contentsTransform = SCNMatrix4MakeScale(3, 1, 1)
        m.blendMode = .add
        m.isDoubleSided = true
        m.writesToDepthBuffer = false
        return m
    }

    private static func beerMaterial() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = gradient([(0.3, 0.1, 0.0), (0.58, 0.28, 0.02), (0.72, 0.4, 0.05)])
        m.emission.contents = gradient([(0.3, 0.11, 0.01), (0.55, 0.27, 0.03), (0.7, 0.42, 0.08)])
        m.emission.intensity = 0.22
        m.roughness.contents = 0.12
        // Light goes through more beer at the edges, so they're darker and deeper; the middle glows.
        m.shaderModifiers = [.fragment: """
            float facing = saturate(dot(_surface.normal, _surface.view));
            _output.color.rgb *= mix(0.28, 1.2, pow(facing, 0.8));
            """]
        m.isDoubleSided = true
        return m
    }

    private static func foamMaterial(seed: UInt64) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = foam(seed: seed)
        m.emission.contents = CheersColor(red: 0.1, green: 0.085, blue: 0.06, alpha: 1)
        m.roughness.contents = 0.75
        m.isDoubleSided = true
        return m
    }

    // MARK: Pictures

    static func picture(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(context)
        return context.makeImage()!
    }

    private static func color(_ c: (Double, Double, Double), _ a: Double = 1) -> CGColor {
        CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: a)
    }

    /// Bottom to top.
    private static func gradient(_ colors: [(Double, Double, Double)]) -> CGImage {
        picture(4, 128) { context in
            let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                               colors: colors.map { color($0) } as CFArray, locations: nil)!
            // Texture rows run top-down in v, and the beer's outline starts at the bottom.
            context.drawLinearGradient(g, start: CGPoint(x: 0, y: 128), end: .zero, options: [])
        }
    }

    /// A soft white dot, for bubbles and drops.
    static func dot() -> CGImage {
        picture(32, 32) { context in
            let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                               colors: [color((1, 1, 1)), color((1, 1, 1), 0.6), color((1, 1, 1), 0)] as CFArray,
                               locations: [0, 0.5, 1])!
            context.drawRadialGradient(g, startCenter: CGPoint(x: 16, y: 16), startRadius: 0,
                                       endCenter: CGPoint(x: 16, y: 16), endRadius: 16, options: [])
        }
    }

    /// Foam: cream, crowded with small bubbles.
    private static func foam(seed: UInt64) -> CGImage {
        var dice = Dice(state: seed &* 7919)
        return picture(256, 64) { context in
            context.setFillColor(color((0.94, 0.9, 0.8)))
            context.fill(CGRect(x: 0, y: 0, width: 256, height: 64))
            for _ in 0..<700 {
                let x = Double.random(in: 0..<256, using: &dice), y = Double.random(in: 0..<64, using: &dice)
                let r = pow(Double.random(in: 0.2..<1, using: &dice), 2.5) * 4
                context.setFillColor(color((0.72, 0.64, 0.5), 0.5))
                context.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
                context.setFillColor(color((1, 0.99, 0.95), 0.9))
                context.fillEllipse(in: CGRect(x: x - r * 0.7, y: y - r * 0.2, width: r * 0.8, height: r * 0.8))
            }
        }
    }

    /// A normal map of fine drops of water fogging the outside of a cold glass.
    private static func condensation(seed: UInt64) -> CGImage {
        let size = 256
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for i in 0..<(size * size) { pixels[i * 4] = 128; pixels[i * 4 + 1] = 128; pixels[i * 4 + 2] = 255; pixels[i * 4 + 3] = 255 }
        var dice = Dice(state: seed &* 104_729)
        for n in 0..<900 {
            let cx = Double.random(in: 0..<Double(size), using: &dice), cy = Double.random(in: 0..<Double(size), using: &dice)
            // Mostly a fine mist, with a few bigger drops.
            let r = n < 60 ? Double.random(in: 3..<6.5, using: &dice) : Double.random(in: 0.8..<2.2, using: &dice)
            let reach = Int(r.rounded(.up))
            for dy in -reach...reach {
                for dx in -reach...reach {
                    let nx = Double(dx) / r, ny = Double(dy) / r, d2 = nx * nx + ny * ny
                    guard d2 < 1 else { continue }
                    let nz = sqrt(1 - d2)
                    let px = (Int(cx) + dx + size) % size, py = (Int(cy) + dy + size) % size
                    let i = (py * size + px) * 4
                    pixels[i] = UInt8(max(0, min(255, 128 + nx * 127)))
                    pixels[i + 1] = UInt8(max(0, min(255, 128 - ny * 127)))
                    pixels[i + 2] = UInt8(max(0, min(255, 128 + nz * 127)))
                }
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }

    /// What the glass reflects: a dim room at night with a warm lamp, the TV's glow, a window and colored party lights.
    static func surroundings() -> CGImage {
        picture(512, 256) { context in
            let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                               colors: [color((0.05, 0.035, 0.03)), color((0.2, 0.13, 0.09)), color((0.03, 0.025, 0.03))] as CFArray,
                               locations: [0, 0.52, 1])!
            context.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: 256), options: [])
            func blob(_ rect: CGRect, _ c: (Double, Double, Double), _ a: Double = 1) {
                context.setFillColor(color(c, a))
                context.fillEllipse(in: rect)
            }
            context.setFillColor(color((0.75, 0.85, 1), 0.9))
            context.fill(CGRect(x: 236, y: 110, width: 48, height: 34))          // The TV.
            context.setFillColor(color((1, 0.78, 0.5), 0.85))
            context.fill(CGRect(x: 60, y: 96, width: 30, height: 60))            // The hallway door.
            context.setFillColor(color((0.5, 0.6, 0.75), 0.5))
            context.fill(CGRect(x: 400, y: 100, width: 56, height: 46))          // The window.
            blob(CGRect(x: 150, y: 168, width: 26, height: 20), (1, 0.75, 0.42))  // The lamp.
            blob(CGRect(x: 330, y: 160, width: 40, height: 14), (1, 0.4, 0.5), 0.7)  // Pink party light.
            blob(CGRect(x: 0, y: 150, width: 34, height: 12), (0.3, 0.9, 0.85), 0.6) // Teal.
            blob(CGRect(x: 490, y: 150, width: 22, height: 12), (0.3, 0.9, 0.85), 0.6)
        }
    }

    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}

// MARK: - The sound

/// The clink, made here rather than recorded: each glass rings at a few high, unevenly spaced pitches that
/// die away fast, with a tiny tick where they touch. Two glasses never ring quite alike.
enum ClinkSound {
    private static var player: AVAudioPlayer?

    /// Plays a clink of `glasses` glasses after `delay` seconds.
    static func play(glasses: Int = 3, after delay: TimeInterval = 0, volume: Float = 0.8) {
        guard let player = try? AVAudioPlayer(data: wav(glasses: glasses)) else { return }
        self.player = player
        player.volume = volume
        player.prepareToPlay()
        player.play(atTime: player.deviceCurrentTime + delay)
    }

    static func wav(glasses: Int) -> Data {
        let rate = 44_100.0, seconds = 1.2
        var samples = [Float](repeating: 0, count: Int(rate * seconds))
        var dice = CheersGlass.Dice(state: UInt64(Date().timeIntervalSince1970 * 1000))
        let voices = min(10, max(1, glasses))
        let gain = 0.23 / sqrt(Double(voices))
        for glass in 0..<voices {
            let start = glass == 0 ? 0 : Int(rate * (Double(glass) * Double.random(in: 0.005..<0.011, using: &dice)))
            let pitch = Double.random(in: 0.93..<1.08, using: &dice) * (glass == 0 ? 1 : 1.05)
            let loud = glass == 0 ? 1.0 : Double.random(in: 0.5..<0.85, using: &dice)
            // A small thick glass: a strong ring near 2.9 kHz and fainter ones above it.
            let modes: [(f: Double, a: Double, decay: Double)] = [(2_870, 1, 0.32), (4_610, 0.55, 0.22),
                                                                  (6_930, 0.32, 0.14), (9_420, 0.18, 0.08),
                                                                  (1_520, 0.12, 0.1)]
            let phases = modes.map { _ in Double.random(in: 0..<(2 * .pi), using: &dice) }
            for i in start..<samples.count {
                let t = Double(i - start) / rate
                var s = 0.0
                for (index, mode) in modes.enumerated() {
                    s += mode.a * exp(-t / mode.decay) * sin(2 * .pi * mode.f * pitch * t + phases[index])
                }
                // The tick of glass on glass.
                if t < 0.003 { s += Double.random(in: -1..<1, using: &dice) * (1 - t / 0.003) * 0.9 }
                samples[i] += Float(s * loud * gain * min(1, t / 0.0006))
            }
        }
        var data = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); add(UInt32(36 + bytes))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); add(UInt32(16)); add(UInt16(1)); add(UInt16(1))
        add(UInt32(rate)); add(UInt32(rate * 2)); add(UInt16(2)); add(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); add(UInt32(bytes))
        for sample in samples { add(Int16(max(-1, min(1, sample)) * 32_000)) }
        return data
    }
}
