import AppKit
import Combine
import SceneKit
import SwiftUI

/// The count comes from the same round that drives the cups on the stage.
struct CheersOverlay: View {
    @ObservedObject private var cheers = CheersCenter.shared

    var body: some View {
        ZStack(alignment: .top) {
            ToastSceneView()
            if let performance = cheers.playing {
                countLabel(performance.count, ready: true)
            } else if cheers.gatheringCount > 0 {
                countLabel(cheers.gatheringCount, ready: false)
            }
        }
        .allowsHitTesting(false)
    }

    private func countLabel(_ count: Int, ready: Bool) -> some View {
        let title = ready ? tr("乾杯！", "Cheers!") : tr("舉杯中", "Glasses up")
        let people = tr("\(count) 人", count == 1 ? "1 guest" : "\(count) guests")
        return HStack(spacing: 10) {
            Label(title, systemImage: "mug.fill")
                .foregroundStyle(ready ? KTV.yellow : Palette.ink)
            Text(people).foregroundStyle(KTV.vfd).monospacedDigit()
        }
        .font(KTVType.key(14))
        .padding(.horizontal, 13).padding(.vertical, 7)
        .background(KTV.navy.opacity(0.94), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(KTV.gold.opacity(0.65)))
        .padding(.top, 64)
        .accessibilityElement(children: .combine)
    }
}

private struct ToastSceneView: NSViewRepresentable {
    func makeNSView(context: Context) -> CheersView { CheersView() }
    func updateNSView(_ view: CheersView, context: Context) {}
}

/// A see-through SceneKit view that draws only while a toast plays, and never takes the mouse.
final class CheersView: SCNView, SCNSceneRendererDelegate {
    private let toast = CheersToast()
    private var watch: AnyCancellable?
    private var finish: DispatchWorkItem?

    init() {
        super.init(frame: .zero, options: [SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue])
        scene = toast.scene
        pointOfView = toast.cameraNode
        backgroundColor = .clear
        wantsLayer = true
        layer?.isOpaque = false
        antialiasingMode = .multisampling4X
        delegate = self
        isHidden = true
        isPlaying = false
        watch = CheersCenter.shared.$playing.compactMap { $0 }.receive(on: DispatchQueue.main).sink { [weak self] performance in
            self?.play(performance)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func play(_ performance: CheersPerformance) {
        let lead = max(0, performance.start - ProcessInfo.processInfo.systemUptime)
        toast.start(at: CACurrentMediaTime() + lead, count: performance.count)
        ClinkSound.play(glasses: performance.count, after: CheersToast.contact + lead, volume: 0.7)
        isHidden = false
        isPlaying = true
        rendersContinuously = true
        finish?.cancel()
        let done = DispatchWorkItem { [weak self] in
            self?.isPlaying = false
            self?.rendersContinuously = false
            self?.isHidden = true
        }
        finish = done
        DispatchQueue.main.asyncAfter(deadline: .now() + lead + CheersToast.duration + 0.05, execute: done)
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        toast.update(at: CACurrentMediaTime())
    }
}

/// The scene and its timing, apart from any view, so it can also be drawn offscreen.
final class CheersToast {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    /// When the drinks touch, in seconds from the start.
    static let contact = CheersCenter.contact
    static let duration = CheersCenter.duration

    private struct Drink {
        let node: SCNNode
        /// Where it waits below the picture, where it touches the others, and which way it leans then.
        let from: SIMD3<Float>
        let touch: SIMD3<Float>
        let lean: SIMD3<Float>
        /// Away from the middle, for the bounce.
        let away: SIMD3<Float>
        let delay: Double
    }
    private var drinks: [Drink] = []
    private var flashes: [SCNNode] = []
    private var started: TimeInterval?
    private let lock = NSLock()
    private lazy var glassModels = [
        CheersGlass.make(fill: 0.78, seed: 3),
        CheersGlass.make(fill: 0.65, seed: 8),
        CheersGlass.make(fill: 0.73, seed: 11),
        can(),
    ]

    init() {
        scene.background.contents = nil
        scene.lightingEnvironment.contents = CheersGlass.surroundings()
        scene.lightingEnvironment.intensity = 1.0

        let camera = SCNCamera()
        camera.fieldOfView = CGFloat(LivingRoomScene.fieldOfView)
        camera.zNear = 0.01
        camera.zFar = 100
        camera.wantsHDR = true
        camera.wantsExposureAdaptation = false
        camera.exposureOffset = -1.5
        camera.averageGray = 0.18
        camera.whitePoint = 1.6
        camera.bloomIntensity = 0.5
        camera.bloomThreshold = 0.9
        camera.bloomBlurRadius = 10
        camera.wantsDepthOfField = true
        camera.focusDistance = 0.55
        camera.fStop = 4
        camera.focalBlurSampleCount = 12
        camera.motionBlurIntensity = 0.35
        camera.grainIntensity = 0.22
        camera.grainScale = 1.4
        camera.colorFringeStrength = 0.2
        camera.saturation = 0.92
        cameraNode.camera = camera
        scene.rootNode.addChildNode(cameraNode)

        // Lit like the room: the warm lamp up on the left, the TV's cool glow from in front, and the
        // pink and teal party lights behind, which put bright edges on the glass.
        func light(_ type: SCNLight.LightType, _ color: CheersColor, _ intensity: CGFloat, at p: SIMD3<Float>) {
            let node = SCNNode()
            node.light = SCNLight()
            node.light?.type = type
            node.light?.color = color
            node.light?.intensity = intensity
            node.simdPosition = p
            node.simdLook(at: [0, -0.1, -0.56])
            if type == .spot {
                node.light?.spotOuterAngle = 70
                node.light?.spotInnerAngle = 20
            }
            scene.rootNode.addChildNode(node)
        }
        light(.spot, CheersColor(red: 1, green: 0.74, blue: 0.48, alpha: 1), 150, at: [-0.55, 0.55, 0.15])
        light(.directional, CheersColor(red: 0.62, green: 0.72, blue: 0.95, alpha: 1), 45, at: [0, 0.1, 0.5])
        light(.omni, CheersColor(red: 1, green: 0.38, blue: 0.5, alpha: 1), 90, at: [0.45, 0.25, -0.85])
        light(.omni, CheersColor(red: 0.3, green: 0.9, blue: 0.82, alpha: 1), 70, at: [-0.5, 0.1, -0.8])
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.color = CheersColor(red: 0.35, green: 0.26, blue: 0.2, alpha: 1)
        ambient.light?.intensity = 25
        scene.rootNode.addChildNode(ambient)

    }

    private func arrange(count: Int) {
        for drink in drinks { drink.node.removeFromParentNode() }
        for flash in flashes { flash.removeFromParentNode() }
        drinks.removeAll(keepingCapacity: true)
        flashes.removeAll(keepingCapacity: true)
        guard count > 0 else { return }

        // Small rings can meet rim-to-rim. A larger room gets several rings, with a glass for each guest.
        let perRing = 6
        let rings = (count + perRing - 1) / perRing
        let columns = Int(ceil(sqrt(Double(rings))))
        let rows = (rings + columns - 1) / columns
        let cameraBack = Float(max(0, columns - 1)) * 0.25 + Float(max(0, rows - 1)) * 0.44
        cameraNode.position.z = CGFloat(cameraBack)
        cameraNode.camera?.focusDistance = CGFloat(0.58 + cameraBack)

        for ring in 0..<rings {
            let size = min(perRing, count - ring * perRing)
            let row = ring / columns
            let across = min(columns, rings - row * columns)
            let centerX = (Float(ring % columns) - Float(across - 1) / 2) * 0.26
            let centerY = -0.08 + (Float(rows - 1) / 2 - Float(row)) * 0.15
            let center = SIMD3<Float>(centerX, centerY, -0.59)
            let radius: Float = size <= 1 ? 0 : max(0.037, 0.036 / sin(.pi / Float(size)))

            for guest in 0..<size {
                let index = ring * perRing + guest
                let model = glassModels[index % glassModels.count]
                let node = holder(model.clone())
                node.name = "toast-guest"
                let angle = Float(guest) * 2 * .pi / Float(size)
                let away: SIMD3<Float> = size == 1 ? [0, 0, 1] : [cos(angle), 0, sin(angle)]
                let towardCamera = max(0, away.z)
                let touch = center + SIMD3<Float>(away.x * radius, -0.037 * towardCamera, away.z * radius)
                let from = SIMD3<Float>(centerX + away.x * (radius + 0.13),
                                        -0.47 - cameraBack * 0.55, touch.z + away.z * 0.05)
                let lean: SIMD3<Float> = size > 1 ? [-away.z * 0.31, 0, away.x * 0.30] : [-0.10, 0, -0.08]
                drinks.append(Drink(node: node, from: from, touch: touch, lean: lean, away: away,
                                    delay: 0.03 * Double(index % 4)))
                node.isHidden = true
                scene.rootNode.addChildNode(node)
            }

            let accent = SCNMaterial()
            accent.lightingModel = .constant
            accent.diffuse.contents = CheersColor(red: 1, green: 0.77, blue: 0.41, alpha: 1)
            accent.blendMode = .add
            accent.writesToDepthBuffer = false
            let ripple = SCNTorus(ringRadius: 0.041 + CGFloat(radius) * 0.40, pipeRadius: 0.0008)
            ripple.firstMaterial = accent
            let flash = SCNNode(geometry: ripple)
            flash.eulerAngles.x = .pi / 2
            flash.simdPosition = center + [0, 0.040, 0.11]
            flash.isHidden = true
            scene.rootNode.addChildNode(flash)
            flashes.append(flash)
        }
    }

    /// Wraps a drink so it turns around its middle rather than its base.
    private func holder(_ drink: SCNNode) -> SCNNode {
        let node = SCNNode()
        drink.simdPosition = [0, -CheersGlass.height * 0.55, 0]
        node.addChildNode(drink)
        return node
    }

    /// The same plain green beer can as on the coffee table, cold and wet.
    private func can() -> SCNNode {
        let node = SCNNode()
        let wrap = SCNMaterial()
        wrap.lightingModel = .physicallyBased
        wrap.diffuse.contents = RoomTextures.beerCan()
        wrap.metalness.contents = 0.55
        wrap.roughness.contents = 0.28
        let metal = SCNMaterial()
        metal.lightingModel = .physicallyBased
        metal.diffuse.contents = CheersColor(white: 0.78, alpha: 1)
        metal.metalness.contents = 1.0
        metal.roughness.contents = 0.22
        // Body, then the narrower neck and lid on top, and the rolled rim.
        let body = SCNCylinder(radius: 0.033, height: 0.104)
        body.radialSegmentCount = 48
        body.materials = [wrap, metal, metal]
        let bodyNode = SCNNode(geometry: body)
        bodyNode.position.y = 0.006 + 0.052
        node.addChildNode(bodyNode)
        let shoulder = SCNCone(topRadius: 0.0285, bottomRadius: 0.033, height: 0.011)
        shoulder.radialSegmentCount = 48
        shoulder.materials = [metal, metal, metal]
        let shoulderNode = SCNNode(geometry: shoulder)
        shoulderNode.position.y = 0.11 + 0.0055
        node.addChildNode(shoulderNode)
        let rim = SCNTorus(ringRadius: 0.0283, pipeRadius: 0.0016)
        rim.firstMaterial = metal
        let rimNode = SCNNode(geometry: rim)
        rimNode.position.y = 0.1215
        node.addChildNode(rimNode)
        let bottom = SCNCone(topRadius: 0.033, bottomRadius: 0.026, height: 0.006)
        bottom.materials = [metal, metal, metal]
        let bottomNode = SCNNode(geometry: bottom)
        bottomNode.position.y = 0.003
        node.addChildNode(bottomNode)
        // The pull tab, already open.
        let tab = SCNBox(width: 0.012, height: 0.0012, length: 0.02, chamferRadius: 0.003)
        tab.firstMaterial = metal
        let tabNode = SCNNode(geometry: tab)
        tabNode.position = SCNVector3(0, 0.1222, 0.004)
        tabNode.eulerAngles.x = -0.25
        node.addChildNode(tabNode)
        return node
    }

    func start(at time: TimeInterval, count: Int) {
        lock.lock()
        defer { lock.unlock() }
        arrange(count: count)
        started = time
    }

    /// Moves the drinks for this moment. Call before each frame.
    func update(at time: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        guard let started else { return }
        let t = time - started
        guard t >= 0 else { return }
        if t > Self.duration {
            for drink in drinks { drink.node.isHidden = true }
            for flash in flashes { flash.isHidden = true }
            self.started = nil
            return
        }
        let impact = t - Self.contact
        for flash in flashes {
            flash.isHidden = !(0...0.28).contains(impact)
            if !flash.isHidden {
                let progress = impact / 0.28
                let scale = 0.68 + 1.0 * progress
                flash.scale = SCNVector3(scale, scale, scale)
                flash.opacity = 0.50 * (1 - progress)
            }
        }
        for drink in drinks {
            let pose = Self.pose(drink, at: t)
            drink.node.isHidden = false
            drink.node.simdPosition = pose.position
            drink.node.simdEulerAngles = pose.angles
        }
    }

    private static func pose(_ d: Drink, at t: Double) -> (position: SIMD3<Float>, angles: SIMD3<Float>) {
        let contact = Self.contact
        func smooth(_ x: Double) -> Float { let u = Float(min(1, max(0, x))); return u * u * (3 - 2 * u) }
        if t < contact {
            // Up from below, slowing but still moving when they touch.
            let u = min(1, max(0, (t - d.delay) / (contact - d.delay)))
            let k = Float(0.82 * (1 - pow(1 - u, 2.2)) + 0.18 * u)
            return (d.from + (d.touch - d.from) * k, d.lean * Float(min(1, u * 1.3)))
        }
        // The knock: pushed apart a little, ringing back.
        let v = t - contact
        let knock = Float(0.011 * exp(-v * 7) * sin(min(v * 22, 3 * .pi)))
        var position = d.touch + d.away * knock
        var lean = d.lean * (1 + knock * 6)
        // Then up together, once, and leaning back upright.
        let lift = smooth((t - 1.05) / 0.4) - smooth((t - 1.55) / 0.35) * 0.25
        position += SIMD3<Float>(0, 0.045, 0.015) * lift
        lean *= 1 - 0.55 * smooth((t - 1.05) / 0.45)
        // And back down, out of the picture.
        let drop = smooth((t - 1.68) / 0.7)
        position += (SIMD3<Float>(d.from.x * 0.6, d.from.y - 0.08, d.from.z) - position) * drop
        lean += SIMD3<Float>(0.2, 0, 0) * drop
        return (position, lean)
    }
}
