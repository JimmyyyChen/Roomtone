import CoreMotion
import SwiftUI
import UIKit

/// How the phone is tilted away from the way you usually hold it, from −1 to 1 each way.
/// It moves the remote a little in 3D, slides the light across it, and shifts the room behind it.
@MainActor
final class Tilt: ObservableObject {
    static let shared = Tilt()

    @Published private(set) var x: Double = 0
    @Published private(set) var y: Double = 0
    private let manager = CMMotionManager()
    private var rest: (roll: Double, pitch: Double)?
    private var running = false

    func start() {
        guard !running, manager.isDeviceMotionAvailable else { return }
        running = true
        manager.deviceMotionUpdateInterval = 1 / 30
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let attitude = motion?.attitude else { return }
            MainActor.assumeIsolated { self?.update(roll: attitude.roll, pitch: attitude.pitch) }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        manager.stopDeviceMotionUpdates()
        rest = nil
        x = 0
        y = 0
    }

    private func update(roll: Double, pitch: Double) {
        var rest = self.rest ?? (roll, pitch)
        // Slowly settle on how the phone is being held, so only the moves show.
        rest.roll += (roll - rest.roll) * 0.02
        rest.pitch += (pitch - rest.pitch) * 0.02
        self.rest = rest
        let targetX = max(-1, min(1, (roll - rest.roll) / 0.3))
        let targetY = max(-1, min(1, (pitch - rest.pitch) / 0.3))
        let nextX = x + (targetX - x) * 0.3
        let nextY = y + (targetY - y) * 0.3
        if abs(nextX - x) > 0.003 || abs(nextY - y) > 0.003 {
            x = nextX
            y = nextY
        }
    }
}

/// Turns its content a few degrees with the phone's tilt, like an object held in your hand.
struct TiltStage<Content: View>: View {
    @ObservedObject private var tilt = Tilt.shared
    var degrees: Double = 5
    let content: Content

    init(degrees: Double = 5, @ViewBuilder content: () -> Content) {
        self.degrees = degrees
        self.content = content()
    }

    var body: some View {
        content
            .rotation3DEffect(.degrees(-tilt.y * degrees), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
            .rotation3DEffect(.degrees(tilt.x * degrees), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
    }
}

/// A soft light on the plastic that slides as the phone tilts.
struct Sheen: View {
    @ObservedObject private var tilt = Tilt.shared
    var strength: Double = 0.16

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            RadialGradient(colors: [.white.opacity(strength), .white.opacity(strength * 0.35), .clear],
                           center: UnitPoint(x: 0.3 - tilt.x * 0.45, y: 0.18 - tilt.y * 0.3),
                           startRadius: 0, endRadius: max(size.width, size.height) * 0.75)
        }
        .blendMode(.screen)
        .allowsHitTesting(false)
    }
}

/// The side of the remote's body, seen below and behind its face.
struct BodyEdge: View {
    @ObservedObject private var tilt = Tilt.shared
    let radius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(LinearGradient(colors: [Color(white: 0.11), Color(white: 0.035)], startPoint: .top, endPoint: .bottom))
            .offset(x: -tilt.x * 4, y: 7 - tilt.y * 3)
            .shadow(color: .black.opacity(0.75), radius: 14, x: -tilt.x * 8, y: 14 - tilt.y * 6)
            .allowsHitTesting(false)
    }
}

/// The living room at night behind the phone: warm lamps and street lights, out of focus.
/// They move against the tilt, more than the remote does, so the remote seems to float in front.
struct RoomBokeh: View {
    @ObservedObject private var tilt = Tilt.shared

    private static let lights: [(x: Double, y: Double, r: Double, color: Color, alpha: Double)] = [
        (0.12, 0.10, 0.22, Color(red: 1, green: 0.62, blue: 0.28), 0.32),
        (0.86, 0.18, 0.16, Color(red: 1, green: 0.74, blue: 0.42), 0.22),
        (0.74, 0.62, 0.26, Color(red: 0.95, green: 0.45, blue: 0.22), 0.18),
        (0.18, 0.74, 0.18, Color(red: 1, green: 0.82, blue: 0.55), 0.14),
        (0.50, 0.96, 0.30, Color(red: 0.85, green: 0.38, blue: 0.20), 0.18),
        (0.95, 0.88, 0.12, Color(red: 0.55, green: 0.75, blue: 0.85), 0.12),
    ]

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                LinearGradient(colors: [Color(red: 0.10, green: 0.065, blue: 0.045), Color(red: 0.04, green: 0.028, blue: 0.024)],
                               startPoint: .top, endPoint: .bottom)
                ForEach(Self.lights.indices, id: \.self) { index in
                    let light = Self.lights[index]
                    let d = light.r * size.width * 2
                    Circle()
                        .fill(RadialGradient(colors: [light.color.opacity(light.alpha), light.color.opacity(light.alpha * 0.4), .clear],
                                             center: .center, startRadius: 0, endRadius: d / 2))
                        .frame(width: d, height: d)
                        .position(x: light.x * size.width - tilt.x * 26, y: light.y * size.height - tilt.y * 20)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Moving film grain and dark corners over everything, like the Mac's room.
struct FilmGrain: View {
    private static let grain: UIImage = {
        let size = 160
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        var seed: UInt64 = 0x2005_0F11
        for i in 0..<(size * size) {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let v = UInt8(truncatingIfNeeded: seed >> 56)
            pixels[i * 4] = v
            pixels[i * 4 + 1] = v
            pixels[i * 4 + 2] = v
            pixels[i * 4 + 3] = 255
        }
        let space = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: &pixels, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        return UIImage(cgImage: context.makeImage()!, scale: 2, orientation: .up)
    }()

    var body: some View {
        ZStack {
            TimelineView(.animation(minimumInterval: 1 / 12)) { timeline in
                let tick = Int(timeline.date.timeIntervalSinceReferenceDate * 12)
                let dx = CGFloat((tick &* 37) % 80), dy = CGFloat((tick &* 53) % 80)
                Image(uiImage: Self.grain)
                    .resizable(resizingMode: .tile)
                    .padding(-80)
                    .offset(x: -dx, y: -dy)
                    .blendMode(.overlay)
                    .opacity(0.22)
            }
            RadialGradient(colors: [.clear, .clear, .black.opacity(0.38)], center: .center, startRadius: 0, endRadius: 620)
                .blendMode(.multiply)
            Color(red: 1, green: 0.62, blue: 0.3).opacity(0.035).blendMode(.overlay)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .clipped()
    }
}
