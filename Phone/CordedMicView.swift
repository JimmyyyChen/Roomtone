import SwiftUI
import SceneKit
import UIKit

/// The phone as an old corded karaoke mic: a silver mesh ball that glows from inside when you sing,
/// a black handle with an ON/OFF switch, and a coiled cord.
///
/// It's drawn upside down, so the ball sits at the phone's bottom edge, where its microphone is:
/// turn the phone over and hold it like a mic, and everything reads the right way up.
struct CordedMicView: View {
    @ObservedObject var client: MicClient
    let flip: () -> Void

    @State private var hint: String?
    @ObservedObject private var tilt = Tilt.shared

    private var paired: Bool { client.state == .ready || client.state == .live }
    private var on: Bool { client.state == .live || client.permissionPending }
    private var level: Double { client.state == .live ? min(1, client.meter * 1.25) : 0 }

    var body: some View {
        // Laid out in the safe area and turned around its middle, the same middle the flip turns around.
        // Turned over, this view's top sits just above the home bar and its bottom just below the camera.
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            ZStack(alignment: .top) {
                model
                    .accessibilityElement()
                    .accessibilityLabel(tr("麥克風開關", "Microphone switch"))
                    .accessibilityValue(on ? tr("開", "On") : tr("關", "Off"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { set(!on) }
                // Which end to sing into: the phone's own microphone is right past the ball.
                Text(tr("▲ 對著這端唱 ▲", "▲ SING INTO THIS END ▲"))
                    .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                    .foregroundStyle(MicColor.print.opacity(0.55))
                    .padding(.top, 6)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                VStack {
                    Spacer()
                    panel
                }
                .padding(.bottom, 4)
            }
            .frame(width: width, height: height)
            .rotationEffect(.degrees(180))
        }
        .background {
            GeometryReader { proxy in backdrop(ball: min(proxy.size.width * 0.6, proxy.size.height * 0.3)) }
                .ignoresSafeArea()
        }
        .background(MicColor.night.ignoresSafeArea())
        .statusBarHidden()
    }

    @ViewBuilder
    private var model: some View {
        #if ROOMTONE_DEMO
        if ProcessInfo.processInfo.arguments.contains("-RoomtoneDemoSing") {
            // Screenshots only: a voice that swells and fades, so the glow shows without a real mic.
            TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let voice = max(0, 0.55 + 0.35 * sin(t * 2.1) + 0.15 * sin(t * 7.3))
                MicModelView(on: true, live: true, level: min(1, voice), tiltX: tilt.x, tiltY: tilt.y, toggle: set)
            }
        } else {
            MicModelView(on: on, live: client.state == .live, level: level, tiltX: tilt.x, tiltY: tilt.y, toggle: set)
        }
        #else
        MicModelView(on: on, live: client.state == .live, level: level, tiltX: tilt.x, tiltY: tilt.y, toggle: set)
        #endif
    }

    private func backdrop(ball: CGFloat) -> some View {
        ZStack {
            RoomBokeh()
            RadialGradient(colors: [Color(red: 0.32, green: 0.18, blue: 0.10).opacity(0.75 + level * 0.25), .clear],
                           center: UnitPoint(x: 0.5, y: 0.84), startRadius: 0, endRadius: ball * 1.5)
            FilmSpecks()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private var macMuted: Bool { client.mixer?.muted == true }

    /// What the mic is doing, the Mac's mute, and the way back to the remote, on a dark card over the cord.
    private var panel: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Circle()
                    .fill(client.state == .live ? (macMuted ? MicColor.amber : MicColor.led) : Color(white: 0.3))
                    .frame(width: 9, height: 9)
                    .shadow(color: client.state == .live ? MicColor.led : .clear, radius: 5)
                Text(status)
                    .font(.system(size: 17, weight: .heavy, design: .monospaced))
                    .foregroundStyle(on ? MicColor.amber : MicColor.print)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                Button(action: flip) {
                    Label(tr("遙控器", "Remote"), systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 13, weight: .bold))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .foregroundStyle(MicColor.print)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                        .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("回到遙控器", "Back to the remote"))
            }
            if let detail = hint ?? detail {
                Text(detail)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(MicColor.print.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if client.state == .live, macMuted {
                // The Mac is holding the voice back: one tap here lets the room hear it again.
                Button {
                    KeyFeel.switchClick()
                    client.setMixerLevel(.muteOutput, 0)
                } label: {
                    Label(tr("Mac 靜音中 · 點這裡解除", "Muted on the Mac · Tap to unmute"), systemImage: "speaker.slash.fill")
                        .font(.system(size: 14, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .foregroundStyle(.black)
                        .background(RoundedRectangle(cornerRadius: 10).fill(MicColor.amber))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.72)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.1), lineWidth: 1))
        .padding(.horizontal, 16)
    }

    private var status: String {
        let state = stateText
        guard let number = client.micNumber else { return state }
        return tr("麥克風 \(number) · ", "MIC \(number) · ") + state
    }

    private var stateText: String {
        switch client.state {
        case .live: macMuted ? tr("收音中 · Mac 靜音", "ON · MAC MUTED") : tr("收音中 ON AIR", "ON AIR")
        case .ready: client.permissionPending ? tr("正在開啟…", "TURNING ON…") : tr("麥克風已關閉", "Mic off")
        case .searching, .connecting: tr("正在連線…", "FINDING ROOM…")
        case .idle, .issue: tr("未連線", "Not connected")
        }
    }

    private var detail: String? {
        switch client.state {
        case .live:
            if macMuted { return tr("大家聽不到你的聲音。", "The room can't hear you right now.") }
            if let song = client.songs?.current { return "▶ " + song.title(in: client.library ?? []) }
            return tr("要靜音就把開關推到「關」，或點一下麥克風頭。", "To mute, slide the switch to OFF or tap the mic head.")
        case .ready: return tr("把開關推到「開」或點麥克風頭就能唱。", "Slide the switch to ON, or tap the mic head, to sing.")
        case .searching, .connecting: return tr("請保持 Mac 上的 Roomtone 開啟。", "Keep Roomtone open on the Mac.")
        case .idle: return tr("回到遙控器以連接 Mac。", "Flip to the remote to join a room.")
        case .issue(let message): return message
        }
    }

    private func set(_ wantOn: Bool) {
        guard wantOn != on else { return }
        guard paired else {
            show(tr("請先回到遙控器連線。", "Go to the remote to pair first."))
            return
        }
        KeyFeel.switchClick()
        if wantOn {
            client.toggleMic()
        } else {
            client.mute()
        }
    }

    private func show(_ text: String) {
        hint = text
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if hint == text { hint = nil }
        }
    }
}

private enum MicColor {
    static let night = Color(red: 0.06, green: 0.04, blue: 0.035)
    static let amber = Color(red: 1, green: 0.68, blue: 0.32)
    static let print = Color(red: 0.92, green: 0.88, blue: 0.8)
    static let led = Color(red: 1, green: 0.27, blue: 0.2)
}

/// A few still specks of dust, like an old photo.
private struct FilmSpecks: View {
    var body: some View {
        Canvas { context, size in
            var seed: UInt64 = 0x5EED_2005
            func next() -> Double {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Double(seed >> 33) / Double(1 << 31)
            }
            for _ in 0..<1800 {
                let rect = CGRect(x: next() * size.width, y: next() * size.height, width: 1.2, height: 1.2)
                context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.02 + next() * 0.035)))
            }
        }
    }
}

// MARK: - The mic in 3D

/// The corded mic as a real 3D object (SceneKit): a woven steel mesh ball that lets light out of its holes
/// while you sing, a chrome collar, a matte black handle with a sliding ON/OFF switch, and a coiled cord.
/// It's lit like the KTV room, so the chrome picks up the amber lamps and the pink and teal party lights.
/// Tap the ball or the switch, or slide the switch, to turn the mic on and off.
struct MicModelView: UIViewRepresentable {
    var on: Bool
    var live: Bool
    var level: Double
    var tiltX: Double
    var tiltY: Double
    let toggle: (Bool) -> Void

    func makeCoordinator() -> MicRig { MicRig() }

    func makeUIView(context: Context) -> SCNView {
        let rig = context.coordinator
        let view = MicSCNView(frame: .zero, options: nil)
        view.scene = rig.scene
        view.pointOfView = rig.camera
        view.backgroundColor = .clear
        view.isOpaque = false
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 30
        view.rendersContinuously = false
        view.isUserInteractionEnabled = true
        view.onLayout = { [weak rig] size in rig?.fit(size) }
        view.addGestureRecognizer(UITapGestureRecognizer(target: rig, action: #selector(MicRig.tapped(_:))))
        let pan = UIPanGestureRecognizer(target: rig, action: #selector(MicRig.panned(_:)))
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let rig = context.coordinator
        rig.toggle = toggle
        rig.update(on: on, live: live, level: level, tiltX: tiltX, tiltY: tiltY)
    }
}

final class MicSCNView: SCNView {
    var onLayout: ((CGSize) -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?(bounds.size)
    }
}

/// Builds the mic and moves its parts. Sizes are in centimeters, roughly a real karaoke mic.
@MainActor
final class MicRig: NSObject {
    let scene = SCNScene()
    let camera = SCNNode()
    private let mic = SCNNode()
    private let knob = SCNNode()
    private let mesh = SCNMaterial()
    private let led = SCNMaterial()
    private let spill = SCNNode()
    private var on = false
    private var dragging = false
    var toggle: ((Bool) -> Void)?

    static let ball: CGFloat = 2.6
    static let handleLength: CGFloat = 10.5
    static let handleTop: CGFloat = 1.42
    static let handleBottom: CGFloat = 0.92
    /// Where the handle starts, below the ball's middle.
    static let handleStart: CGFloat = -3.0
    static let switchY: CGFloat = -5.3
    static let knobTravel: Float = 0.42

    override init() {
        super.init()
        build()
    }

    // MARK: Building

    private func build() {
        scene.background.contents = nil
        scene.lightingEnvironment.contents = Self.roomEnvironment()
        scene.lightingEnvironment.intensity = 1.8

        let cam = SCNCamera()
        cam.projectionDirection = .horizontal
        cam.fieldOfView = 20
        cam.zNear = 1
        cam.zFar = 200
        cam.wantsHDR = true
        cam.bloomIntensity = 0.9
        cam.bloomThreshold = 0.85
        cam.bloomBlurRadius = 10
        cam.wantsExposureAdaptation = false
        cam.exposureOffset = 0
        cam.vignettingIntensity = 0.35
        cam.vignettingPower = 0.8
        camera.camera = cam
        camera.position = SCNVector3(0, -6, 28)
        scene.rootNode.addChildNode(camera)

        // A warm lamp up front on the left, and the party lights behind.
        light(.directional, color: UIColor(red: 1, green: 0.84, blue: 0.66, alpha: 1), intensity: 900,
              angles: SCNVector3(-0.55, -0.6, 0))
        light(.directional, color: UIColor(red: 1, green: 0.42, blue: 0.66, alpha: 1), intensity: 260,
              angles: SCNVector3(-0.2, 2.5, 0))
        light(.directional, color: UIColor(red: 0.36, green: 0.86, blue: 0.95, alpha: 1), intensity: 260,
              angles: SCNVector3(0.1, -2.4, 0))

        mic.eulerAngles = SCNVector3(0.1, 0.32, 0)
        scene.rootNode.addChildNode(mic)

        addHead()
        addHandle()
        addSwitch()
        addCord()
    }

    private func light(_ type: SCNLight.LightType, color: UIColor, intensity: CGFloat, angles: SCNVector3) {
        let light = SCNLight()
        light.type = type
        light.color = color
        light.intensity = intensity
        let node = SCNNode()
        node.light = light
        node.eulerAngles = angles
        scene.rootNode.addChildNode(node)
    }

    private static func chrome(roughness: CGFloat = 0.16) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = UIColor(white: 0.9, alpha: 1)
        m.metalness.contents = 1.0
        m.roughness.contents = roughness
        return m
    }

    private static func plastic(_ white: CGFloat, roughness: CGFloat, coat: CGFloat = 0.25) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = UIColor(white: white, alpha: 1)
        m.metalness.contents = 0.0
        m.roughness.contents = roughness
        m.clearCoat.contents = coat
        m.clearCoatRoughness.contents = 0.35
        return m
    }

    private func addHead() {
        let ball = SCNSphere(radius: Self.ball)
        ball.segmentCount = 120
        let tiles = Self.meshTiles()
        mesh.lightingModel = .physicallyBased
        for (property, image) in [(mesh.diffuse, tiles.color), (mesh.metalness, tiles.metal),
                                  (mesh.normal, tiles.height), (mesh.emission, tiles.holes)] {
            property.contents = image
            property.wrapS = .repeat
            property.wrapT = .repeat
            property.contentsTransform = SCNMatrix4MakeScale(28, 14, 1)
            property.mipFilter = .linear
            property.minificationFilter = .linear
            property.maxAnisotropy = 8
        }
        mesh.roughness.contents = 0.34
        mesh.normal.intensity = 0.9
        mesh.emission.intensity = 0
        ball.firstMaterial = mesh
        let head = SCNNode(geometry: ball)
        head.name = "head"
        // The mesh's seams (its poles) point back and down, out of sight.
        head.eulerAngles = SCNVector3(-0.5, 0, 0)
        mic.addChildNode(head)

        // A dark felt ball inside, so the mesh holes look deep.
        let inner = SCNSphere(radius: Self.ball * 0.93)
        let felt = SCNMaterial()
        felt.lightingModel = .physicallyBased
        felt.diffuse.contents = UIColor(white: 0.02, alpha: 1)
        felt.roughness.contents = 1
        inner.firstMaterial = felt
        mic.addChildNode(SCNNode(geometry: inner))

        // The warm light that spills onto the collar while you sing.
        let glow = SCNLight()
        glow.type = .omni
        glow.color = UIColor(red: 1, green: 0.62, blue: 0.3, alpha: 1)
        glow.intensity = 0
        glow.attenuationStartDistance = 1
        glow.attenuationEndDistance = 7
        spill.light = glow
        spill.position = SCNVector3(0, -1.6, 1.8)
        mic.addChildNode(spill)

        // A chrome ring where the ball screws onto the collar.
        let ring = SCNTorus(ringRadius: 1.62, pipeRadius: 0.13)
        ring.firstMaterial = Self.chrome(roughness: 0.12)
        let ringNode = SCNNode(geometry: ring)
        ringNode.position = SCNVector3(0, -2.08, 0)
        mic.addChildNode(ringNode)

        let collar = SCNCylinder(radius: 1.5, height: 0.95)
        collar.radialSegmentCount = 96
        collar.firstMaterial = Self.chrome(roughness: 0.2)
        let collarNode = SCNNode(geometry: collar)
        collarNode.position = SCNVector3(0, -2.6, 0)
        mic.addChildNode(collarNode)

        // The thin red stripe on the collar.
        let stripe = SCNCylinder(radius: 1.515, height: 0.13)
        stripe.radialSegmentCount = 96
        let red = Self.plastic(0, roughness: 0.3, coat: 0.6)
        red.diffuse.contents = UIColor(red: 0.62, green: 0.1, blue: 0.08, alpha: 1)
        stripe.firstMaterial = red
        let stripeNode = SCNNode(geometry: stripe)
        stripeNode.position = SCNVector3(0, -2.78, 0)
        mic.addChildNode(stripeNode)
    }

    private func addHandle() {
        let cone = SCNCone(topRadius: Self.handleTop, bottomRadius: Self.handleBottom, height: Self.handleLength)
        cone.radialSegmentCount = 96
        let body = Self.plastic(1, roughness: 0.48, coat: 0.3)
        body.diffuse.contents = Self.handleSkin()
        body.normal.contents = Self.handleGrooves()
        body.normal.intensity = 0.7
        cone.firstMaterial = body
        let handle = SCNNode(geometry: cone)
        handle.name = "handle"
        handle.position = SCNVector3(0, Float(Self.handleStart - Self.handleLength / 2), 0)
        mic.addChildNode(handle)

        // The rounded end and the rubber sleeve the cord comes out of.
        let end = SCNSphere(radius: Self.handleBottom)
        end.segmentCount = 64
        end.firstMaterial = Self.plastic(0.05, roughness: 0.48, coat: 0.3)
        let endNode = SCNNode(geometry: end)
        endNode.scale = SCNVector3(1, 0.38, 1)
        endNode.position = SCNVector3(0, Float(Self.handleStart - Self.handleLength), 0)
        mic.addChildNode(endNode)

        let sleeve = SCNCone(topRadius: 0.42, bottomRadius: 0.24, height: 1.5)
        sleeve.radialSegmentCount = 48
        sleeve.firstMaterial = Self.plastic(0.03, roughness: 0.7, coat: 0)
        let sleeveNode = SCNNode(geometry: sleeve)
        sleeveNode.position = SCNVector3(0, Float(Self.handleStart - Self.handleLength) - 0.95, 0)
        mic.addChildNode(sleeveNode)
    }

    /// The handle's radius at a height.
    private static func radius(at y: CGFloat) -> CGFloat {
        let t = (handleStart - y) / handleLength
        return handleTop + (handleBottom - handleTop) * t
    }

    private func addSwitch() {
        let y = Self.switchY
        let r = Self.radius(at: y)
        let lean = Float(atan((Self.handleTop - Self.handleBottom) / Self.handleLength))

        let mount = SCNNode()
        mount.position = SCNVector3(0, Float(y), Float(r))
        mount.eulerAngles = SCNVector3(lean, 0, 0)
        mic.addChildNode(mount)

        // The slot, sunk into the handle.
        let slot = SCNBox(width: 0.62, height: 1.6, length: 0.3, chamferRadius: 0.12)
        let slotMat = Self.plastic(0.012, roughness: 0.6, coat: 0)
        slot.firstMaterial = slotMat
        let slotNode = SCNNode(geometry: slot)
        slotNode.name = "switch"
        slotNode.position = SCNVector3(0, 0, -0.08)
        mount.addChildNode(slotNode)

        // The silver knob, with ridges to push with your thumb.
        let cap = SCNBox(width: 0.5, height: 0.68, length: 0.34, chamferRadius: 0.1)
        cap.firstMaterial = Self.chrome(roughness: 0.32)
        knob.geometry = cap
        knob.name = "switch"
        knob.position = SCNVector3(0, -Self.knobTravel, 0.06)
        mount.addChildNode(knob)
        for index in 0..<4 {
            let ridge = SCNBox(width: 0.42, height: 0.035, length: 0.04, chamferRadius: 0.01)
            ridge.firstMaterial = Self.plastic(0.08, roughness: 0.5)
            let ridgeNode = SCNNode(geometry: ridge)
            ridgeNode.name = "switch"
            ridgeNode.position = SCNVector3(0, -0.18 + Float(index) * 0.12, 0.17)
            knob.addChildNode(ridgeNode)
        }

        // The red light beside the switch.
        let bulb = SCNSphere(radius: 0.09)
        led.lightingModel = .physicallyBased
        led.diffuse.contents = UIColor(red: 0.3, green: 0.03, blue: 0.02, alpha: 1)
        led.roughness.contents = 0.15
        led.emission.contents = UIColor(red: 1, green: 0.18, blue: 0.1, alpha: 1)
        led.emission.intensity = 0
        bulb.firstMaterial = led
        let bulbNode = SCNNode(geometry: bulb)
        let x: CGFloat = -0.66
        bulbNode.position = SCNVector3(Float(x), Float(y) + 0.45, Float((r * r - x * x).squareRoot()))
        mic.addChildNode(bulbNode)
    }

    /// A coiled cord running from the end of the handle off the screen.
    private func addCord() {
        let start = Float(Self.handleStart - Self.handleLength) - 1.7
        let length: Float = 30
        let coil: Float = 0.5, pitch: Float = 0.3, tube: Float = 0.12
        let steps = Int(length / pitch * 22)
        let sides = 10
        var centers: [SIMD3<Float>] = []
        for i in 0...steps {
            let s = Float(i) / Float(steps) * length
            let theta = s / pitch * 2 * .pi
            // The coil sags and sways a little as it hangs.
            let axis = SIMD3<Float>(sin(s * 0.11) * 1.4 + s * 0.02, start - s, -s * 0.08)
            let fade = min(1, s / 0.6)
            centers.append(axis + SIMD3<Float>(cos(theta) * coil * fade, 0, sin(theta) * coil * fade))
        }
        var positions: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var indices: [UInt32] = []
        let up = SIMD3<Float>(0, 1, 0)
        for i in 0..<centers.count {
            let a = centers[max(0, i - 1)], b = centers[min(centers.count - 1, i + 1)]
            let tangent = simd_normalize(b - a)
            var n = simd_cross(tangent, up)
            if simd_length(n) < 0.001 { n = SIMD3<Float>(1, 0, 0) }
            n = simd_normalize(n)
            let bn = simd_cross(n, tangent)
            for j in 0..<sides {
                let phi = Float(j) / Float(sides) * 2 * .pi
                let dir = n * cos(phi) + bn * sin(phi)
                let p = centers[i] + dir * tube
                positions.append(SCNVector3(p.x, p.y, p.z))
                normals.append(SCNVector3(dir.x, dir.y, dir.z))
            }
        }
        for i in 0..<(centers.count - 1) {
            for j in 0..<sides {
                let a = UInt32(i * sides + j), b = UInt32(i * sides + (j + 1) % sides)
                let c = a + UInt32(sides), d = b + UInt32(sides)
                indices += [a, c, b, b, c, d]
            }
        }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: positions), SCNGeometrySource(normals: normals)],
                                   elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        geometry.firstMaterial = Self.plastic(0.03, roughness: 0.3, coat: 0.5)
        mic.addChildNode(SCNNode(geometry: geometry))
    }

    // MARK: Moving

    /// Frames the ball near the top with room for the words above it, the handle below, and the cord running off.
    func fit(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let halfWidth: Float = 5.2
        let fov = Float(20) * .pi / 180
        let distance = halfWidth / tan(fov / 2)
        let halfHeight = halfWidth * Float(size.height / size.width)
        let top = Float(Self.ball) + 1.0
        camera.position = SCNVector3(0, top - halfHeight, distance)
    }

    func update(on: Bool, live: Bool, level: Double, tiltX: Double, tiltY: Double) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        mic.eulerAngles = SCNVector3(Float(0.1 - tiltY * 0.14), Float(0.32 + tiltX * 0.22), Float(tiltX * 0.03))
        let glow = live ? level : 0
        mesh.emission.intensity = CGFloat(0.04 + glow * 1.6) * (live ? 1 : 0)
        spill.light?.intensity = CGFloat(glow * 900)
        led.emission.intensity = live ? 1.6 : 0
        SCNTransaction.commit()
        if on != self.on {
            self.on = on
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.14
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeOut)
            knob.position.y = on ? Self.knobTravel : -Self.knobTravel
            SCNTransaction.commit()
        }
    }

    private func hit(_ point: CGPoint, in view: SCNView) -> String? {
        let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue, .ignoreHiddenNodes: true])
        let names = hits.compactMap { $0.node.name }
        if names.contains("switch") { return "switch" }
        return names.first
    }

    @objc func tapped(_ gesture: UITapGestureRecognizer) {
        guard let view = gesture.view as? SCNView else { return }
        switch hit(gesture.location(in: view), in: view) {
        case "head", "switch": toggle?(!on)
        default: break
        }
    }

    @objc func panned(_ gesture: UIPanGestureRecognizer) {
        guard let view = gesture.view as? SCNView else { return }
        switch gesture.state {
        case .began:
            let start = gesture.location(in: view)
            let t = gesture.translation(in: view)
            dragging = hit(CGPoint(x: start.x - t.x, y: start.y - t.y), in: view) == "switch"
                || hit(start, in: view) == "switch"
        case .ended:
            guard dragging else { return }
            dragging = false
            let dy = gesture.translation(in: view).y
            // Toward the ball is on.
            if abs(dy) > 6 { toggle?(dy < 0) }
        case .cancelled, .failed:
            dragging = false
        default: break
        }
    }

    // MARK: Textures, drawn once

    /// A dark room with an amber lamp, pink and teal lights and a soft ceiling light, for the chrome to reflect.
    static func roomEnvironment() -> UIImage {
        let size = CGSize(width: 1024, height: 512)
        return UIGraphicsImageRenderer(size: size).image { context in
            let cg = context.cgContext
            cg.setFillColor(UIColor(red: 0.035, green: 0.028, blue: 0.032, alpha: 1).cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            // A warm brown floor and a darker wall.
            cg.setFillColor(UIColor(red: 0.09, green: 0.05, blue: 0.03, alpha: 1).cgColor)
            cg.fill(CGRect(x: 0, y: size.height * 0.58, width: size.width, height: size.height * 0.42))
            func blob(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: UIColor) {
                let colors = [color.cgColor, color.withAlphaComponent(0).cgColor] as CFArray
                let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
                for dx in [-size.width, 0, size.width] {
                    let c = CGPoint(x: x * size.width + dx, y: y * size.height)
                    cg.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: r,
                                          options: [])
                }
            }
            blob(0.5, 0.0, 260, UIColor(white: 0.85, alpha: 1))          // ceiling light
            blob(0.22, 0.38, 150, UIColor(red: 1, green: 0.62, blue: 0.28, alpha: 1))   // lamp
            blob(0.36, 0.30, 46, UIColor(red: 1, green: 0.9, blue: 0.75, alpha: 1))
            blob(0.66, 0.36, 130, UIColor(red: 1, green: 0.36, blue: 0.62, alpha: 0.9))  // pink
            blob(0.86, 0.42, 120, UIColor(red: 0.3, green: 0.85, blue: 0.95, alpha: 0.8)) // teal
            blob(0.05, 0.47, 90, UIColor(red: 0.95, green: 0.72, blue: 0.35, alpha: 0.6))
            // A window's cold strip light.
            cg.setFillColor(UIColor(red: 0.5, green: 0.62, blue: 0.75, alpha: 0.35).cgColor)
            cg.fill(CGRect(x: size.width * 0.74, y: size.height * 0.18, width: 40, height: 120))
        }
    }

    /// The woven mesh, as a tile with four holes each way: wire color, where it's metal, its bumps, and the holes.
    static func meshTiles() -> (color: UIImage, metal: UIImage, height: UIImage, holes: UIImage) {
        let side: CGFloat = 256, pitch: CGFloat = 64, wire: CGFloat = 26
        let size = CGSize(width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        /// Draws the wires; `shade` gives the color across a wire (0 at its edge, 1 in the middle),
        /// and whether this part of the wire passes under the one crossing it.
        func draw(_ cg: CGContext, background: UIColor, shade: (CGFloat, Bool) -> UIColor) {
            cg.setFillColor(background.cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            func band(horizontal: Bool, at offset: CGFloat, from: CGFloat, to: CGFloat, under: Bool) {
                let steps = 8
                for k in 0..<steps {
                    let t0 = CGFloat(k) / CGFloat(steps)
                    let across = 1 - abs(t0 + 0.5 / CGFloat(steps) - 0.5) * 2
                    cg.setFillColor(shade(across, under).cgColor)
                    let w = wire / CGFloat(steps)
                    let start = offset - wire / 2 + t0 * wire
                    let rect = horizontal ? CGRect(x: from, y: start, width: to - from, height: w + 0.6)
                                          : CGRect(x: start, y: from, width: w + 0.6, height: to - from)
                    cg.fill(rect)
                }
            }
            let count = Int(side / pitch)
            // Each wire goes over one crossing and under the next.
            for pass in 0..<2 {
                for j in -1...count {
                    for i in -1...count {
                        let horizontalOnTop = (i + j) % 2 == 0
                        let cx = CGFloat(i) * pitch, cy = CGFloat(j) * pitch
                        // Horizontal wire from this crossing to the next, vertical likewise.
                        if pass == 0 {
                            band(horizontal: true, at: cy, from: cx, to: cx + pitch, under: false)
                            band(horizontal: false, at: cx, from: cy, to: cy + pitch, under: false)
                        } else {
                            // Redraw the top wire at the crossing, and dim the one underneath beside it.
                            let half = wire / 2 + 3
                            band(horizontal: !horizontalOnTop, at: horizontalOnTop ? cx : cy,
                                 from: (horizontalOnTop ? cy : cx) - half, to: (horizontalOnTop ? cy : cx) + half, under: true)
                            band(horizontal: horizontalOnTop, at: horizontalOnTop ? cy : cx,
                                 from: (horizontalOnTop ? cx : cy) - half, to: (horizontalOnTop ? cx : cy) + half, under: false)
                        }
                    }
                }
            }
        }
        let color = renderer.image { c in
            draw(c.cgContext, background: UIColor(white: 0.02, alpha: 1)) { across, under in
                UIColor(white: (0.42 + 0.5 * across) * (under ? 0.55 : 1), alpha: 1)
            }
        }
        let metal = renderer.image { c in
            draw(c.cgContext, background: .black) { _, _ in .white }
        }
        let height = renderer.image { c in
            draw(c.cgContext, background: .black) { across, under in
                UIColor(white: (0.25 + 0.75 * across.squareRoot()) * (under ? 0.6 : 1), alpha: 1)
            }
        }
        let holes = renderer.image { c in
            draw(c.cgContext, background: UIColor(red: 1, green: 0.6, blue: 0.26, alpha: 1)) { _, _ in .black }
        }
        return (color, metal, height, holes)
    }

    /// Matte black with the printing on the front: Roomtone, the model, and ON/OFF beside the switch.
    /// The texture wraps once around the handle; its middle faces front.
    static func handleSkin() -> UIImage {
        let size = CGSize(width: 1024, height: 1360)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            cg.setFillColor(UIColor(white: 0.05, alpha: 1).cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            let perUnit = size.height / handleLength
            func y(_ worldY: CGFloat) -> CGFloat { (handleStart - worldY) * perUnit }
            let front = size.width * frontU
            let print = UIColor(white: 0.74, alpha: 1)
            func text(_ string: String, _ font: UIFont, at point: CGPoint, color: UIColor = print, kern: CGFloat = 0) {
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .kern: kern]
                let s = NSAttributedString(string: string, attributes: attributes)
                let b = s.size()
                s.draw(at: CGPoint(x: point.x - b.width / 2, y: point.y - b.height / 2))
            }
            let condensed = UIFont.systemFont(ofSize: 30, weight: .heavy, width: .condensed)
            text(tr("開 ON", "ON"), condensed, at: CGPoint(x: front + 64, y: y(switchY + 0.42)),
                 color: UIColor(red: 1, green: 0.7, blue: 0.36, alpha: 1))
            text(tr("關 OFF", "OFF"), condensed, at: CGPoint(x: front + 68, y: y(switchY - 0.42)))
            let serif = UIFont(descriptor: UIFont.systemFont(ofSize: 46, weight: .semibold).fontDescriptor
                .withDesign(.serif)!.withSymbolicTraits(.traitItalic)!, size: 46)
            text("Roomtone", serif, at: CGPoint(x: front, y: y(switchY - 1.45)))
            text("KTV-88", UIFont.systemFont(ofSize: 22, weight: .bold, width: .condensed),
                 at: CGPoint(x: front, y: y(switchY - 1.95)), color: UIColor(white: 0.5, alpha: 1), kern: 5)
            // Grip rings near the end.
            cg.setFillColor(UIColor(white: 0.022, alpha: 1).cgColor)
            for index in 0..<7 {
                cg.fill(CGRect(x: 0, y: y(handleStart - handleLength * 0.66) + CGFloat(index) * 30, width: size.width, height: 9))
            }
        }
    }

    /// The grip rings as grooves.
    static func handleGrooves() -> UIImage {
        let size = CGSize(width: 64, height: 1360)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            let perUnit = size.height / handleLength
            cg.setFillColor(UIColor(white: 0.3, alpha: 1).cgColor)
            for index in 0..<7 {
                cg.fill(CGRect(x: 0, y: (handleLength * 0.66) * perUnit + CGFloat(index) * 30, width: size.width, height: 9))
            }
        }
    }

    /// Where the front of the handle is across its texture.
    static let frontU: CGFloat = 0.5
}
