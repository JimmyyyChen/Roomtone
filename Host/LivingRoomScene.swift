import AppKit
import AVFoundation
import CoreImage
import ImageIO
import SceneKit

/// What the TV in the living room shows.
enum LivingRoomTV: Equatable {
    case off
    case youtube(title: String)
    /// A song saved on this Mac. `video` is nil for an audio file, or while the song opens.
    case saved(title: String, video: URL?)

    var title: String? {
        switch self {
        case .off: nil
        case .youtube(let title), .saved(let title, _): title
        }
    }
}

/// The places the camera can stand in the living room.
enum RoomSpot: String, CaseIterable, Identifiable {
    case room, tv, speaker

    var id: String { rawValue }

    var title: String {
        switch self {
        case .room: tr("客廳", "Room")
        case .tv: tr("電視", "TV")
        case .speaker: tr("擴大機", "Mixer")
        }
    }
}

/// The knobs on the front of the karaoke amp.
enum SpeakerKnob: Int, CaseIterable, Identifiable {
    case music, mic, echo, reverb, effect

    var id: Int { rawValue }

    var control: MixerControl {
        switch self {
        case .music: .music
        case .mic: .mic
        case .echo: .echo
        case .reverb: .reverb
        case .effect: .effect
        }
    }

    var label: String {
        switch self {
        case .music: tr("音樂", "Music")
        case .mic: tr("麥克風", "Mic")
        case .echo: tr("迴音", "Echo")
        case .reverb: tr("殘響", "Reverb")
        case .effect: tr("效果強度", "Effect")
        }
    }
}

/// A Taiwanese apartment living room, some night around 2005: honey teak floorboards, a silver CRT on a cherry
/// cabinet, a karaoke amp and two tower speakers, a leather sofa, and a glass table with tea, the
/// song book and the room's QR stand. Iron bars on the window and a warm light from the hallway. Real sizes, soft light, a little
/// mess. The film look on top (`FilmRenderer`) does the rest. When a song plays, the party light on the
/// speaker spins colored dots around the room.
final class LivingRoomScene: NSObject {
    let scene = SCNScene()
    /// The camera. It hangs from `rig`, which glides between spots and rests on the selected controls.
    let cameraNode = SCNNode()
    private let rig = SCNNode()
    private(set) var spot = RoomSpot.room

    /// The size of the view showing the room, in points, so the TV can fill it.
    var viewSize = CGSize(width: 1240, height: 716) {
        didSet {
            guard oldValue != viewSize, viewSize.width > 0, viewSize.height > 0 else { return }
            if walk != nil { retarget() } else { go(to: spot, animated: false) }
        }
    }

    /// Called on the main thread when the TV's screen moves, with its frame in view points from the top left.
    /// nil unless the camera is at rest in front of the TV, so a flat player can cover the screen.
    var onScreenRect: ((CGRect?) -> Void)?
    /// Called the same way with the song machine's front, so its buttons can be pressed.
    var onAmpRect: ((CGRect?) -> Void)?
    var onMachineRect: ((CGRect?) -> Void)?
    var onJoinStandRect: ((CGRect?) -> Void)?
    var onPartySwitchRect: ((CGRect?) -> Void)?
    /// Called on the main thread when the camera stops at a spot (with that spot), and with nil when it starts walking.
    var onArrival: ((RoomSpot?) -> Void)?
    private var lastArrival: RoomSpot??

    // The TV's 16:9 screen.
    // The glass sits 3.5 cm inside the bezel, whose front is at z = -1.967.
    static let screenSize = SIMD2<Float>(0.86, 0.484)
    static let screenCenter = SIMD3<Float>(-0.15, 0.843, -2.002)
    static let bezelFront: Float = -1.967
    static let fieldOfView: Float = 44
    // The song machine (點歌機) in the cabinet under the TV: the front with its buttons and display.
    static let machineSize = SIMD2<Float>(0.65, 0.14)
    static let machineCenter = SIMD3<Float>(-0.15, 0.345, -2.052)

    private let screenNode = SCNNode()
    private let screenMaterial = SCNMaterial()
    private let cableDisplay = SCNMaterial()
    private let vcrDisplay = SCNMaterial()
    private let machineFace = SCNNode()
    private let machineMaterial = SCNMaterial()
    private static let joinStandSize = SIMD2<Float>(0.25, 0.3125)
    private let joinStand = SCNNode()
    private let joinStandFace = SCNNode()
    private let tvJoinStand = SCNNode()
    private let tvJoinStandFace = SCNNode()
    private let joinStandPaper = SCNMaterial()
    private var lastJoinStandRect: CGRect??
    private static let partySwitchSize = SIMD2<Float>(0.155, 0.195)
    private let partySwitchPlate = SCNNode()
    private let partyRocker = SCNNode()
    private let partyIndicator = SCNMaterial()
    private var lastPartySwitchRect: CGRect??
    private var partySwitchOn = false
    private var partySwitchPosition = 0.0
    private var joinStandCode: NSImage?
    private var joinStandChinese = false
    private var joinStandWeb = false
    private var joinStandUncovered = false
    private var knobNodes: [SpeakerKnob: SCNNode] = [:]
    private var woofers: [SCNNode] = []
    // The same coordinate system positions the physical shafts and the printed controls.
    static let ampSize = SIMD2<Float>(0.48, 0.24)
    static let ampCenter = SIMD3<Float>(0.5, 0.214, -2.064)
    private let ampFace = SCNNode()
    private let ampMaterial = SCNMaterial()
    private var lastAmp: CGRect??
    func setAmpFace(_ image: CGImage) {
        ampMaterial.diffuse.contents = image
        ampMaterial.emission.contents = image
    }
    private let fanHead = SCNNode()
    private let fanBlades = SCNNode()
    private let fanSweep = SCNNode()
    private var fanSpeed = 0.0
    private var fanAngle = 0.0
    private var fanSwingTime = 0.0
    private let partyRig = SCNNode()
    private var partyLights: [SCNNode] = []
    private let partyBall = SCNMaterial()
    private var bulbs: [(material: SCNMaterial, speed: Double, phase: Double)] = []
    private var hazeLights: [SCNNode] = []
    /// How much of the LED words the sign shows at once, as a share of them.
    private let clockHour = SCNNode()
    private let clockMinute = SCNNode()

    private let ambient = SCNNode()
    private let lamp = SCNNode()
    private let lampDown = SCNNode()
    private let tvLight = SCNNode()
    private let screenColorContext = CIContext(options: [.cacheIntermediates: false])
    private let screenColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private weak var sampledVideo: AVPlayerItem?
    private var frameOutput: AVPlayerItemVideoOutput?
    private var nextColorSample = 0.0
    private let neutralTVColor = SIMD3<Double>(0.70, 0.80, 0.91)
    private var videoColor = SIMD3<Double>(0.70, 0.80, 0.91)
    private var reflectedColor = SIMD3<Double>(0.70, 0.80, 0.91)
    private let hall = SCNNode()
    private let street = SCNNode()
    private let sweep = SCNNode()

    // Written on the main thread, read while drawing (also on the main thread).
    private var partyTarget = 0.0
    private var party = 0.0
    var airHaze: Float { Float(0.12 + 0.52 * party) }
    private var tvState = LivingRoomTV.off
    private var pulseTarget = 0.0
    private var pulse = 0.0
    private var lastTime: TimeInterval?
    /// The mirror ball's turn and the bulbs' twinkle, added up frame by frame so a speed change never jumps them.
    private var ballAngle = 0.0
    private var twinkleClock = 0.0
    private var nextSweep: TimeInterval?
    private var sweepStarted: TimeInterval?
    private var lastRect: CGRect??
    private var lastMachine: CGRect??

    override init() {
        super.init()
        build()
        go(to: .room, animated: false)
        setTV(.off, player: nil, playing: false)
    }

    // MARK: Camera

    private struct Walk {
        let start, duration: TimeInterval
        let from: SIMD3<Float>
        var to: SIMD3<Float>
        let fromTurn: simd_quatf
        var toTurn: simd_quatf
        let exposure: (CGFloat, CGFloat)
        var focus: (CGFloat, CGFloat)
        let fStop: (CGFloat, CGFloat)
    }
    private var walk: Walk?

    /// Start at the current pose even when the user changes destination mid-move.
    func go(to next: RoomSpot, animated: Bool) {
        spot = next
        let pose = pose(for: next)
        let aim = SCNNode()
        aim.simdPosition = pose.position
        aim.simdLook(at: pose.target)
        let exposure: CGFloat = next == .speaker ? 0.5 : next == .tv ? -0.7 : -0.95
        let focus = CGFloat(simd_distance(pose.position, pose.focus))
        let camera = cameraNode.camera
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let now = lastTime {
            let distance = simd_distance(rig.simdPosition, pose.position)
            walk = Walk(start: now, duration: min(0.88, 0.27 + Double(distance) * 0.2),
                        from: rig.simdPosition, to: pose.position,
                        fromTurn: rig.simdOrientation, toTurn: aim.simdOrientation,
                        exposure: (camera?.exposureOffset ?? exposure, exposure),
                        focus: (camera?.focusDistance ?? focus, focus),
                        fStop: (camera?.fStop ?? pose.fStop, pose.fStop))
        } else {
            walk = nil
            rig.simdPosition = pose.position
            rig.simdOrientation = aim.simdOrientation
            camera?.focusDistance = focus
            camera?.fStop = pose.fStop
            camera?.exposureOffset = exposure
        }
        lastRect = nil
        lastMachine = nil
        lastAmp = nil
    }

    private func retarget() {
        let pose = pose(for: spot)
        let aim = SCNNode()
        aim.simdPosition = pose.position
        aim.simdLook(at: pose.target)
        walk?.to = pose.position
        walk?.toTurn = aim.simdOrientation
        walk?.focus.1 = CGFloat(simd_distance(pose.position, pose.focus))
    }

    private func moveCamera(_ w: Walk, at time: TimeInterval) {
        let t = Float(min(1, max(0, (time - w.start) / w.duration)))
        let k = t * t * (3 - 2 * t)
        // A shallow arc over the coffee table, easing down toward the controls. Keep the horizon level.
        var position = w.from + (w.to - w.from) * k
        let lift = min(0.21, abs(w.to.z - w.from.z) * 0.065)
        position.y += 4 * lift * k * (1 - k)
        rig.simdPosition = position
        rig.simdOrientation = simd_slerp(w.fromTurn, w.toTurn, k)
        func blend(_ range: (CGFloat, CGFloat)) -> CGFloat {
            range.0 + (range.1 - range.0) * CGFloat(k)
        }
        cameraNode.camera?.exposureOffset = blend(w.exposure)
        cameraNode.camera?.focusDistance = blend(w.focus)
        cameraNode.camera?.fStop = blend(w.fStop)
        if t >= 1 { walk = nil }
    }

    private func pose(for spot: RoomSpot) -> (position: SIMD3<Float>, target: SIMD3<Float>, focus: SIMD3<Float>, fStop: CGFloat) {
        switch spot {
        case .room:
            // Sitting on the sofa's middle seat, leaning back: the coffee table in front, the TV across the room.
            return ([0.24, 1.07, 1.45], [-0.09, 0.64, -2.10], Self.screenCenter, 4.5)
        case .tv:
            // In front of the TV, far enough back to see the song machine under it too. The camera looks
            // straight ahead, so the screen and the machine's front stay square for what's drawn on them.
            // Reserve the side gutters for the pairing slip even in a tall window.
            let aspect = Float(max(0.5, (viewSize.width - 320) / max(1, viewSize.height)))
            let top = Self.screenCenter.y + Self.screenSize.y / 2 + 0.06
            let bottom = Self.machineCenter.y - Self.machineSize.y / 2 - 0.045
            // Wide enough for the photo on the left and the QR stand on the right, whatever the window's shape.
            let fullAspect = Float(max(0.5, viewSize.width / max(1, viewSize.height)))
            let height = max(top - bottom, Self.screenSize.x / aspect, 1.9 / fullAspect)
            let distance = height / (2 * tan(Self.fieldOfView / 2 * .pi / 180))
            // Centered on the TV, with the photo and the stand balanced on either side.
            let center = SIMD3<Float>(Self.screenCenter.x, (top + bottom) / 2, Self.screenCenter.z)
            return ([center.x, center.y, center.z + distance], center, Self.screenCenter, 5.6)
        case .speaker:
            let amp = Self.ampCenter
            let aspect = Float(viewSize.width / max(1, viewSize.height))
            let height = max(0.342, Self.ampSize.x * 1.13 / aspect)
            let distance = height / (2 * tan(Self.fieldOfView / 2 * .pi / 180))
            return ([amp.x, amp.y, amp.z + distance], amp, amp, 5.6)
        }
    }

    // MARK: Inputs

    /// What the TV shows, and whether a song is playing, which starts the party light.
    func setTV(_ content: LivingRoomTV, player: AVPlayer?, playing: Bool) {
        partyTarget = playing ? 1 : 0
        followScreenColor(of: player?.currentItem)
        let showsPlayer = screenMaterial.diffuse.contents is AVPlayer
        guard content != tvState || (player != nil) != showsPlayer || screenMaterial.diffuse.contents == nil else { return }
        tvState = content
        switch content {
        case .off:
            screenMaterial.lightingModel = .constant
            let standby = RoomTextures.standbyTube()
            screenMaterial.diffuse.contents = standby
            screenMaterial.emission.contents = standby
            screenMaterial.emission.intensity = 0.42
            screenMaterial.roughness.contents = 0.06
            screenMaterial.metalness.contents = 0.0
            setDisplay(cableDisplay, "--:--", Self.amber, bright: false)
            setDisplay(vcrDisplay, "12:00", Self.teal, bright: true)
        case .youtube:
            // The YouTube player itself sits flat over this screen when the camera faces it.
            screenMaterial.lightingModel = .constant
            screenMaterial.diffuse.contents = RoomTextures.videoGlow()
            screenMaterial.emission.contents = NSColor.black
            setDisplay(cableDisplay, "CH 12", Self.amber, bright: true)
            setDisplay(vcrDisplay, "--:--", Self.teal, bright: false)
        case .saved(let title, _):
            screenMaterial.lightingModel = .constant
            screenMaterial.diffuse.contents = player ?? RoomTextures.titleCard(title)
            screenMaterial.emission.contents = NSColor.black
            setDisplay(cableDisplay, "CH --", Self.amber, bright: false)
            setDisplay(vcrDisplay, "PLAY", Self.teal, bright: true)
        }
    }

    private func followScreenColor(of item: AVPlayerItem?) {
        guard item !== sampledVideo || (item == nil && frameOutput != nil) else { return }
        if let frameOutput { sampledVideo?.remove(frameOutput) }
        sampledVideo = item
        frameOutput = nil
        videoColor = neutralTVColor
        nextColorSample = 0
        if let item {
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ])
            item.add(output)
            frameOutput = output
        }
    }

    private func updateScreenColor(at time: TimeInterval, delta: Double) {
        if time >= nextColorSample, let item = sampledVideo, let output = frameOutput {
            nextColorSample = time + 0.35
            let position = item.currentTime()
            if output.hasNewPixelBuffer(forItemTime: position),
               let pixels = output.copyPixelBuffer(forItemTime: position, itemTimeForDisplay: nil) {
                let frame = CIImage(cvPixelBuffer: pixels)
                let average = frame.applyingFilter("CIAreaAverage", parameters: ["inputExtent": CIVector(cgRect: frame.extent)])
                var rgba: [UInt8] = [0, 0, 0, 0]
                rgba.withUnsafeMutableBytes { bytes in
                    guard let address = bytes.baseAddress else { return }
                    screenColorContext.render(average, toBitmap: address, rowBytes: 4,
                                              bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                                              format: .RGBA8, colorSpace: screenColorSpace)
                }
                let color = SIMD3(Double(rgba[0]), Double(rgba[1]), Double(rgba[2])) / 255
                // Mix in a little cool CRT light so dark cuts and saturated frames stay gentle.
                videoColor = neutralTVColor * 0.55 + color * 0.45
            }
        }
        reflectedColor += (videoColor - reflectedColor) * min(1, delta * 2.5)
        tvLight.light?.color = NSColor(red: reflectedColor.x, green: reflectedColor.y, blue: reflectedColor.z, alpha: 1)
    }

    /// Turns the knobs to the mixer's levels, from 0 to 1.
    func setKnobs(_ levels: [SpeakerKnob: Double]) {
        for (knob, level) in levels {
            let angle = (0.5 - min(max(level, 0), 1)) * 1.5 * Double.pi
            knobNodes[knob]?.eulerAngles.z = CGFloat(angle)
        }
    }

    /// How loud the mic is, from 0 to 1. The speaker cones move with it.
    func setPulse(_ level: Double) {
        pulseTarget = min(max(level, 0), 1)
    }

    func setPartySwitch(_ on: Bool) {
        partySwitchOn = on
    }

    // MARK: Hit testing

    /// The knob among hit-test results, if any.
    func knob(in hits: [SCNHitTestResult]) -> SpeakerKnob? {
        named(hits).flatMap { name in
            name.hasPrefix("knob-") ? Int(name.dropFirst(5)).flatMap(SpeakerKnob.init(rawValue:)) : nil
        }
    }

    /// The spot for what was hit: the TV or the amp and speakers. nil for anything else.
    func spot(in hits: [SCNHitTestResult]) -> RoomSpot? {
        switch named(hits) {
        case "tv": .tv
        case "speaker": .speaker
        case let name? where name.hasPrefix("knob-"): .speaker
        default: nil
        }
    }

    /// Whether the song book on the coffee table was hit.
    func isSongBook(_ hits: [SCNHitTestResult]) -> Bool {
        named(hits) == "songbook"
    }

    /// Whether the manual on the coffee table was hit.
    func isManual(_ hits: [SCNHitTestResult]) -> Bool {
        named(hits) == "manual"
    }

    /// Whether a beer on the coffee table was hit: clicking one is a 乾杯.
    func isBeer(_ hits: [SCNHitTestResult]) -> Bool {
        named(hits) == "beer"
    }

    private func named(_ hits: [SCNHitTestResult]) -> String? {
        var node = hits.first?.node
        while let current = node {
            if let name = current.name, name == "tv" || name == "speaker" || name == "songbook" || name == "manual" || name == "beer" || name.hasPrefix("knob-") { return name }
            node = current.parent
        }
        return nil
    }

    // MARK: Every frame

    /// Moves everything that moves. Called before each frame.
    func update(at time: TimeInterval) {
        let dt = min(0.1, max(0, time - (lastTime ?? time)))
        lastTime = time
        let lightingTarget = partySwitchOn ? 1 : partyTarget * 0.28
        party += (lightingTarget - party) * min(1, dt * 2.4)
        let switchTarget = partySwitchOn ? 1.0 : 0.0
        partySwitchPosition += (switchTarget - partySwitchPosition) * min(1, dt * 20)
        partyRocker.eulerAngles.x = CGFloat((0.5 - partySwitchPosition) * 0.40)
        partyIndicator.emission.intensity = CGFloat(0.12 + partySwitchPosition * 1.2)
        if let walk { moveCamera(walk, at: time) }
        pulse += (pulseTarget - pulse) * min(1, dt * 16)
        let p = party
        updateScreenColor(at: time, delta: dt)

        switch tvState {
        case .off:
            tvLight.light?.intensity = 48
            screenMaterial.diffuse.intensity = 0.55
            vcrDisplay.emission.intensity = fmod(time, 1.2) < 0.6 ? 1.2 : 0.06  // The VCR's clock blinks 12:00.
        case .youtube, .saved:
            let flicker = 0.5 * sin(time * 7.3) + 0.3 * sin(time * 13.1 + 1) + 0.2 * sin(time * 2.9)
            tvLight.light?.intensity = CGFloat(260 * (0.85 + 0.15 * flicker))
            screenMaterial.diffuse.intensity = CGFloat(0.92 + 0.08 * flicker)
        }

        // The mirror ball turns slowly, a little faster and brighter while a song plays (one turn in about a minute).
        ballAngle = fmod(ballAngle + dt * (0.05 + 0.06 * p), 2 * .pi)
        partyRig.eulerAngles.y = CGFloat(ballAngle)
        for (index, light) in partyLights.enumerated() {
            let wobble = 0.9 + 0.1 * sin(time * (1.1 + Double(index) * 0.3))
            light.light?.intensity = CGFloat(235 * (0.045 + 0.955 * p) * wobble)
        }
        partyBall.emission.intensity = CGFloat(0.05 + 0.35 * p)

        // The tiny lights twinkle, each at its own pace.
        twinkleClock += dt * (0.6 + 0.2 * p)
        for bulb in bulbs {
            let twinkle = max(0, sin(twinkleClock * bulb.speed + bulb.phase))
            bulb.material.emission.intensity = CGFloat(0.28 + (0.42 + 0.38 * p) * twinkle * twinkle)
        }

        // While a song plays, an apricot and teal haze fills the room, slowly trading places.
        let swap = 0.5 + 0.5 * sin(time * 0.13)
        if p > 0.01 {
            let pink = (r: 0.43, g: 0.19, b: 0.12), teal = (r: 0.08, g: 0.28, b: 0.27)
            scene.fogColor = NSColor(red: (pink.r + (teal.r - pink.r) * swap) * 0.6, green: (pink.g + (teal.g - pink.g) * swap) * 0.6,
                                     blue: (pink.b + (teal.b - pink.b) * swap) * 0.6, alpha: 1)
            // Keep the colored light atmospheric and leave readable contrast on the QR and equipment.
            scene.fogEndDistance = CGFloat(145 + 900 * pow(1 - p, 2))
        } else {
            scene.fogEndDistance = 1000
        }
        for (index, haze) in hazeLights.enumerated() {
            let breathe = 0.85 + 0.15 * sin(time * 0.7 + Double(index) * 2)
            let side = index == 0 ? 1 - swap * 0.6 : 0.4 + swap * 0.6
            haze.light?.intensity = CGFloat(195 * p * breathe * side)
        }


        for woofer in woofers {
            woofer.scale.z = CGFloat(1 + pulse * 1.8 + p * 0.3 * max(0, sin(time * 12.6)))
        }
        updateFan(delta: dt)

        let now = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
        let minutes = Double(now.minute ?? 0) + Double(now.second ?? 0) / 60
        let hours = Double((now.hour ?? 0) % 12) + minutes / 60
        clockMinute.eulerAngles.z = CGFloat(-minutes / 60 * 2 * .pi)
        clockHour.eulerAngles.z = CGFloat(-hours / 12 * 2 * .pi)

        // Now and then a car passes in the street below and its headlights slide across the ceiling.
        if nextSweep == nil { nextSweep = time + 6 }
        if sweepStarted == nil, let next = nextSweep, time >= next { sweepStarted = time }
        if let start = sweepStarted {
            let progress = (time - start) / 3.6
            if progress >= 1 {
                sweepStarted = nil
                nextSweep = time + 16 + 14 * abs(sin(time * 12.9898))
                sweep.light?.intensity = 0
            } else {
                sweep.position.z = CGFloat(2.6 - 5.4 * progress)
                sweep.light?.intensity = CGFloat(900 * pow(sin(.pi * progress), 2))
            }
        }
    }

    /// Finds where the screen and the song machine's front landed in the last picture and tells
    /// `onScreenRect` and `onMachineRect`. Call after drawing.
    func publishScreenRect(_ renderer: SCNSceneRenderer, renderSize: CGSize) {
        let arrival: RoomSpot? = walk == nil ? spot : nil
        if lastArrival != .some(arrival) {
            lastArrival = .some(arrival)
            DispatchQueue.main.async { [weak self] in self?.onArrival?(arrival) }
        }
        let size = viewSize
        guard size.width > 0, size.height > 0, renderSize.width > 0 else { return }
        var rect: CGRect?
        var machine: CGRect?
        if arrival == .tv {
            rect = project(screenNode, Self.screenSize, renderer, renderSize: renderSize)
            machine = project(machineFace, Self.machineSize, renderer, renderSize: renderSize)
        }
        let amp = arrival == .speaker
            ? project(ampFace, Self.ampSize, renderer, renderSize: renderSize) : nil
        if lastAmp != .some(amp) {
            lastAmp = .some(amp)
            DispatchQueue.main.async { [weak self] in self?.onAmpRect?(amp) }
        }
        if lastRect != .some(rect) {
            lastRect = .some(rect)
            DispatchQueue.main.async { [weak self] in self?.onScreenRect?(rect) }
        }
        if lastMachine != .some(machine) {
            lastMachine = .some(machine)
            DispatchQueue.main.async { [weak self] in self?.onMachineRect?(machine) }
        }
        let stand: CGRect?
        switch arrival {
        // Two stands: a big one on the coffee table for the sofa, a small one right of the TV for up close.
        case .room: stand = project(joinStandFace, Self.joinStandSize, renderer, renderSize: renderSize)
        case .tv: stand = project(tvJoinStandFace, Self.joinStandSize, renderer, renderSize: renderSize)
        default: stand = nil
        }
        if lastJoinStandRect != .some(stand) {
            lastJoinStandRect = .some(stand)
            DispatchQueue.main.async { [weak self] in self?.onJoinStandRect?(stand) }
        }
        let lightSwitch = arrival == .room
            ? project(partySwitchPlate, Self.partySwitchSize, renderer, renderSize: renderSize) : nil
        if lastPartySwitchRect != .some(lightSwitch) {
            lastPartySwitchRect = .some(lightSwitch)
            DispatchQueue.main.async { [weak self] in self?.onPartySwitchRect?(lightSwitch) }
        }
    }

    /// Where a flat rectangle facing the camera lands in the view, in points from the top left.
    private func project(_ node: SCNNode, _ extent: SIMD2<Float>, _ renderer: SCNSceneRenderer, renderSize: CGSize) -> CGRect? {
        let size = viewSize
        let transform = node.presentation.simdWorldTransform
        let half = extent / 2
        let corners: [SIMD2<Float>] = [[-half.x, -half.y], [half.x, -half.y], [half.x, half.y], [-half.x, half.y]]
        let projected = corners.map { corner -> SCNVector3 in
            let world = transform * SIMD4<Float>(corner.x, corner.y, 0, 1)
            return renderer.projectPoint(SCNVector3(world.x, world.y, world.z))
        }
        guard projected.allSatisfy({ $0.z > 0 && $0.z < 1 }) else { return nil }
        let sx = size.width / renderSize.width, sy = size.height / renderSize.height
        let xs = projected.map { CGFloat($0.x) * sx }, ys = projected.map { CGFloat($0.y) * sy }
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        // SceneKit counts from the bottom; SwiftUI from the top.
        return CGRect(x: minX, y: size.height - maxY, width: maxX - minX, height: maxY - minY).integral
    }

    /// The picture on the song machine's front: its buttons and display, as the app draws them.
    func setMachineFace(_ image: CGImage) {
        machineMaterial.diffuse.contents = image
        machineMaterial.emission.contents = image
    }

    func setJoinStand(code: NSImage?, chinese: Bool, hasWeb: Bool, uncovered: Bool) {
        guard joinStandPaper.diffuse.contents == nil || joinStandCode !== code
            || joinStandChinese != chinese || joinStandWeb != hasWeb || joinStandUncovered != uncovered else { return }
        joinStandCode = code
        joinStandChinese = chinese
        joinStandWeb = hasWeb
        joinStandUncovered = uncovered
        let qr = uncovered ? code?.cgImage(forProposedRect: nil, context: nil, hints: nil) : nil
        joinStandPaper.diffuse.contents = RoomTextures.joinSign(qr: qr, chinese: chinese, hasWeb: hasWeb)
    }

    // MARK: Building the room

    private static let amber = NSColor(red: 1, green: 0.55, blue: 0.12, alpha: 1)
    private static let teal = NSColor(red: 0.3, green: 0.95, blue: 0.8, alpha: 1)

    // The room: 4.6 m wide, 2.8 m high. The TV wall is at the back (z = −2.5); the window on the right.
    private static let left = -2.3, right = 2.3, back = -2.5, front = 3.2, ceiling = 2.8

    private func build() {
        scene.background.contents = NSColor.black
        scene.lightingEnvironment.contents = RoomTextures.environment()
        scene.lightingEnvironment.intensity = 0.54

        buildCamera()
        buildShell()
        buildPartySwitch()
        buildWindow()
        buildHallway()
        buildCabinet()
        buildTV()
        buildSpeakers()
        buildSofa()
        buildCoffeeTable()
        buildCorners()
        buildLights()
        buildParty()
    }

    private func buildCamera() {
        let camera = SCNCamera()
        camera.fieldOfView = CGFloat(Self.fieldOfView)
        camera.zNear = 0.02
        camera.zFar = 40
        camera.wantsHDR = true
        camera.wantsExposureAdaptation = false
        camera.exposureOffset = -1.1
        camera.averageGray = 0.18
        camera.whitePoint = 1.9
        camera.bloomIntensity = 0.30
        camera.bloomThreshold = 0.85
        camera.bloomBlurRadius = 14
        camera.screenSpaceAmbientOcclusionIntensity = 1.23
        camera.screenSpaceAmbientOcclusionRadius = 0.19
        camera.screenSpaceAmbientOcclusionNormalThreshold = 0.3
        camera.screenSpaceAmbientOcclusionDepthThreshold = 0.2
        camera.wantsDepthOfField = true
        camera.focalBlurSampleCount = 14
        camera.apertureBladeCount = 6
        camera.motionBlurIntensity = 0.08
        cameraNode.camera = camera
        rig.addChildNode(cameraNode)
        scene.rootNode.addChildNode(rig)
    }

    private func buildShell() {
        let width = Self.right - Self.left, depth = Self.front - Self.back
        let midZ = (Self.front + Self.back) / 2

        // Lacquered teak floorboards, running from the TV wall to the sofa.
        let floor = surface("floorwood", repeats: (width / 1.8, depth / 1.8), rough: 0.48, normal: 0.30, lacquer: 0.16)
        floor.clearCoatRoughness.contents = 0.36
        add(plane(width, depth, floor), at: (0, 0, midZ), euler: (-.pi / 2, 0, 0))

        let paint = { (w: Double, h: Double) in self.surface("paint", repeats: (w / 2, h / 2), normal: 0.5, twoSided: true) }
        let h = Self.ceiling
        // Back wall, front wall and ceiling.
        let wallpaper = paint(width, h)
        wallpaper.diffuse.contents = RoomTextures.leafWallpaper()
        wallpaper.roughness.contents = 0.88
        wallpaper.normal.intensity = 0.18
        wallpaper.diffuse.contentsTransform = SCNMatrix4MakeScale(CGFloat(width / 0.85), CGFloat(h / 0.85), 1)
        add(plane(width, h, wallpaper), at: (0, h / 2, Self.back))
        add(plane(width, h, paint(width, h)), at: (0, h / 2, Self.front), euler: (0, .pi, 0))
        add(plane(width, depth, paint(width, depth)), at: (0, h, midZ), euler: (.pi / 2, 0, 0))

        // Left wall, around the doorway to the hallway.
        let doorNear = -0.45, doorFar = -1.35, doorTop = 2.05
        wallX(Self.left, from: Self.back, to: doorFar, bottom: 0, top: h, facing: 1)
        wallX(Self.left, from: doorNear, to: Self.front, bottom: 0, top: h, facing: 1)
        wallX(Self.left, from: doorFar, to: doorNear, bottom: doorTop, top: h, facing: 1)
        // The door frame.
        let frameWood = surface("wood", repeats: (1, 1), tint: NSColor(white: 0.85, alpha: 1), lacquer: 0.4)
        add(box(0.16, 0.05, abs(doorNear - doorFar) + 0.1, frameWood), at: (Self.left + 0.0, doorTop + 0.025, (doorNear + doorFar) / 2))
        for z in [doorNear + 0.025, doorFar - 0.025] {
            add(box(0.16, doorTop, 0.05, frameWood), at: (Self.left, doorTop / 2, z))
        }
        // A light switch by the door, and an old good-luck 福 turned upside down.
        add(box(0.012, 0.12, 0.075, matte(NSColor(red: 0.86, green: 0.84, blue: 0.78, alpha: 1), rough: 0.5)), at: (Self.left + 0.006, 1.25, doorNear + 0.2))
        let fu = plane(0.3, 0.3, matte(RoomTextures.fu(), rough: 0.7))
        add(fu, at: (Self.left + 0.005, 1.6, 0.35), euler: (0, .pi / 2, .pi / 4))

        // Right wall, around the window.
        let winBack = -1.6, winFront = 0.2, sill = 0.95, top = 2.2
        wallX(Self.right, from: Self.back, to: winBack, bottom: 0, top: h, facing: -1)
        wallX(Self.right, from: winFront, to: Self.front, bottom: 0, top: h, facing: -1)
        wallX(Self.right, from: winBack, to: winFront, bottom: 0, top: sill, facing: -1)
        wallX(Self.right, from: winBack, to: winFront, bottom: top, top: h, facing: -1)

        // Wooden skirting boards along the walls.
        let skirt = surface("wood", repeats: (8, 0.1), tint: NSColor(white: 0.9, alpha: 1), lacquer: 0.3)
        add(box(width, 0.08, 0.012, skirt), at: (0, 0.04, Self.back + 0.006))
        add(box(0.012, 0.08, Self.front - doorNear, skirt), at: (Self.left + 0.006, 0.04, (Self.front + doorNear) / 2))
        add(box(0.012, 0.08, doorFar - Self.back, skirt), at: (Self.left + 0.006, 0.04, (doorFar + Self.back) / 2))
        add(box(0.012, 0.08, depth, skirt), at: (Self.right - 0.006, 0.04, midZ))

        // A round ceiling light, switched off.
        let fixture = cylinder(0.24, 0.06, matte(NSColor(red: 0.9, green: 0.9, blue: 0.86, alpha: 1), rough: 0.35))
        add(fixture, at: (0, h - 0.03, 0.4))

        // A split air conditioner high on the back wall, with its little green light.
        let ac = box(0.82, 0.27, 0.21, chamfer: 0.03, matte(NSColor(red: 0.88, green: 0.87, blue: 0.83, alpha: 1), rough: 0.4))
        add(ac, at: (1.45, 2.45, Self.back + 0.11))
        add(box(0.76, 0.012, 0.02, matte(NSColor(white: 0.25, alpha: 1), rough: 0.6)), at: (1.45, 2.33, Self.back + 0.215))
        add(sphere(0.004, glow(NSColor(red: 0.3, green: 1, blue: 0.4, alpha: 1), 2)), at: (1.78, 2.38, Self.back + 0.222))

        // A tear-off calendar and a clock.
        let calendar = plane(0.24, 0.34, matte(RoomTextures.calendar(), rough: 0.85))
        add(calendar, at: (1.9, 1.45, Self.back + 0.004), euler: (0, 0, 0.02))
        let clock = SCNNode()
        let face = cylinder(0.16, 0.035, matte(NSColor(white: 0.9, alpha: 1), rough: 0.4))
        face.eulerAngles.x = .pi / 2
        clock.addChildNode(face)
        let dial = plane(0.29, 0.29, matte(RoomTextures.clockFace(), rough: 0.3))
        dial.position.z = 0.0185
        clock.addChildNode(dial)
        let handMaterial = matte(NSColor(white: 0.08, alpha: 1), rough: 0.5)
        let hourHand = box(0.008, 0.075, 0.002, handMaterial)
        hourHand.position.y = 0.032
        clockHour.addChildNode(hourHand)
        clockHour.position.z = 0.021
        let minuteHand = box(0.005, 0.11, 0.002, handMaterial)
        minuteHand.position.y = 0.05
        clockMinute.addChildNode(minuteHand)
        clockMinute.position.z = 0.024
        clock.addChildNode(clockHour)
        clock.addChildNode(clockMinute)
        add(clock, at: (-0.12, 1.91, Self.back + 0.02))
    }

    private func buildPartySwitch() {
        let cream = matte(NSColor(red: 0.83, green: 0.79, blue: 0.65, alpha: 1), rough: 0.54)
        let rockerPlastic = matte(NSColor(red: 0.89, green: 0.84, blue: 0.69, alpha: 1), rough: 0.43)
        let dark = matte(NSColor(red: 0.22, green: 0.19, blue: 0.15, alpha: 1), rough: 0.72)
        let screw = matte(NSColor(white: 0.5, alpha: 1), rough: 0.43, metal: 0.61)
        let w = Double(Self.partySwitchSize.x), h = Double(Self.partySwitchSize.y)
        partySwitchPlate.name = "party-light-switch"
        partySwitchPlate.addChildNode(box(w, h, 0.018, chamfer: 0.008, cream))
        partySwitchPlate.addChildNode(at(box(0.070, 0.083, 0.003, chamfer: 0.007, dark), (0, -0.011, 0.010)))
        partyRocker.name = "party-light-rocker"
        partyRocker.addChildNode(box(0.061, 0.075, 0.012, chamfer: 0.005, rockerPlastic))
        partySwitchPlate.addChildNode(at(partyRocker, (0, -0.011, 0.019)))
        for x in [-0.055, 0.055] {
            let fastener = cylinder(0.0055, 0.002, screw, segments: 16)
            partySwitchPlate.addChildNode(at(fastener, (x, -0.063, 0.0105), euler: (.pi / 2, 0, 0)))
            partySwitchPlate.addChildNode(at(box(0.006, 0.0009, 0.0008, dark), (x, -0.063, 0.012), euler: (0, 0, 0.32)))
        }
        let sign = matte(RoomTextures.partySwitchLabel(), rough: 0.70)
        partySwitchPlate.addChildNode(at(plane(0.123, 0.035, sign), (0, 0.058, 0.010)))
        partyIndicator.lightingModel = .constant
        partyIndicator.diffuse.contents = NSColor(red: 0.22, green: 0.09, blue: 0.027, alpha: 1)
        partyIndicator.emission.contents = Self.amber
        partySwitchPlate.addChildNode(at(sphere(0.0037, partyIndicator), (0, -0.069, 0.010)))
        add(partySwitchPlate, at: (1.56, 1.34, Self.back + 0.013))
    }

    /// A piece of side wall at `x`, from z to z and bottom to top, facing into the room.
    private func wallX(_ x: Double, from z1: Double, to z2: Double, bottom: Double, top: Double, facing: Double) {
        let w = abs(z2 - z1), h = top - bottom
        let wall = plane(w, h, surface("paint", repeats: (w / 2, h / 2), normal: 0.5, twoSided: true))
        add(wall, at: (x, (top + bottom) / 2, (z1 + z2) / 2), euler: (0, facing * .pi / 2, 0))
    }

    private func buildWindow() {
        let x = Self.right, winBack = -1.6, winFront = 0.2, sill = 0.95, top = 2.2
        let midZ = (winBack + winFront) / 2, width = winFront - winBack, height = top - sill
        let reveal = 0.18
        let plaster = surface("paint", repeats: (0.3, 0.6), normal: 0.5, twoSided: true)
        // The thick concrete wall around the opening.
        add(plane(reveal, width, plaster), at: (x + reveal / 2, top, midZ), euler: (.pi / 2, 0, .pi / 2))
        add(plane(width, reveal, plaster), at: (x + reveal / 2, sill, midZ), euler: (-.pi / 2, .pi / 2, 0))
        add(plane(reveal, height, plaster), at: (x + reveal / 2, (top + sill) / 2, winBack), euler: (0, 0, 0))
        add(plane(reveal, height, plaster), at: (x + reveal / 2, (top + sill) / 2, winFront), euler: (0, .pi, 0))
        // A stone sill.
        add(box(0.24, 0.025, width + 0.1, matte(NSColor(red: 0.62, green: 0.6, blue: 0.56, alpha: 1), rough: 0.35)),
            at: (x + 0.06, sill + 0.012, midZ))

        // Aluminum sliding windows, one pushed a little open.
        let aluminum = surface("metal", repeats: (1, 1), tint: NSColor(red: 0.85, green: 0.8, blue: 0.7, alpha: 1), rough: 0.35, metal: 0.8)
        let frameX = x + 0.12
        add(box(0.06, 0.04, width, aluminum), at: (frameX, top - 0.02, midZ))
        add(box(0.06, 0.04, width, aluminum), at: (frameX, sill + 0.045, midZ))
        add(box(0.06, height, 0.04, aluminum), at: (frameX, (top + sill) / 2, winBack + 0.02))
        add(box(0.06, height, 0.04, aluminum), at: (frameX, (top + sill) / 2, winFront - 0.02))
        let glass = SCNMaterial()
        glass.lightingModel = .physicallyBased
        glass.diffuse.contents = NSColor(red: 0.04, green: 0.06, blue: 0.055, alpha: 1)
        glass.roughness.contents = 0.04
        glass.transparency = 0.22
        glass.blendMode = .alpha
        glass.isDoubleSided = true
        glass.writesToDepthBuffer = false
        let paneWidth = width / 2 + 0.03
        for (offset, z) in [(0.0, winBack + paneWidth / 2 + 0.25), (0.025, winFront - paneWidth / 2)] {
            let pane = SCNNode()
            let sheet = plane(paneWidth - 0.04, height - 0.1, glass)
            sheet.eulerAngles.y = -.pi / 2
            sheet.castsShadow = false
            pane.addChildNode(sheet)
            for side in [-1.0, 1.0] {
                let stile = box(0.025, height - 0.08, 0.03, aluminum)
                stile.position.z = side * (paneWidth / 2 - 0.015)
                pane.addChildNode(stile)
            }
            add(pane, at: (frameX - 0.012 + offset, (top + sill) / 2 + 0.01, z))
        }

        // Iron bars outside, painted white long ago.
        let iron = matte(NSColor(red: 0.62, green: 0.6, blue: 0.55, alpha: 1), rough: 0.6, metal: 0.4)
        let cage = SCNNode()
        let out = 0.38, cageBottom = sill - 0.08, cageTop = top + 0.12
        let cageHeight = cageTop - cageBottom
        var z = winBack - 0.05
        while z <= winFront + 0.06 {
            let bar = cylinder(0.007, cageHeight, iron, segments: 8)
            bar.position = SCNVector3(out, (cageTop + cageBottom) / 2, z)
            cage.addChildNode(bar)
            z += 0.11
        }
        for y in [cageBottom, cageBottom + 0.5, cageTop - 0.35, cageTop] {
            let rail = box(0.012, 0.025, width + 0.12, iron)
            rail.position = SCNVector3(out, y, midZ)
            cage.addChildNode(rail)
        }
        for zEdge in [winBack - 0.06, winFront + 0.06] {
            for y in [cageBottom, cageTop] {
                let arm = box(out, 0.025, 0.012, iron)
                arm.position = SCNVector3(out / 2 + 0.1, y, zEdge)
                cage.addChildNode(arm)
            }
        }
        cage.position = SCNVector3(x, 0, 0)
        add(cage)
        // A pot of something on the bars' ledge.
        add(cylinder(0.08, 0.13, matte(NSColor(red: 0.45, green: 0.24, blue: 0.15, alpha: 1), rough: 0.8)), at: (x + 0.3, cageBottom + 0.08, winFront - 0.3))

        // The buildings across the alley.
        let city = SCNMaterial()
        city.lightingModel = .constant
        city.diffuse.contents = RoomTextures.city()
        city.diffuse.intensity = 0.9
        let view = plane(34, 17, city)
        view.castsShadow = false
        add(view, at: (x + 7, 2.2, -2), euler: (0, -.pi / 2, 0))

        // Curtains: heavy ones bunched at the sides, lace across the middle.
        let rod = cylinder(0.012, width + 1.0, aluminum)
        rod.eulerAngles.x = .pi / 2
        add(rod, at: (x - 0.09, 2.48, midZ))
        let cloth = surface("cloth", repeats: (3, 4), tint: NSColor(red: 0.62, green: 0.44, blue: 0.38, alpha: 1), rough: 0.95, normal: 1)
        cloth.isDoubleSided = true
        for (zc, folds) in [(winBack - 0.2, 5.0), (winFront + 0.24, 4.0)] {
            let drape = SCNNode(geometry: Self.drape(width: 0.55, height: 2.4, folds: folds, depth: 0.075, material: cloth))
            drape.position = SCNVector3(x - 0.09, 0.06, zc)
            drape.eulerAngles.y = -.pi / 2
            add(drape)
        }
        let lace = SCNMaterial()
        lace.lightingModel = .physicallyBased
        lace.diffuse.contents = RoomTextures.image("lace")
        lace.diffuse.contentsTransform = SCNMatrix4MakeScale(3.5, 3, 1)
        lace.diffuse.wrapS = .repeat
        lace.diffuse.wrapT = .repeat
        lace.roughness.contents = 0.9
        lace.emission.contents = NSColor(red: 0.12, green: 0.075, blue: 0.04, alpha: 1)
        lace.isDoubleSided = true
        lace.writesToDepthBuffer = false
        lace.transparency = 0.75
        let sheer = SCNNode(geometry: Self.drape(width: width + 0.1, height: 1.5, folds: 9, depth: 0.022, material: lace))
        sheer.position = SCNVector3(x - 0.06, 0.97, midZ)
        sheer.eulerAngles.y = -.pi / 2
        sheer.castsShadow = false
        add(sheer)
    }

    private func buildHallway() {
        // A short hallway behind the left doorway, lit by a fluorescent tube.
        let x0 = Self.left - 1.2, z0 = -2.1, z1 = 0.3, h = Self.ceiling
        let w = Self.left - x0, d = z1 - z0
        let midX = (Self.left + x0) / 2, midZ = (z0 + z1) / 2
        let tiles = surface("floor", repeats: (w / 2.4, d / 2.4), normal: 0.6)
        add(plane(w, d, tiles), at: (midX, 0.001, midZ), euler: (-.pi / 2, 0, 0))
        let paint = surface("paint", repeats: (1, 1.4), tint: NSColor(red: 0.92, green: 0.96, blue: 0.93, alpha: 1), normal: 0.5, twoSided: true)
        add(plane(d, h, paint), at: (x0, h / 2, midZ), euler: (0, .pi / 2, 0))
        add(plane(w, h, paint), at: (midX, h / 2, z0))
        add(plane(w, h, paint), at: (midX, h / 2, z1), euler: (0, .pi, 0))
        add(plane(w, d, paint), at: (midX, h, midZ), euler: (.pi / 2, 0, 0))
        // The tube itself.
        let tube = cylinder(0.014, 0.9, glow(NSColor(red: 1, green: 0.9, blue: 0.74, alpha: 1), 3))
        tube.eulerAngles.x = .pi / 2
        tube.castsShadow = false
        add(tube, at: (x0 + 0.35, h - 0.05, -0.9))
        // Shoes on a rack: a dark shape at the far end.
        add(box(0.3, 0.9, 0.8, surface("wood", repeats: (1, 1), tint: NSColor(white: 0.7, alpha: 1), lacquer: 0.3)), at: (x0 + 0.16, 0.45, -1.55))
    }

    private func buildCabinet() {
        // A long cherry TV cabinet: two open shelves for the boxes and the amp, drawers in the middle.
        let wood = surface("wood", repeats: (2, 1), lacquer: 0.5)
        let cx = -0.15, depth = 0.45, z = Self.back + depth / 2 + 0.01
        let left = cx - 0.95
        add(box(1.9, 0.03, depth, chamfer: 0.004, wood), at: (cx, 0.455, z))
        add(box(1.9, 0.02, depth - 0.02, wood), at: (cx, 0.06, z))
        add(box(1.86, 0.05, depth - 0.06, matte(NSColor(white: 0.03, alpha: 1), rough: 0.8)), at: (cx, 0.025, z - 0.02))
        add(box(1.9, 0.38, 0.01, matte(NSColor(red: 0.08, green: 0.04, blue: 0.03, alpha: 1), rough: 0.8)), at: (cx, 0.26, Self.back + 0.016))
        for xEdge in [left, left + 0.565, left + 1.31, left + 1.875] {
            add(box(0.025, 0.38, depth, wood), at: (xEdge + 0.0125, 0.26, z))
        }
        // A drawer at the bottom of the middle.
        let brass = matte(NSColor(red: 0.72, green: 0.56, blue: 0.3, alpha: 1), rough: 0.35, metal: 0.9)
        let front = z + depth / 2
        for y in [0.165] {
            add(box(0.715, 0.17, 0.02, chamfer: 0.003, wood), at: (cx, y, front - 0.005))
            let handle = cylinder(0.006, 0.12, brass, segments: 12)
            handle.eulerAngles.z = .pi / 2
            add(handle, at: (cx, y, front + 0.02))
        }
        // Above it, the song machine (點歌機) on its own shelf, right under the TV: a wide gunmetal box whose
        // front has the buttons and the green display. Its picture comes from the app (`setMachineFace`).
        add(box(0.72, 0.012, depth - 0.02, wood), at: (cx, 0.256, z))
        let machine = SCNNode()
        machine.name = "tv"
        let gunmetal = surface("metal", repeats: (2, 1), tint: NSColor(white: 0.22, alpha: 1), rough: 0.4, metal: 0.6)
        let mc = Self.machineCenter
        let bodyDepth = 0.3
        machine.addChildNode(at(box(Double(Self.machineSize.x) + 0.02, Double(Self.machineSize.y) + 0.012, bodyDepth,
                                    chamfer: 0.006, gunmetal),
                                (Double(mc.x), Double(mc.y), Double(mc.z) - bodyDepth / 2 - 0.0005)))
        let rubber = matte(NSColor(white: 0.04, alpha: 1), rough: 0.8)
        for side in [-1.0, 1.0] {
            // Rubber feet.
            machine.addChildNode(at(cylinder(0.012, 0.01, rubber, segments: 16),
                                    (Double(mc.x) + side * 0.27, 0.267, Double(mc.z) - 0.05)))
        }
        machineMaterial.lightingModel = .physicallyBased
        machineMaterial.diffuse.contents = NSColor(white: 0.12, alpha: 1)
        machineMaterial.roughness.contents = 0.45
        machineMaterial.metalness.contents = 0.1
        machineMaterial.emission.intensity = 0.22
        machineFace.geometry = SCNPlane(width: CGFloat(Self.machineSize.x), height: CGFloat(Self.machineSize.y))
        machineFace.geometry?.firstMaterial = machineMaterial
        machineFace.simdPosition = mc
        machine.addChildNode(machineFace)
        add(machine)

        // Left shelf: the cable box under the VCR, with tapes on top.
        let lx = left + 0.295
        let black = matte(NSColor(white: 0.045, alpha: 1), rough: 0.45)
        add(box(0.36, 0.065, 0.26, chamfer: 0.004, black), at: (lx, 0.07 + 0.0325, z - 0.04))
        let cableFace = plane(0.07, 0.022, cableDisplay)
        add(cableFace, at: (lx + 0.09, 0.105, z - 0.04 + 0.1305))
        let silver = surface("metal", repeats: (3, 3), rough: 0.35, metal: 0.6)
        add(box(0.43, 0.09, 0.3, chamfer: 0.006, silver), at: (lx, 0.135 + 0.045, z - 0.02))
        add(box(0.24, 0.035, 0.005, matte(NSColor(white: 0.02, alpha: 1), rough: 0.3)), at: (lx - 0.06, 0.19, z + 0.131))
        let vcrFace = plane(0.075, 0.024, vcrDisplay)
        add(vcrFace, at: (lx + 0.12, 0.19, z + 0.1305))
        let tapeLabel = matte(NSColor(red: 0.85, green: 0.82, blue: 0.72, alpha: 1), rough: 0.8)
        for (i, offset) in [(0, 0.0), (1, 0.012), (2, -0.008)] {
            let tape = box(0.19, 0.025, 0.105, black)
            let label = plane(0.12, 0.016, tapeLabel)
            label.position.z = 0.0526
            tape.addChildNode(label)
            tape.eulerAngles.y = CGFloat(offset * 6)
            add(tape, at: (lx - 0.05 + offset, 0.225 + 0.0125 + Double(i) * 0.025, z + 0.02))
        }

        // Walnut cheeks, a single wide receiver and a recessed face between the two rails.
        let center = Self.ampCenter
        let amp = SCNNode()
        amp.name = "speaker"
        amp.simdPosition = center
        amp.addChildNode(at(box(0.493, 0.257, 0.32, chamfer: 0.006, gunmetal), (0, 0, -0.161)))
        for side in [-1.0, 1.0] {
            amp.addChildNode(at(box(0.013, 0.261, 0.33, chamfer: 0.003, wood), (side * 0.25, 0, -0.16)))
            amp.addChildNode(at(cylinder(0.018, 0.018, rubber), (side * 0.19, -0.136, -0.05)))
        }
        ampFace.geometry = SCNPlane(width: CGFloat(Self.ampSize.x), height: CGFloat(Self.ampSize.y))
        ampMaterial.roughness.contents = 0.54
        ampMaterial.emission.intensity = 0.32
        ampFace.geometry?.firstMaterial = ampMaterial
        amp.addChildNode(ampFace)
        let knobMetal = surface("metal", repeats: (1, 1), tint: NSColor(white: 0.72, alpha: 1), rough: 0.32, metal: 0.65)
        let mark = glow(Self.amber, 1.15)
        for knob in SpeakerKnob.allCases {
            let holder = SCNNode()
            holder.name = "knob-\(knob.rawValue)"
            let cap = cylinder(0.023, 0.012, knobMetal, segments: 64)
            cap.eulerAngles.x = .pi / 2
            cap.position.z = 0.007
            holder.addChildNode(cap)
            let skirt = cylinder(0.026, 0.003, rubber, segments: 64)
            skirt.eulerAngles.x = .pi / 2
            skirt.position.z = 0.002
            holder.addChildNode(skirt)
            let pointer = box(0.002, 0.011, 0.001, mark)
            pointer.position = SCNVector3(0, 0.016, 0.0135)
            holder.addChildNode(pointer)
            let point = AmpLayout.center(knob)
            holder.position = SCNVector3((point.x / AmpLayout.width - 0.5) * CGFloat(Self.ampSize.x),
                                         (0.5 - point.y / AmpLayout.height) * CGFloat(Self.ampSize.y), 0)
            amp.addChildNode(holder)
            knobNodes[knob] = holder
        }
        add(amp)

        // Two corded mics wait on the cabinet top, next to the TV.
        // Near the front edge, so they lie below the QR stand rather than across it.
        mic(at: (0.55, 0.47 + 0.02, z + 0.14), turn: 0.3)
        mic(at: (0.66, 0.47 + 0.02, z + 0.19), turn: -0.15)
        let cables: [[SIMD3<Float>]] = [
            [[0.628, 0.49, -2.100], [0.662, 0.477, -2.093], [0.727, 0.474, -2.163],
             [0.752, 0.474, -2.267], [0.733, 0.475, -2.343], [0.757, 0.472, -2.423]],
            [[0.741, 0.490, -2.088], [0.765, 0.477, -2.150], [0.776, 0.474, -2.278],
             [0.779, 0.474, -2.375], [0.791, 0.470, -2.436]],
        ]
        add(wireBundle(cables, radius: 0.0026, material: rubber))
        // Right of the TV, behind the mics, a little smaller than the one on the table. The photo balances it on the left.
        buildJoinStand(tvJoinStand, face: tvJoinStandFace, at: (0.62, 0.47, -2.27), yaw: -0.25, scale: 0.85)
    }

    private func mic(at p: (Double, Double, Double), turn: Double) {
        let node = SCNNode()
        let body = cylinder(0.016, 0.17, matte(NSColor(white: 0.06, alpha: 1), rough: 0.45, metal: 0.2))
        node.addChildNode(body)
        let head = sphere(0.027, surface("metal", repeats: (4, 4), tint: NSColor(white: 0.55, alpha: 1), rough: 0.55, metal: 0.9))
        head.position.y = 0.1
        node.addChildNode(head)
        node.eulerAngles = SCNVector3(0, turn, .pi / 2)
        add(node, at: p)
    }

    private func buildTV() {
        let tv = SCNNode()
        tv.name = "tv"
        let c = Self.screenCenter
        let silver = surface("metal", repeats: (4, 4), tint: NSColor(red: 0.8, green: 0.8, blue: 0.82, alpha: 1), rough: 0.32, metal: 0.55)
        let dark = matte(NSColor(white: 0.07, alpha: 1), rough: 0.5)
        let baseY = 0.47
        let x = Double(c.x), f = Double(Self.bezelFront)
        let screenW = Double(Self.screenSize.x), screenH = Double(Self.screenSize.y)
        // The opening in the bezel, a little bigger than the glass, and the silver front around it:
        // thin at the sides and top, a strip for the speaker slots below.
        let holeW = screenW + 0.012, holeH = screenH + 0.012
        let side = 0.055, topBorder = 0.045, bottomBorder = 0.1
        let outerW = holeW + 2 * side, outerH = holeH + topBorder + bottomBorder
        let bottomY = baseY + 0.025
        let bezelCenterY = bottomY + outerH / 2
        let depth = 0.075
        // Foot, a slimmer back and the tube's hump behind.
        tv.addChildNode(at(box(0.44, 0.025, 0.28, chamfer: 0.006, dark), (x, baseY + 0.0125, f - 0.2)))
        tv.addChildNode(at(box(outerW - 0.12, outerH - 0.08, 0.26, chamfer: 0.05, dark), (x, bezelCenterY - 0.01, f - depth - 0.13)))
        tv.addChildNode(at(box(0.5, 0.36, 0.12, chamfer: 0.05, dark), (x, bezelCenterY - 0.02, f - depth - 0.3)))
        // The bezel: one silver piece with a hole for the glass, so the screen sits inside it.
        let outline = NSBezierPath(roundedRect: NSRect(x: -outerW / 2, y: -outerH / 2, width: outerW, height: outerH),
                                   xRadius: 0.02, yRadius: 0.02)
        let holeY = -outerH / 2 + bottomBorder
        outline.append(NSBezierPath(roundedRect: NSRect(x: -holeW / 2, y: holeY, width: holeW, height: holeH),
                                    xRadius: 0.012, yRadius: 0.012))
        outline.windingRule = .evenOdd
        outline.flatness = 0.001
        let shape = SCNShape(path: outline, extrusionDepth: depth)
        shape.chamferRadius = 0.008
        shape.materials = [silver, dark, silver, silver, dark]
        tv.addChildNode(at(SCNNode(geometry: shape), (x, bezelCenterY, f - depth / 2)))
        // Inside the opening: dark walls from the bezel's front back to the glass, lit by the room, so the picture
        // looks set into the set. A black backing behind the glass.
        let glassZ = Double(c.z)
        let well = f - glassZ
        let inner = matte(NSColor(white: 0.09, alpha: 1), rough: 0.55)
        let cy = Double(c.y)
        tv.addChildNode(at(plane(well, holeH, inner), (x - holeW / 2 + 0.0008, cy, glassZ + well / 2), euler: (0, .pi / 2, 0)))
        tv.addChildNode(at(plane(well, holeH, inner), (x + holeW / 2 - 0.0008, cy, glassZ + well / 2), euler: (0, -.pi / 2, 0)))
        tv.addChildNode(at(plane(holeW, well, inner), (x, cy + holeH / 2 - 0.0008, glassZ + well / 2), euler: (.pi / 2, 0, 0)))
        tv.addChildNode(at(plane(holeW, well, inner), (x, cy - holeH / 2 + 0.0008, glassZ + well / 2), euler: (-.pi / 2, 0, 0)))
        tv.addChildNode(at(plane(holeW, holeH, matte(NSColor(white: 0.02, alpha: 1), rough: 0.4)), (x, cy, glassZ - 0.002)))
        screenNode.geometry = SCNPlane(width: CGFloat(Self.screenSize.x), height: CGFloat(Self.screenSize.y))
        screenNode.geometry?.firstMaterial = screenMaterial
        screenNode.simdPosition = c
        tv.addChildNode(screenNode)
        // The bezel's shadow on the glass: darker under the top lip, soft along the sides.
        let shade = SCNMaterial()
        shade.lightingModel = .constant
        shade.diffuse.contents = RoomTextures.tubeShadow()
        shade.writesToDepthBuffer = false
        shade.blendMode = .alpha
        let shadow = plane(screenW, screenH, shade)
        shadow.castsShadow = false
        shadow.renderingOrder = 5
        tv.addChildNode(at(shadow, (x, cy, glassZ + 0.0006)))
        // Speaker slots, a badge and the power light along the bottom.
        let slots = matte(RoomTextures.slots(), rough: 0.6)
        let stripY = bottomY + bottomBorder / 2
        for side in [-1.0, 1.0] {
            tv.addChildNode(at(plane(0.22, 0.05, slots), (x + side * 0.3, stripY, f + 0.0005)))
        }
        tv.addChildNode(at(plane(0.18, 0.03, matte(RoomTextures.badge(), rough: 0.4, metal: 0.4)), (x, stripY, f + 0.0005)))
        tv.addChildNode(at(sphere(0.004, glow(NSColor(red: 1, green: 0.2, blue: 0.1, alpha: 1), 1.5)), (x + outerW / 2 - 0.05, stripY - 0.005, f + 0.001)))
        add(tv)

        // Stuff on top of the cabinet left of the TV: a photo and a stack of discs. The small QR stand is on the right.
        let photo = SCNNode()
        let frame = box(0.19, 0.14, 0.015, surface("wood", repeats: (1, 1), tint: NSColor(white: 0.6, alpha: 1), lacquer: 0.5))
        photo.addChildNode(frame)
        photo.addChildNode(at(plane(0.165, 0.11, matte(RoomTextures.photo(), rough: 0.3)), (0, 0, 0.0076)))
        photo.eulerAngles = SCNVector3(-0.18, 0.25, 0)
        add(photo, at: (-0.90, 0.47 + 0.068, -2.16))
        for i in 0..<4 {
            let disc = box(0.14, 0.01, 0.125, matte(NSColor(white: i % 2 == 0 ? 0.08 : 0.75, alpha: 1), rough: 0.3))
            disc.eulerAngles.y = CGFloat(Double(i) * 0.07 - 0.1)
            add(disc, at: (-1.0, 0.475 + Double(i) * 0.0105, -2.36))
        }
    }

    private func buildSpeakers() {
        let cabinet = surface("wood", repeats: (1, 2), tint: NSColor(white: 0.32, alpha: 1), rough: 0.55)
        let baffle = matte(NSColor(white: 0.035, alpha: 1), rough: 0.7)
        let rubber = matte(NSColor(white: 0.05, alpha: 1), rough: 0.8)
        let paper = matte(NSColor(white: 0.09, alpha: 1), rough: 0.85)
        let chrome = surface("metal", repeats: (1, 1), rough: 0.25, metal: 1)
        for x in [-1.43, 1.13] {
            let speaker = SCNNode()
            speaker.name = "speaker"
            speaker.addChildNode(box(0.3, 0.92, 0.32, chamfer: 0.01, cabinet))
            speaker.addChildNode(at(box(0.29, 0.9, 0.005, baffle), (0, 0, 0.16)))
            // The woofer: rubber surround, paper cone that moves, and a dust cap.
            let woofer = SCNNode()
            let surround = SCNTorus(ringRadius: 0.108, pipeRadius: 0.011)
            surround.ringSegmentCount = 96
            surround.firstMaterial = rubber
            let ring = SCNNode(geometry: surround)
            ring.eulerAngles.x = .pi / 2
            woofer.addChildNode(ring)
            let cone = SCNNode(geometry: SCNCone(topRadius: 0.1, bottomRadius: 0.025, height: 0.045))
            cone.geometry?.firstMaterial = paper
            cone.eulerAngles.x = .pi / 2
            cone.position.z = -0.012
            woofer.addChildNode(cone)
            woofer.addChildNode(at(sphere(0.03, rubber), (0, 0, -0.03)))
            woofer.position = SCNVector3(0, -0.12, 0.165)
            speaker.addChildNode(woofer)
            woofers.append(woofer)
            // A chrome trim ring, the horn tweeter and the bass port.
            let trim = SCNNode(geometry: SCNTube(innerRadius: 0.118, outerRadius: 0.126, height: 0.008))
            (trim.geometry as? SCNTube)?.radialSegmentCount = 96
            trim.geometry?.firstMaterial = chrome
            trim.eulerAngles.x = .pi / 2
            trim.position = SCNVector3(0, -0.12, 0.165)
            speaker.addChildNode(trim)
            speaker.addChildNode(at(box(0.16, 0.07, 0.02, chamfer: 0.01, rubber), (0, 0.3, 0.165)))
            speaker.addChildNode(at(box(0.11, 0.035, 0.01, matte(NSColor.black, rough: 0.9)), (0, 0.3, 0.172)))
            speaker.addChildNode(at(cylinder(0.025, 0.01, matte(NSColor.black, rough: 0.9)), (0, -0.37, 0.161), euler: (.pi / 2, 0, 0)))
            speaker.position = SCNVector3(x, 0.46, -2.27)
            add(speaker)
        }

        // On the left speaker: a crocheted doily and a pothos in a pot, trailing down.
        let doily = plane(0.3, 0.3, laceMaterial(RoomTextures.doily()))
        doily.castsShadow = false
        add(doily, at: (-1.43, 0.921, -2.27), euler: (-.pi / 2, 0, 0.3))
        let pot = SCNNode()
        pot.addChildNode(cylinder(0.07, 0.11, matte(NSColor(red: 0.86, green: 0.84, blue: 0.78, alpha: 1), rough: 0.3)))
        pot.addChildNode(at(cylinder(0.064, 0.005, matte(NSColor(red: 0.12, green: 0.08, blue: 0.05, alpha: 1), rough: 0.95)), (0, 0.05, 0)))
        add(pot, at: (-1.43, 0.92 + 0.055, -2.28))
        plant(at: SIMD3(-1.43, 1.03, -2.28))

    }

    private func plant(at center: SIMD3<Float>) {
        let leaf = SCNMaterial()
        leaf.lightingModel = .physicallyBased
        leaf.diffuse.contents = RoomTextures.leaf()
        leaf.roughness.contents = 0.45
        leaf.isDoubleSided = true
        var dice = RoomTextures.Dice(state: 41)
        for i in 0..<34 {
            let hanging = i >= 16
            let node = plane(0.07, 0.09, leaf)
            let angle = Double.random(in: 0...(2 * .pi), using: &dice)
            let reach = hanging ? Double.random(in: 0.12...0.2, using: &dice) : Double.random(in: 0.02...0.11, using: &dice)
            var y = Double.random(in: 0...0.12, using: &dice)
            var x = cos(angle) * reach, z = sin(angle) * reach * 0.8
            if hanging {
                // Vines fall down the front and side of the speaker.
                x = Double.random(in: -0.16...0.0, using: &dice)
                z = Double.random(in: 0.05...0.2, using: &dice)
                y = -Double.random(in: 0.02...0.55, using: &dice)
            }
            node.position = SCNVector3(Double(center.x) + x, Double(center.y) + y, Double(center.z) + z)
            node.eulerAngles = SCNVector3(Double.random(in: -1.4...(-0.3), using: &dice), angle,
                                          Double.random(in: -0.6...0.6, using: &dice))
            add(node)
        }
    }

    private func buildSofa() {
        // A three-seat leather sofa facing the TV. The room view is from its middle seat.
        let leather = surface("leather", repeats: (3, 3), normal: 0.35)
        let sofa = SCNNode()
        sofa.addChildNode(at(box(2.0, 0.24, 0.86, chamfer: 0.04, leather), (0, 0.17, 0)))
        for side in [-1.0, 1.0] {
            sofa.addChildNode(at(box(0.2, 0.62, 0.9, chamfer: 0.08, leather), (side * 0.9, 0.36, 0.01)))
        }
        // The back, leaning a little.
        let backrest = box(1.62, 0.56, 0.2, chamfer: 0.07, leather)
        backrest.position = SCNVector3(0, 0.6, 0.34)
        backrest.eulerAngles.x = 0.12
        sofa.addChildNode(backrest)
        let rounded = box(2.0, 0.5, 0.14, chamfer: 0.06, leather)
        rounded.position = SCNVector3(0, 0.55, 0.42)
        sofa.addChildNode(rounded)
        var dice = RoomTextures.Dice(state: 7)
        for i in 0..<3 {
            let cushion = box(0.53, 0.15, 0.66, chamfer: 0.06, leather)
            cushion.position = SCNVector3(Double(i - 1) * 0.54, 0.36, -0.08)
            cushion.eulerAngles = SCNVector3(Double.random(in: -0.03...0.02, using: &dice), Double.random(in: -0.02...0.02, using: &dice),
                                             Double.random(in: -0.02...0.02, using: &dice))
            sofa.addChildNode(cushion)
            let back = box(0.52, 0.42, 0.17, chamfer: 0.08, leather)
            back.position = SCNVector3(Double(i - 1) * 0.54, 0.66, 0.2)
            back.eulerAngles.x = 0.2
            sofa.addChildNode(back)
        }
        let feet = matte(NSColor(white: 0.05, alpha: 1), rough: 0.5)
        for x in [-0.95, 0.95] {
            for z in [-0.38, 0.38] {
                sofa.addChildNode(at(cylinder(0.025, 0.05, feet), (x, 0.025, z)))
            }
        }
        // A knitted blanket over the left arm, and a cushion in the right corner.
        let knit = surface("knit", repeats: (2, 2), tint: NSColor(red: 0.72, green: 0.56, blue: 0.42, alpha: 1), rough: 0.95, normal: 1)
        let blanket = box(0.5, 0.06, 0.62, chamfer: 0.03, knit)
        blanket.position = SCNVector3(-0.78, 0.68, 0.0)
        blanket.eulerAngles = SCNVector3(0.05, 0.12, -0.35)
        sofa.addChildNode(blanket)
        let pillow = box(0.42, 0.4, 0.13, chamfer: 0.06,
                         surface("cloth", repeats: (2, 2), tint: NSColor(red: 0.5, green: 0.16, blue: 0.14, alpha: 1), rough: 0.9))
        pillow.position = SCNVector3(0.62, 0.6, 0.1)
        pillow.eulerAngles = SCNVector3(0.3, -0.35, 0.25)
        sofa.addChildNode(pillow)
        sofa.position = SCNVector3(-0.15, 0, 1.6)
        sofa.eulerAngles.y = 0.02
        add(sofa)

        // A small side table with a lamp at the sofa's right end.
        let wood = surface("wood", repeats: (1, 1), lacquer: 0.5)
        let table = SCNNode()
        table.addChildNode(at(box(0.45, 0.03, 0.45, chamfer: 0.005, wood), (0, 0.535, 0)))
        table.addChildNode(at(box(0.42, 0.02, 0.42, wood), (0, 0.12, 0)))
        for x in [-0.2, 0.2] {
            for z in [-0.2, 0.2] {
                table.addChildNode(at(box(0.035, 0.52, 0.035, wood), (x, 0.26, z)))
            }
        }
        table.position = SCNVector3(-1.55, 0, 1.45)
        add(table)
        let lampNode = SCNNode()
        lampNode.addChildNode(at(sphere(0.085, matte(NSColor(red: 0.55, green: 0.42, blue: 0.3, alpha: 1), rough: 0.25)), (0, 0.09, 0)))
        lampNode.addChildNode(at(cylinder(0.008, 0.2, surface("metal", repeats: (1, 1), rough: 0.3, metal: 1)), (0, 0.24, 0)))
        let shade = SCNMaterial()
        shade.lightingModel = .physicallyBased
        shade.diffuse.contents = NSColor(red: 0.9, green: 0.82, blue: 0.66, alpha: 1)
        shade.emission.contents = NSColor(red: 1, green: 0.62, blue: 0.3, alpha: 1)
        shade.emission.intensity = 0.55
        shade.roughness.contents = 0.9
        shade.isDoubleSided = true
        let cone = SCNNode(geometry: SCNCone(topRadius: 0.11, bottomRadius: 0.17, height: 0.2))
        cone.geometry?.firstMaterial = shade
        cone.position.y = 0.38
        cone.castsShadow = false
        lampNode.addChildNode(cone)
        lampNode.position = SCNVector3(-1.55, 0.55, 1.45)
        add(lampNode)

        // Blue-and-white slippers kicked off by the sofa.
        slippers(at: (0.95, 0.85), turn: 0.4)
        slippers(at: (-1.1, 0.8), turn: -0.9)
    }

    private func slippers(at p: (Double, Double), turn: Double) {
        let sole = matte(NSColor(red: 0.85, green: 0.86, blue: 0.84, alpha: 1), rough: 0.6)
        let strap = matte(NSColor(red: 0.12, green: 0.25, blue: 0.62, alpha: 1), rough: 0.5)
        for (i, offset) in [(-0.07, 0.0), (0.07, 0.05)].enumerated() {
            let slipper = SCNNode()
            slipper.addChildNode(box(0.1, 0.018, 0.26, chamfer: 0.008, sole))
            slipper.addChildNode(at(box(0.104, 0.03, 0.07, chamfer: 0.012, strap), (0, 0.018, -0.06)))
            slipper.position = SCNVector3(p.0 + offset.0 * cos(turn), 0.009, p.1 + offset.1 + offset.0 * sin(turn))
            slipper.eulerAngles.y = CGFloat(turn + (i == 0 ? 0.1 : -0.15))
            add(slipper)
        }
    }

    private func buildCoffeeTable() {
        let table = SCNNode()
        let wood = surface("wood", repeats: (2, 1), lacquer: 0.5)
        table.addChildNode(at(box(1.1, 0.04, 0.55, chamfer: 0.006, wood), (0, 0.38, 0)))
        table.addChildNode(at(box(1.0, 0.02, 0.46, wood), (0, 0.1, 0)))
        for x in [-0.51, 0.51] {
            for z in [-0.235, 0.235] {
                table.addChildNode(at(box(0.05, 0.4, 0.05, wood), (x, 0.2, z)))
            }
        }
        // Glass on top.
        let glass = SCNMaterial()
        glass.lightingModel = .physicallyBased
        glass.diffuse.contents = NSColor(red: 0.02, green: 0.035, blue: 0.03, alpha: 1)
        glass.roughness.contents = 0.03
        glass.transparency = 0.18
        glass.blendMode = .alpha
        table.addChildNode(at(box(1.14, 0.01, 0.59, glass), (0, 0.405, 0)))
        // Yesterday's papers on the shelf below.
        let paper = matte(RoomTextures.newspaper(), rough: 0.9)
        for i in 0..<3 {
            let sheet = box(0.42, 0.006, 0.3, paper)
            sheet.eulerAngles.y = CGFloat(Double(i) * 0.11 - 0.12)
            table.addChildNode(at(sheet, (-0.15 + Double(i) * 0.05, 0.113 + Double(i) * 0.006, 0.02)))
        }
        table.position = SCNVector3(-0.2, 0, 0.3)
        add(table)

        let top = 0.41
        let x0 = -0.2, z0 = 0.3
        buildJoinStand(joinStand, face: joinStandFace, at: (x0 - 0.20, top, z0 - 0.24), yaw: 0.40)
        buildTeaTray(at: (x0 + 0.02, top, z0 - 0.10))
        buildSongBook(at: (x0 - 0.18, top, z0 + 0.065))
        buildManual(at: (x0 - 0.43, top, z0 + 0.14))
        buildTableRemote(at: (x0 + 0.03, top, z0 + 0.09))
        buildTissues(at: (x0 + 0.29, top, z0 - 0.19))
        buildSnacks(at: (x0 + 0.245, top, z0 - 0.038))
        buildBeer(at: (x0 + 0.46, top, z0 - 0.13))
        buildBeerCan(at: (x0 + 0.45, top, z0 + 0.10))
    }

    private func buildTeaTray(at center: (Double, Double, Double)) {
        let tray = SCNNode()
        let lacquer = surface("wood", repeats: (2, 1), tint: NSColor(red: 0.55, green: 0.25, blue: 0.18, alpha: 1),
                              rough: 0.35, lacquer: 0.45)
        tray.addChildNode(at(box(0.235, 0.008, 0.145, chamfer: 0.006, lacquer), (0, 0.004, 0)))
        for side in [-1.0, 1.0] {
            tray.addChildNode(at(box(0.229, 0.009, 0.006, chamfer: 0.002, lacquer), (0, 0.010, side * 0.068)))
            tray.addChildNode(at(box(0.006, 0.009, 0.133, chamfer: 0.002, lacquer), (side * 0.113, 0.010, 0)))
        }
        let glaze = matte(NSColor(red: 0.83, green: 0.80, blue: 0.67, alpha: 1), rough: 0.27)
        glaze.clearCoat.contents = 0.48
        let band = matte(NSColor(red: 0.18, green: 0.35, blue: 0.32, alpha: 1), rough: 0.32)
        let tea = matte(NSColor(red: 0.35, green: 0.16, blue: 0.044, alpha: 1), rough: 0.25)
        let cupProfile: [(Double, Double)] = [
            (0, 0.002), (0.013, 0.002), (0.016, 0.004), (0.018, 0.009), (0.022, 0.021),
            (0.027, 0.036), (0.028, 0.040), (0.026, 0.041), (0.025, 0.039),
            (0.020, 0.024), (0.013, 0.012), (0, 0.011),
        ]
        for (x, z, fill) in [(-0.051, 0.018, 0.031), (0.043, -0.016, 0.023)] {
            let cup = SCNNode()
            cup.addChildNode(turnedPiece(cupProfile, material: glaze))
            cup.addChildNode(at(cylinder(0.013, 0.003, glaze), (0, 0.0015, 0)))
            let rim = SCNTorus(ringRadius: 0.0268, pipeRadius: 0.0008)
            rim.firstMaterial = band
            cup.addChildNode(at(SCNNode(geometry: rim), (0, 0.039, 0)))
            let teaRadius = 0.020 + (fill - 0.024) * 0.33
            cup.addChildNode(at(cylinder(teaRadius, 0.002, tea), (0, fill, 0)))
            tray.addChildNode(at(cup, (x, 0.008, z)))
        }
        add(tray, at: center, euler: (0, 0.20, 0))
    }

    private func buildSongBook(at center: (Double, Double, Double)) {
        let songBook = SCNNode()
        songBook.name = "songbook"
        let cover = matte(RoomTextures.songBook(), rough: 0.55)
        let cloth = surface("cloth", repeats: (2, 1), tint: NSColor(red: 0.46, green: 0.095, blue: 0.075, alpha: 1),
                            rough: 0.75)
        let paper = matte(NSColor(red: 0.79, green: 0.74, blue: 0.61, alpha: 1), rough: 0.91)
        let crease = matte(NSColor(red: 0.54, green: 0.49, blue: 0.35, alpha: 1), rough: 0.92)
        songBook.addChildNode(at(box(0.218, 0.004, 0.282, chamfer: 0.0016, cloth), (0, 0.002, 0)))
        songBook.addChildNode(at(box(0.206, 0.016, 0.269, chamfer: 0.0015, paper), (0.002, 0.012, 0)))
        songBook.addChildNode(at(box(0.010, 0.023, 0.282, chamfer: 0.002, cloth), (-0.105, 0.0115, 0)))
        let top = SCNBox(width: 0.218, height: 0.004, length: 0.282, chamferRadius: 0.0016)
        top.materials = [cloth, cloth, cloth, cloth, cover, cloth]
        songBook.addChildNode(at(SCNNode(geometry: top), (0, 0.022, 0)))
        for n in 0..<4 {
            songBook.addChildNode(at(box(0.195, 0.00035, 0.001, crease), (0.004, 0.007 + Double(n) * 0.003, 0.1346)))
        }
        add(songBook, at: center, euler: (0, -0.28, 0))
    }

    /// The thin booklet that came in the box with the machine. Click it to read how to connect a mic.
    private func buildManual(at center: (Double, Double, Double)) {
        let manual = SCNNode()
        manual.name = "manual"
        let cover = matte(RoomTextures.manualCover(), rough: 0.6)
        let card = matte(NSColor(red: 0.50, green: 0.11, blue: 0.09, alpha: 1), rough: 0.7)
        let paper = matte(NSColor(red: 0.86, green: 0.82, blue: 0.71, alpha: 1), rough: 0.9)
        manual.addChildNode(at(box(0.148, 0.0015, 0.205, chamfer: 0.0006, card), (0, 0.00075, 0)))
        manual.addChildNode(at(box(0.144, 0.004, 0.201, chamfer: 0.0006, paper), (0.001, 0.0035, 0)))
        let top = SCNBox(width: 0.148, height: 0.0015, length: 0.205, chamferRadius: 0.0006)
        top.materials = [card, card, card, card, cover, card]
        manual.addChildNode(at(SCNNode(geometry: top), (0, 0.00625, 0)))
        // Staples on the spine.
        let steel = matte(NSColor(white: 0.7, alpha: 1), rough: 0.3)
        for z in [-0.06, 0.06] {
            manual.addChildNode(at(box(0.002, 0.0008, 0.014, steel), (-0.071, 0.0072, z)))
        }
        add(manual, at: center, euler: (0, 0.22, 0))
    }

    private func buildTableRemote(at center: (Double, Double, Double)) {
        let remote = SCNNode()
        let plastic = matte(NSColor(red: 0.11, green: 0.12, blue: 0.12, alpha: 1), rough: 0.45)
        let rubber = matte(NSColor(white: 0.24, alpha: 1), rough: 0.8)
        let amber = matte(NSColor(red: 0.62, green: 0.40, blue: 0.20, alpha: 1), rough: 0.7)
        remote.addChildNode(at(box(0.050, 0.016, 0.144, chamfer: 0.006, plastic), (0, 0.008, 0)))
        remote.addChildNode(at(box(0.032, 0.006, 0.007, chamfer: 0.002,
                                   matte(NSColor(red: 0.14, green: 0.025, blue: 0.022, alpha: 1), rough: 0.19)),
                               (0, 0.009, -0.073)))
        for row in 0..<4 {
            for column in -1...1 {
                let material = row == 0 && column == -1 ? amber : rubber
                remote.addChildNode(at(box(0.008, 0.0028, 0.008, chamfer: 0.001, material),
                                       (Double(column) * 0.011, 0.017, -0.042 + Double(row) * 0.016)))
            }
        }
        remote.addChildNode(at(box(0.026, 0.003, 0.011, chamfer: 0.001, rubber), (0, 0.017, 0.036)))
        add(remote, at: center, euler: (0, 0.36, 0))
    }

    private func buildTissues(at center: (Double, Double, Double)) {
        let holder = SCNNode()
        let paper = matte(NSColor(red: 0.69, green: 0.73, blue: 0.65, alpha: 1), rough: 0.88)
        let print = matte(RoomTextures.tissueLabel(), rough: 0.82)
        let carton = SCNBox(width: 0.183, height: 0.067, length: 0.108, chamferRadius: 0.003)
        carton.materials = [print, paper, paper, paper, paper, paper]
        holder.addChildNode(at(SCNNode(geometry: carton), (0, 0.0335, 0)))
        let opening = SCNPlane(width: 0.108, height: 0.020)
        opening.cornerRadius = 0.009
        opening.firstMaterial = matte(NSColor(red: 0.12, green: 0.16, blue: 0.13, alpha: 1), rough: 0.95)
        holder.addChildNode(at(SCNNode(geometry: opening), (0, 0.0675, 0), euler: (-.pi / 2, 0, 0)))
        let thinPaper = matte(NSColor(red: 0.91, green: 0.88, blue: 0.79, alpha: 1), rough: 0.97)
        thinPaper.isDoubleSided = true
        let folded = Self.drape(width: 0.094, height: 0.045, folds: 1.5, depth: 0.009, material: thinPaper)
        holder.addChildNode(at(SCNNode(geometry: folded), (0, 0.0675, 0), euler: (-0.48, 0.05, -0.13)))
        add(holder, at: center, euler: (0, 0.17, 0))
    }

    private func buildSnacks(at center: (Double, Double, Double)) {
        let snack = SCNNode()
        let glaze = matte(NSColor(red: 0.78, green: 0.80, blue: 0.70, alpha: 1), rough: 0.26)
        let dish: [(Double, Double)] = [
            (0, 0.002), (0.048, 0.002), (0.061, 0.006), (0.072, 0.014),
            (0.075, 0.018), (0.072, 0.020), (0.065, 0.015), (0.050, 0.010), (0, 0.010),
        ]
        snack.addChildNode(turnedPiece(dish, material: glaze))
        let shellColors = [
            NSColor(red: 0.66, green: 0.40, blue: 0.19, alpha: 1),
            NSColor(red: 0.53, green: 0.29, blue: 0.13, alpha: 1),
            NSColor(red: 0.73, green: 0.53, blue: 0.28, alpha: 1),
        ].map { matte($0, rough: 0.89) }
        for i in 0..<16 {
            let angle = Double(i) * 2.399, radius = 0.052 * sqrt(Double(i) / 16)
            let pair = SCNNode()
            for (offset, size) in [(-0.004, 0.0054), (0.004, 0.0046)] {
                let geometry = SCNSphere(radius: size)
                geometry.segmentCount = 12
                geometry.firstMaterial = shellColors[i % shellColors.count]
                let half = SCNNode(geometry: geometry)
                half.scale = SCNVector3(1.3, 0.72, 1)
                pair.addChildNode(at(half, (offset, 0, 0)))
            }
            snack.addChildNode(at(pair, (radius * cos(angle), 0.015 + Double(i % 3) * 0.002, radius * sin(angle)),
                                  euler: (0, angle * 1.3, 0)))
        }
        add(snack, at: center)
    }

    private func buildBeer(at center: (Double, Double, Double)) {
        let bottle = SCNNode()
        bottle.name = "beer"
        let glass = matte(NSColor(red: 0.13, green: 0.24, blue: 0.09, alpha: 1), rough: 0.2)
        glass.clearCoat.contents = 0.8
        glass.clearCoatRoughness.contents = 0.09
        let profile: [(Double, Double)] = [
            (0, 0.002), (0.025, 0.002), (0.030, 0.008), (0.031, 0.018), (0.031, 0.128),
            (0.030, 0.142), (0.026, 0.155), (0.019, 0.170), (0.013, 0.191), (0.012, 0.218),
            (0.012, 0.239), (0.014, 0.243), (0.014, 0.250), (0.010, 0.251), (0.010, 0.241),
        ]
        bottle.addChildNode(turnedPiece(profile, material: glass))
        let label = matte(RoomTextures.beerLabel(), rough: 0.65)
        let wrap = turnedPiece([(0.03135, 0.045), (0.03135, 0.115)], material: label)
        wrap.eulerAngles.y = -.pi / 3
        bottle.addChildNode(wrap)
        let opening = matte(NSColor(red: 0.055, green: 0.085, blue: 0.044, alpha: 1), rough: 0.4)
        bottle.addChildNode(at(cylinder(0.010, 0.001, opening), (0, 0.239, 0)))
        add(bottle, at: center, euler: (0, 0.16, 0))
    }

    private func buildBeerCan(at center: (Double, Double, Double)) {
        let can = SCNNode()
        can.name = "beer"
        let wrap = matte(RoomTextures.beerCan(), rough: 0.33, metal: 0.23)
        let aluminum = matte(NSColor(white: 0.64, alpha: 1), rough: 0.31, metal: 0.65)
        let silhouette: [(Double, Double)] = [
            (0.025, 0.003), (0.031, 0.009), (0.032, 0.016), (0.032, 0.104), (0.029, 0.112),
            (0.028, 0.120),
        ]
        can.addChildNode(turnedPiece(silhouette, material: wrap))
        can.addChildNode(at(cylinder(0.026, 0.002, aluminum), (0, 0.118, 0)))
        for (height, radius) in [(0.004, 0.0255), (0.121, 0.027)] {
            let rolled = SCNTorus(ringRadius: radius, pipeRadius: 0.0015)
            rolled.firstMaterial = aluminum
            can.addChildNode(at(SCNNode(geometry: rolled), (0, height, 0)))
        }
        let hole = SCNPlane(width: 0.014, height: 0.011)
        hole.cornerRadius = 0.004
        hole.firstMaterial = matte(NSColor(white: 0.07, alpha: 1), rough: 0.57)
        can.addChildNode(at(SCNNode(geometry: hole), (0, 0.1195, 0.012), euler: (-.pi / 2, 0, 0)))
        let pull = SCNTorus(ringRadius: 0.0058, pipeRadius: 0.0013)
        pull.firstMaterial = aluminum
        let tab = SCNNode(geometry: pull)
        tab.scale.z = 1.27
        can.addChildNode(at(tab, (0, 0.122, -0.009)))
        add(can, at: center, euler: (0, 0.8, 0))
    }

    /// Revolves a cross-section from the bottom, up the outside and back down the inside.
    private func turnedPiece(_ profile: [(radius: Double, height: Double)], material: SCNMaterial) -> SCNNode {
        let segments = 36
        let bottom = profile.first!.height
        let height = max(0.001, profile.map(\.height).max()! - bottom)
        var vertices: [SCNVector3] = [], normals: [SCNVector3] = [], uv: [CGPoint] = [], indices: [Int32] = []
        for (row, point) in profile.enumerated() {
            let previous = profile[max(0, row - 1)], next = profile[min(row + 1, profile.count - 1)]
            let dr = next.radius - previous.radius, dy = next.height - previous.height
            let length = max(0.00001, hypot(dr, dy))
            for column in 0...segments {
                let u = Double(column) / Double(segments)
                let theta = u * 2 * Double.pi
                let x = cos(theta), z = sin(theta)
                vertices.append(SCNVector3(point.radius * x, point.height, point.radius * z))
                normals.append(SCNVector3(dy * x / length, -dr / length, dy * z / length))
                uv.append(CGPoint(x: u, y: 1 - (point.height - bottom) / height))
                if row < profile.count - 1, column < segments {
                    let a = Int32(vertices.count - 1), c = a + Int32(segments + 1)
                    indices += [a, c, a + 1, a + 1, c, c + 1]
                }
            }
        }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals),
                                             SCNGeometrySource(textureCoordinates: uv)],
                                   elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        geometry.firstMaterial = material
        return SCNNode(geometry: geometry)
    }

    private func buildJoinStand(_ stand: SCNNode, face: SCNNode, at center: (Double, Double, Double), yaw: Double,
                                scale: Double = 1) {
        let acrylic = matte(NSColor(red: 0.48, green: 0.75, blue: 0.71, alpha: 1), rough: 0.16)
        acrylic.transparency = 0.68
        acrylic.clearCoat.contents = 1.0
        acrylic.clearCoatRoughness.contents = 0.12
        let w = Double(Self.joinStandSize.x), h = Double(Self.joinStandSize.y)
        let base = box(w + 0.028, 0.015, 0.105, chamfer: 0.004, acrylic)
        stand.addChildNode(at(base, (0, 0.0075, -0.010)))
        let upright = SCNNode()
        upright.addChildNode(box(w + 0.018, h + 0.014, 0.012, chamfer: 0.004, acrylic))
        joinStandPaper.lightingModel = .constant
        joinStandPaper.diffuse.magnificationFilter = .nearest
        joinStandPaper.diffuse.minificationFilter = .nearest
        face.geometry = SCNPlane(width: w, height: h)
        face.geometry?.firstMaterial = joinStandPaper
        face.position.z = 0.0065
        upright.addChildNode(face)
        stand.addChildNode(at(upright, (0, h / 2 + 0.021, -0.014), euler: (-0.17, 0, 0)))
        stand.scale = SCNVector3(scale, scale, scale)
        add(stand, at: center, euler: (0, yaw, 0))
    }

    private func buildFloorFan() {
        let fan = SCNNode()
        fan.name = "floor-fan"
        let cream = matte(NSColor(red: 0.76, green: 0.73, blue: 0.63, alpha: 1), rough: 0.47)
        let gray = matte(NSColor(red: 0.20, green: 0.25, blue: 0.24, alpha: 1), rough: 0.64)
        let rubber = matte(NSColor(white: 0.12, alpha: 1), rough: 0.91)
        let chrome = surface("metal", repeats: (1, 1), tint: NSColor(white: 0.78, alpha: 1), rough: 0.3, metal: 0.74)

        fan.addChildNode(turnedPiece([
            (0.150, 0.006), (0.185, 0.007), (0.195, 0.013), (0.194, 0.024),
            (0.181, 0.038), (0.144, 0.049), (0.067, 0.060), (0.036, 0.067), (0, 0.067),
        ], material: cream))
        for angle in [0.0, 2 * Double.pi / 3, 4 * Double.pi / 3] {
            fan.addChildNode(at(cylinder(0.026, 0.006, rubber), (cos(angle) * 0.135, 0.003, sin(angle) * 0.135)))
        }
        for number in 0..<4 {
            let button = box(0.021, 0.010, 0.027, chamfer: 0.003, number == 0 ? gray : cream)
            fan.addChildNode(at(button, (Double(number) * 0.027 - 0.04, 0.051, 0.108), euler: (0.16, 0, 0)))
        }
        fan.addChildNode(at(cylinder(0.039, 0.068, cream), (0, 0.088, 0)))
        fan.addChildNode(at(cylinder(0.020, 0.54, cream), (0, 0.368, 0)))
        fan.addChildNode(at(cylinder(0.025, 0.046, gray), (0, 0.624, 0)))
        fan.addChildNode(at(cylinder(0.014, 0.35, chrome), (0, 0.815, 0)))
        fan.addChildNode(at(cylinder(0.029, 0.085, cream), (0, 0.997, 0)))
        fan.addChildNode(at(sphere(0.029, gray), (0, 1.045, 0)))

        // The whole cage and motor turn on the neck. The spindle alone drives the rotor.
        fanHead.name = "fan-head"
        fanHead.position = SCNVector3(0, 1.080, 0.010)
        let motor = SCNNode()
        motor.addChildNode(turnedPiece([
            (0, 0.001), (0.047, 0.001), (0.054, 0.010), (0.058, 0.028),
            (0.058, 0.093), (0.051, 0.108), (0.037, 0.116), (0, 0.116),
        ], material: cream))
        for index in 0..<18 {
            let angle = Double(index) * 2 * .pi / 18
            motor.addChildNode(at(box(0.004, 0.046, 0.0015, chamfer: 0.0005, gray),
                                  (0.058 * sin(angle), 0.065, 0.058 * cos(angle)), euler: (0, angle, 0)))
        }
        fanHead.addChildNode(at(motor, (0, 0, -0.146), euler: (.pi / 2, 0, 0)))
        fanHead.addChildNode(at(cylinder(0.009, 0.022, gray), (0, 0.055, -0.110)))

        let wire = matte(NSColor(red: 0.62, green: 0.65, blue: 0.60, alpha: 1), rough: 0.48, metal: 0.56)
        let cageRadius = 0.209
        for front in [false, true] {
            let cage = makeFanGuard(radius: cageRadius, front: front, material: wire)
            fanHead.addChildNode(cage)
        }
        let seam = SCNTorus(ringRadius: cageRadius, pipeRadius: 0.0042)
        seam.ringSegmentCount = 80
        seam.firstMaterial = cream
        fanHead.addChildNode(at(SCNNode(geometry: seam), (0, 0, 0.006), euler: (.pi / 2, 0, 0)))
        for i in 0..<4 {
            let angle = Double(i) * .pi / 2 + .pi / 4
            fanHead.addChildNode(at(box(0.009, 0.020, 0.028, chamfer: 0.002, gray),
                                    (cageRadius * cos(angle), cageRadius * sin(angle), 0.005), euler: (0, 0, angle)))
        }

        let blade = matte(NSColor(red: 0.26, green: 0.49, blue: 0.60, alpha: 1), rough: 0.36)
        fanBlades.name = "fan-rotor"
        blade.clearCoat.contents = 0.27
        for i in 0..<3 {
            let outline = NSBezierPath()
            outline.move(to: CGPoint(x: 0.024, y: -0.009))
            outline.curve(to: CGPoint(x: 0.160, y: -0.029),
                          controlPoint1: CGPoint(x: 0.061, y: -0.040), controlPoint2: CGPoint(x: 0.122, y: -0.053))
            outline.curve(to: CGPoint(x: 0.176, y: 0.029),
                          controlPoint1: CGPoint(x: 0.174, y: -0.021), controlPoint2: CGPoint(x: 0.180, y: 0.003))
            outline.curve(to: CGPoint(x: 0.026, y: 0.010),
                          controlPoint1: CGPoint(x: 0.174, y: 0.060), controlPoint2: CGPoint(x: 0.069, y: 0.033))
            outline.close()
            outline.flatness = 0.001
            let shape = SCNShape(path: outline, extrusionDepth: 0.003)
            shape.chamferRadius = 0.001
            shape.firstMaterial = blade
            let pivot = SCNNode()
            let paddle = SCNNode(geometry: shape)
            paddle.eulerAngles.x = 0.31
            paddle.castsShadow = false
            pivot.addChildNode(paddle)
            pivot.eulerAngles.z = Double(i) * 2 * .pi / 3
            fanBlades.addChildNode(pivot)
        }
        fanBlades.position.z = 0.009
        fanHead.addChildNode(fanBlades)

        // At running speed the exposure blends the three paddles into a translucent sweep.
        let blur = SCNMaterial()
        blur.lightingModel = .constant
        blur.diffuse.contents = RoomTextures.fanRotorSweep()
        blur.blendMode = .alpha
        blur.writesToDepthBuffer = false
        let sweepPlane = SCNPlane(width: 0.365, height: 0.365)
        sweepPlane.firstMaterial = blur
        fanSweep.geometry = sweepPlane
        fanSweep.name = "fan-rotor-sweep"
        fanSweep.opacity = 0
        fanSweep.castsShadow = false
        fanSweep.position.z = 0.008
        fanHead.addChildNode(fanSweep)

        // Fixed badge on the guard; the spindle and its cap sit behind it.
        fanHead.addChildNode(at(cylinder(0.027, 0.025, cream), (0, 0, 0.018), euler: (.pi / 2, 0, 0)))
        fanHead.addChildNode(at(cylinder(0.033, 0.006, cream), (0, 0, 0.076), euler: (.pi / 2, 0, 0)))
        fanHead.addChildNode(at(cylinder(0.022, 0.002, gray), (0, 0, 0.080), euler: (.pi / 2, 0, 0)))
        fan.addChildNode(fanHead)
        fan.eulerAngles.y = 0.24
        add(fan, at: (-1.95, 0, -1.90))

        let powerCord: [SIMD3<Float>] = [
            [-1.984, 0.018, -2.058], [-2.00, 0.009, -2.14], [-2.063, 0.007, -2.20],
            [-2.102, 0.007, -2.26], [-2.09, 0.008, -2.34], [-2.025, 0.012, -2.40],
            [-1.94, 0.038, -2.465], [-1.89, 0.095, -2.476], [-1.89, 0.203, -2.477],
        ]
        add(wireBundle([powerCord], radius: 0.0033, material: rubber))
        let outlet = box(0.071, 0.112, 0.010, chamfer: 0.003, cream)
        add(outlet, at: (-1.89, 0.204, Self.back + 0.012))
        add(box(0.024, 0.018, 0.017, chamfer: 0.002, gray), at: (-1.89, 0.223, Self.back + 0.025))
        for x in [-1.901, -1.880] {
            add(box(0.003, 0.009, 0.0008, gray), at: (x, 0.177, Self.back + 0.0175))
        }
    }

    private func makeFanGuard(radius: Double, front: Bool, material: SCNMaterial) -> SCNNode {
        func depth(at r: Double) -> Double {
            let slope = pow(r / radius, 2.4)
            return front ? 0.074 - 0.067 * slope : -0.052 + 0.056 * slope
        }
        let guardNode = SCNNode()
        let spokes = (0..<36).map { spoke in
            let angle = Double(spoke) * 2 * .pi / 36 + (front ? 0 : 0.035)
            return (0...9).map { step in
                let r = 0.026 + (radius - 0.026) * Double(step) / 9
                return SIMD3(Float(r * cos(angle)), Float(r * sin(angle)), Float(depth(at: r)))
            }
        }
        guardNode.addChildNode(wireBundle(spokes, radius: front ? 0.00145 : 0.00125, material: material))
        for r in [0.057, 0.108, 0.156, 0.186, radius] {
            let ring = SCNTorus(ringRadius: r, pipeRadius: r == radius ? 0.0024 : 0.0014)
            ring.ringSegmentCount = 64
            ring.pipeSegmentCount = 6
            ring.firstMaterial = material
            guardNode.addChildNode(at(SCNNode(geometry: ring), (0, 0, depth(at: r)), euler: (.pi / 2, 0, 0)))
        }
        return guardNode
    }

    private func wireBundle(_ paths: [[SIMD3<Float>]], radius: Float, material: SCNMaterial) -> SCNNode {
        let sides = 6
        var positions: [SCNVector3] = [], normals: [SCNVector3] = [], indices: [Int32] = []
        for path in paths where path.count > 1 {
            for (index, point) in path.enumerated() {
                let before = path[max(0, index - 1)], after = path[min(index + 1, path.count - 1)]
                let tangent = simd_normalize(after - before)
                let reference: SIMD3<Float> = abs(tangent.z) > 0.94 ? [0, 1, 0] : [0, 0, 1]
                let u = simd_normalize(simd_cross(tangent, reference))
                let v = simd_cross(tangent, u)
                let first = Int32(positions.count)
                for side in 0..<sides {
                    let angle = Float(side) * 2 * .pi / Float(sides)
                    let n = u * cos(angle) + v * sin(angle)
                    positions.append(SCNVector3(point + radius * n))
                    normals.append(SCNVector3(n))
                    if index < path.count - 1 {
                        let a = first + Int32(side), b = first + Int32((side + 1) % sides)
                        let c = a + Int32(sides), d = b + Int32(sides)
                        indices += [a, b, c, b, d, c]
                    }
                }
            }
        }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: positions), SCNGeometrySource(normals: normals)],
                                   elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        geometry.firstMaterial = material
        return SCNNode(geometry: geometry)
    }

    private func updateFan(delta: Double) {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let target = reduced ? 0.0 : 1.0
        fanSpeed += (target - fanSpeed) * min(1, delta * 2.6)
        fanAngle = (fanAngle + delta * fanSpeed * 104).truncatingRemainder(dividingBy: 2 * .pi)
        fanSwingTime += delta * fanSpeed
        fanHead.eulerAngles.y = 0.23 + 0.32 * sin(fanSwingTime * 0.48)
        fanBlades.eulerAngles.z = -fanAngle
        let blur = min(1, fanSpeed * 1.42)
        fanBlades.opacity = 1 - blur * 0.91
        fanSweep.opacity = blur * 0.70
    }

    private func buildCorners() {
        buildFloorFan()

        // Two red plastic stools under the window, one stacked on the other.
        let red = matte(NSColor(red: 0.62, green: 0.05, blue: 0.04, alpha: 1), rough: 0.35)
        for (i, y) in [0.0, 0.08].enumerated() {
            let stool = SCNNode()
            stool.addChildNode(at(box(0.28, 0.025, 0.28, chamfer: 0.02, red), (0, 0.44, 0)))
            for x in [-0.11, 0.11] {
                for z in [-0.11, 0.11] {
                    let leg = box(0.03, 0.44, 0.03, chamfer: 0.005, red)
                    leg.position = SCNVector3(x * 1.08, 0.22, z * 1.08)
                    leg.eulerAngles = SCNVector3(z * 0.35, 0, -x * 0.35)
                    stool.addChildNode(leg)
                }
            }
            stool.position = SCNVector3(1.95, y, 0.95)
            stool.eulerAngles.y = CGFloat(0.2 + Double(i) * 0.25)
            add(stool)
        }
    }

    private func buildLights() {
        // Low, neutral bounce keeps the shadowed equipment legible.
        let fill = SCNLight()
        fill.type = .ambient
        fill.color = NSColor(red: 0.67, green: 0.68, blue: 0.64, alpha: 1)
        fill.intensity = 26
        ambient.light = fill
        add(ambient)

        // The lamp by the sofa: warm, low.
        let bulb = SCNLight()
        bulb.type = .omni
        bulb.color = NSColor(red: 1, green: 0.76, blue: 0.51, alpha: 1)
        bulb.intensity = 110
        bulb.attenuationStartDistance = 0.3
        bulb.attenuationEndDistance = 4.5
        bulb.attenuationFalloffExponent = 2
        lamp.light = bulb
        lamp.position = SCNVector3(-1.55, 0.97, 1.45)
        add(lamp)
        let down = SCNLight()
        down.type = .spot
        down.color = NSColor(red: 1, green: 0.73, blue: 0.49, alpha: 1)
        down.intensity = 156
        down.spotInnerAngle = 60
        down.spotOuterAngle = 120
        down.castsShadow = true
        down.shadowRadius = 6
        down.shadowSampleCount = 12
        down.shadowMapSize = CGSize(width: 1024, height: 1024)
        down.shadowColor = NSColor(white: 0, alpha: 0.85)
        down.zNear = 0.05
        lampDown.light = down
        lampDown.position = SCNVector3(-1.55, 0.98, 1.45)
        lampDown.eulerAngles.x = -.pi / 2
        add(lampDown)

        // Fluorescent light from the hallway, falling through the door onto the floor.
        let tube = SCNLight()
        tube.type = .spot
        tube.color = NSColor(red: 1, green: 0.86, blue: 0.66, alpha: 1)
        tube.intensity = 220
        tube.spotInnerAngle = 30
        tube.spotOuterAngle = 62
        tube.attenuationStartDistance = 0.5
        tube.attenuationEndDistance = 6
        tube.castsShadow = true
        tube.shadowRadius = 3
        tube.shadowSampleCount = 8
        tube.shadowMapSize = CGSize(width: 1024, height: 1024)
        tube.shadowColor = NSColor(white: 0, alpha: 1)
        hall.light = tube
        hall.position = SCNVector3(Self.left - 0.85, 2.6, -0.9)
        hall.look(at: SCNVector3(-1.4, 0, -0.6))
        add(hall)
        let hallFill = SCNNode()
        let glowLight = SCNLight()
        glowLight.type = .omni
        glowLight.color = NSColor(red: 1, green: 0.86, blue: 0.66, alpha: 1)
        glowLight.intensity = 200
        glowLight.attenuationStartDistance = 0.2
        glowLight.attenuationEndDistance = 1.25
        hallFill.light = glowLight
        hallFill.position = SCNVector3(Self.left - 0.7, 2.3, -0.9)
        add(hallFill)

        // The orange street light, through the window bars.
        let lamppost = SCNLight()
        lamppost.type = .spot
        lamppost.color = NSColor(red: 1, green: 0.58, blue: 0.26, alpha: 1)
        lamppost.intensity = 880
        lamppost.spotInnerAngle = 14
        lamppost.spotOuterAngle = 40
        lamppost.castsShadow = true
        lamppost.shadowRadius = 5
        lamppost.shadowSampleCount = 12
        lamppost.shadowMapSize = CGSize(width: 2048, height: 2048)
        lamppost.shadowColor = NSColor(white: 0, alpha: 1)
        lamppost.zNear = 1
        lamppost.zFar = 20
        street.light = lamppost
        street.position = SCNVector3(6.5, 4.6, -1.6)
        street.look(at: SCNVector3(0.3, 0, 0.0))
        add(street)

        // A cool sky reflection through the lace, separate from the streetlamp's warm beam.
        let windowFill = SCNNode()
        let sky = SCNLight()
        sky.type = .omni
        sky.color = NSColor(red: 0.63, green: 0.70, blue: 0.77, alpha: 1)
        sky.intensity = 32
        sky.attenuationStartDistance = 0.36
        sky.attenuationEndDistance = 3.7
        sky.attenuationFalloffExponent = 1.65
        windowFill.light = sky
        add(windowFill, at: (2.20, 1.49, -0.72))

        // A passing car's headlights, from the street below, up across the ceiling.
        let car = SCNLight()
        car.type = .spot
        car.color = NSColor(red: 1, green: 0.92, blue: 0.8, alpha: 1)
        car.intensity = 0
        car.spotInnerAngle = 10
        car.spotOuterAngle = 30
        car.castsShadow = true
        car.shadowRadius = 2
        car.shadowSampleCount = 4
        car.shadowColor = NSColor(white: 0, alpha: 1)
        car.zNear = 1
        sweep.light = car
        sweep.position = SCNVector3(5.5, -2.5, 0)
        sweep.eulerAngles = SCNVector3(0.75, .pi / 2 + 0.2, 0)
        add(sweep)

        // The TV's own light on the room when it's on.
        let screen = SCNLight()
        screen.type = .spot
        screen.color = NSColor(red: 0.78, green: 0.8, blue: 1, alpha: 1)
        screen.intensity = 0
        screen.spotInnerAngle = 40
        screen.spotOuterAngle = 130
        screen.attenuationStartDistance = 0.2
        screen.attenuationEndDistance = 5.5
        tvLight.light = screen
        tvLight.simdPosition = Self.screenCenter + [0, 0, 0.05]
        tvLight.eulerAngles.y = 0
        add(tvLight)
        // A spot points down its −z; turn it to face the room.
        tvLight.eulerAngles.y = .pi
    }

    // MARK: Party

    /// What makes the room a party: colored string lights along the back wall, a red LED sign over the
    /// TV, and a colored glow behind the TV, like the LED strip people stick on its back.
    private func buildParty() {
        // A small cluster of tiny colored lights hung in the back-left corner, left up since New Year.
        func dice(_ i: Int) -> Double { let x = sin(Double(i) * 12.9898 + 78.233) * 43758.5453; return x - x.rounded(.down) }
        let tiny: [NSColor] = [NSColor(red: 1, green: 0.22, blue: 0.16, alpha: 1), NSColor(red: 0.3, green: 1, blue: 0.4, alpha: 1),
                               NSColor(red: 0.3, green: 0.5, blue: 1, alpha: 1), NSColor(red: 1, green: 0.72, blue: 0.2, alpha: 1),
                               NSColor(red: 1, green: 0.35, blue: 0.7, alpha: 1)]
        let wire = matte(NSColor(white: 0.04, alpha: 1), rough: 0.6)
        let z = Self.back + 0.02, top = 2.4, left = -2.2, right = -1.66
        add(rod(from: [Float(left), Float(top), Float(z)], to: [Float(right), Float(top) - 0.02, Float(z)], radius: 0.0015, wire))
        var n = 0
        for strand in 0..<8 {
            let x = left + 0.02 + Double(strand) * (right - left - 0.04) / 7 + (dice(strand) - 0.5) * 0.02
            let length = 0.7 + 0.45 * dice(strand + 40)
            add(rod(from: [Float(x), Float(top), Float(z)], to: [Float(x + 0.01), Float(top - length), Float(z)], radius: 0.001, wire))
            for i in 0..<Int(length / 0.06) {
                n += 1
                let material = glow(tiny[Int(dice(n + 100) * 5) % 5], 0.8)
                bulbs.append((material, 1.2 + 2.2 * dice(n + 300), dice(n + 500) * 6.28))
                let geometry = SCNSphere(radius: 0.0085)
                geometry.segmentCount = 8
                geometry.firstMaterial = material
                let bulb = SCNNode(geometry: geometry)
                bulb.castsShadow = false
                let y = top - 0.035 - Double(i) * 0.06
                add(bulb, at: (x + 0.01 * (top - y) / length + (dice(n + 700) - 0.5) * 0.006, y, z + 0.008))
            }
        }

        // A small mirror ball hanging from the ceiling, throwing soft warm dots onto the walls.
        let mount = SIMD3<Float>(1.08, 1.93, -2.02)
        add(rod(from: [mount.x, Float(Self.ceiling), mount.z], to: mount + [0, 0.085, 0], radius: 0.003, wire))
        partyBall.lightingModel = .physicallyBased
        partyBall.diffuse.contents = RoomTextures.mirrorTiles()
        partyBall.metalness.contents = 1
        partyBall.roughness.contents = 0.18
        partyBall.emission.contents = RoomTextures.mirrorTiles()
        let ballGeometry = SCNSphere(radius: 0.085)
        ballGeometry.segmentCount = 24
        ballGeometry.firstMaterial = partyBall
        partyRig.simdPosition = mount
        partyRig.addChildNode(SCNNode(geometry: ballGeometry))
        let dotColors: [NSColor] = [NSColor(red: 1, green: 0.28, blue: 0.22, alpha: 1), NSColor(red: 0.35, green: 1, blue: 0.45, alpha: 1),
                                    NSColor(red: 0.35, green: 0.5, blue: 1, alpha: 1), NSColor(red: 1, green: 0.72, blue: 0.25, alpha: 1),
                                    NSColor(red: 1, green: 0.32, blue: 0.85, alpha: 1)]
        for index in 0..<5 {
            let light = SCNLight()
            light.type = .spot
            light.color = dotColors[index]
            light.intensity = 0
            light.spotInnerAngle = 25
            light.spotOuterAngle = 70
            light.attenuationStartDistance = 1
            light.attenuationEndDistance = 8
            light.gobo?.contents = RoomTextures.mirrorDots(seed: UInt64(index + 11))
            light.gobo?.intensity = 1
            let node = SCNNode()
            node.light = light
            node.eulerAngles = SCNVector3(-0.25 - 0.12 * Double(index % 3), Double(index) * 2 * .pi / 5, 0)
            partyRig.addChildNode(node)
            partyLights.append(node)
        }
        add(partyRig)

        // The haze's colored lights: pink from the left, teal from the right, on while a song plays.
        for (color, from, to) in [(NSColor(red: 1, green: 0.32, blue: 0.55, alpha: 1), SCNVector3(-2.0, 2.6, 1.6), SCNVector3(-1.2, 1.1, -2.5)),
                                  (NSColor(red: 0.25, green: 0.85, blue: 0.85, alpha: 1), SCNVector3(2.0, 2.6, 1.2), SCNVector3(1.2, 1.1, -2.5))] {
            let light = SCNLight()
            light.type = .spot
            light.color = color
            light.intensity = 0
            light.spotInnerAngle = 10
            light.spotOuterAngle = 42
            light.attenuationStartDistance = 1
            light.attenuationEndDistance = 9
            let node = SCNNode()
            node.light = light
            node.position = from
            add(node)
            node.look(at: to)
            hazeLights.append(node)
        }
        scene.fogStartDistance = 1.8
        scene.fogEndDistance = 1000
        scene.fogDensityExponent = 1.4

    }

    /// A thin rod (a wire or a string) from one point to another.
    private func rod(from a: SIMD3<Float>, to b: SIMD3<Float>, radius: Double, _ material: SCNMaterial) -> SCNNode {
        let length = simd_length(b - a)
        let node = cylinder(radius, Double(length), material, segments: 6)
        node.simdPosition = (a + b) / 2
        if length > 0 { node.simdOrientation = simd_quatf(from: [0, 1, 0], to: (b - a) / length) }
        node.castsShadow = false
        return node
    }

    // MARK: Pieces

    private func setDisplay(_ material: SCNMaterial, _ text: String, _ color: NSColor, bright: Bool) {
        material.lightingModel = .constant
        material.diffuse.contents = NSColor.black
        material.emission.contents = RoomTextures.led(text, color: color)
        material.emission.intensity = bright ? 1.2 : 0.06
    }

    @discardableResult
    private func add(_ node: SCNNode, at p: (Double, Double, Double)? = nil, euler: (Double, Double, Double)? = nil) -> SCNNode {
        if let p { node.position = SCNVector3(p.0, p.1, p.2) }
        if let euler { node.eulerAngles = SCNVector3(euler.0, euler.1, euler.2) }
        scene.rootNode.addChildNode(node)
        return node
    }

    private func at(_ node: SCNNode, _ p: (Double, Double, Double), euler: (Double, Double, Double)? = nil) -> SCNNode {
        node.position = SCNVector3(p.0, p.1, p.2)
        if let euler { node.eulerAngles = SCNVector3(euler.0, euler.1, euler.2) }
        return node
    }

    /// A material made from the baked textures: color, roughness and bumps. `repeats` is how many times
    /// the picture repeats across the surface.
    private func surface(_ name: String, repeats: (Double, Double), tint: NSColor? = nil, rough: Double? = nil,
                         metal: Double = 0, normal: Double = 1, lacquer: Double = 0, twoSided: Bool = false) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.isDoubleSided = twoSided
        let scale = SCNMatrix4MakeScale(CGFloat(repeats.0), CGFloat(repeats.1), 1)
        func setUp(_ property: SCNMaterialProperty, _ contents: Any?) {
            property.contents = contents
            property.contentsTransform = scale
            property.wrapS = .repeat
            property.wrapT = .repeat
            property.mipFilter = .linear
            property.maxAnisotropy = 8
        }
        setUp(material.diffuse, RoomTextures.image(name) ?? NSColor(white: 0.6, alpha: 1))
        if let rough {
            material.roughness.contents = rough
        } else {
            setUp(material.roughness, RoomTextures.image(name + "-rough") ?? 0.6)
        }
        if normal > 0, let bumps = RoomTextures.image(name + "-normal") {
            setUp(material.normal, bumps)
            material.normal.intensity = CGFloat(normal)
        }
        material.metalness.contents = metal
        if let tint { material.multiply.contents = tint }
        if lacquer > 0 {
            material.clearCoat.contents = lacquer
            material.clearCoatRoughness.contents = 0.18
        }
        return material
    }

    private func matte(_ contents: Any, rough: Double, metal: Double = 0) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = contents
        material.roughness.contents = rough
        material.metalness.contents = metal
        return material
    }

    private func glow(_ color: NSColor, _ intensity: CGFloat) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = NSColor.black
        material.emission.contents = color
        material.emission.intensity = intensity
        return material
    }

    private func laceMaterial(_ image: CGImage) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = image
        material.roughness.contents = 0.9
        material.isDoubleSided = true
        material.writesToDepthBuffer = false
        return material
    }

    private func box(_ w: Double, _ h: Double, _ d: Double, chamfer: Double = 0, _ material: SCNMaterial) -> SCNNode {
        let geometry = SCNBox(width: w, height: h, length: d, chamferRadius: chamfer)
        geometry.chamferSegmentCount = chamfer > 0.02 ? 4 : 2
        geometry.firstMaterial = material
        return SCNNode(geometry: geometry)
    }

    private func plane(_ w: Double, _ h: Double, _ material: SCNMaterial) -> SCNNode {
        let geometry = SCNPlane(width: w, height: h)
        geometry.firstMaterial = material
        return SCNNode(geometry: geometry)
    }

    private func cylinder(_ radius: Double, _ height: Double, _ material: SCNMaterial, segments: Int = 36) -> SCNNode {
        let geometry = SCNCylinder(radius: radius, height: height)
        geometry.radialSegmentCount = segments
        geometry.firstMaterial = material
        return SCNNode(geometry: geometry)
    }

    private func sphere(_ radius: Double, _ material: SCNMaterial) -> SCNNode {
        let geometry = SCNSphere(radius: radius)
        geometry.segmentCount = 32
        geometry.firstMaterial = material
        return SCNNode(geometry: geometry)
    }

    /// Cloth hanging in soft folds: `width` across, `height` up from its bottom edge, facing +z.
    static func drape(width: Double, height: Double, folds: Double, depth: Double, material: SCNMaterial) -> SCNGeometry {
        let columns = 64, rows = 8
        var vertices: [SCNVector3] = [], normals: [SCNVector3] = [], uvs: [CGPoint] = []
        var indices: [Int32] = []
        for j in 0...rows {
            let t = Double(j) / Double(rows)
            for i in 0...columns {
                let s = Double(i) / Double(columns)
                let phase = s * folds * 2 * .pi
                // Folds are deeper at the bottom, where the cloth hangs free.
                let amount = depth * (0.75 + 0.25 * (1 - t)) * (1 + 0.25 * sin(s * 7.3 + 1))
                let z = sin(phase) * amount
                let slope = cos(phase) * amount * folds * 2 * .pi / width
                vertices.append(SCNVector3(-width / 2 + s * width, t * height, z))
                let length = (slope * slope + 1).squareRoot()
                normals.append(SCNVector3(-slope / length, 0, 1 / length))
                uvs.append(CGPoint(x: s * width, y: (1 - t) * height))
            }
        }
        for j in 0..<rows {
            for i in 0..<columns {
                let a = Int32(j * (columns + 1) + i), b = a + 1, c = a + Int32(columns + 1), d = c + 1
                indices += [a, b, c, b, d, c]
            }
        }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals),
                                             SCNGeometrySource(textureCoordinates: uvs)],
                                   elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        geometry.firstMaterial = material
        return geometry
    }
}

// MARK: - Textures

/// The room's pictures: surfaces baked ahead of time (Tools/bake_room_textures.swift), and labels,
/// screens and signs painted here.
enum RoomTextures {
    /// The folder with the baked surface pictures: the app's RoomTextures folder unless set.
    static var folder: URL? = Bundle.main.url(forResource: "RoomTextures", withExtension: nil)
    private static var cache: [String: CGImage] = [:]

    static func image(_ name: String) -> CGImage? {
        if let hit = cache[name] { return hit }
        guard let folder else { return nil }
        for type in ["jpg", "png"] {
            let url = folder.appendingPathComponent(name).appendingPathExtension(type)
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                cache[name] = image
                return image
            }
        }
        return nil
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

    static func make(_ width: Int, _ height: Int, _ draw: (CGContext, CGSize) -> Void) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(context, CGSize(width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    private static func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    private static func font(_ names: [String], _ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        for name in names { if let font = NSFont(name: name, size: size) { return font } }
        return NSFont.systemFont(ofSize: size, weight: weight)
    }

    private static func text(_ string: String, _ font: NSFont, _ color: NSColor, glow: NSColor? = nil, kern: CGFloat = 0) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .kern: kern]
        if let glow {
            let shadow = NSShadow()
            shadow.shadowColor = glow
            shadow.shadowBlurRadius = 6
            shadow.shadowOffset = .zero
            attributes[.shadow] = shadow
        }
        return NSAttributedString(string: string, attributes: attributes)
    }

    private static func draw(_ string: NSAttributedString, centeredAt point: CGPoint) {
        let size = string.size()
        string.draw(at: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2))
    }

    static func led(_ string: String, color: NSColor) -> CGImage {
        make(256, 80) { context, size in
            context.setFillColor(rgb(0.01, 0.012, 0.012))
            context.fill(CGRect(origin: .zero, size: size))
            let face = NSFont.monospacedSystemFont(ofSize: 48, weight: .bold)
            draw(text(string, face, color, glow: color, kern: 3), centeredAt: CGPoint(x: 128, y: 40))
        }
    }

    static func titleCard(_ title: String) -> CGImage {
        make(1024, 576) { context, size in
            let background = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                        colors: [rgb(0.3, 0.12, 0.2), rgb(0.06, 0.04, 0.08)] as CFArray, locations: [0, 1])!
            context.drawRadialGradient(background, startCenter: CGPoint(x: 300, y: 420), startRadius: 0,
                                       endCenter: CGPoint(x: 512, y: 288), endRadius: 700, options: [.drawsAfterEndLocation])
            var size: CGFloat = 76
            let ink = NSColor(red: 1, green: 0.95, blue: 0.88, alpha: 1)
            var line = text(title, font(["Songti TC Bold"], size, weight: .semibold), ink)
            if line.size().width > 900 {
                size *= 900 / line.size().width
                line = text(title, font(["Songti TC Bold"], size, weight: .semibold), ink)
            }
            draw(line, centeredAt: CGPoint(x: 512, y: 300))
        }
    }

    static func standbyTube() -> CGImage {
        make(512, 288) { context, size in
            let middle = CGPoint(x: size.width * 0.5, y: size.height * 0.54)
            let colors = [rgb(0.10, 0.21, 0.25), rgb(0.018, 0.045, 0.070)] as CFArray
            let light = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1])!
            context.drawRadialGradient(light, startCenter: middle, startRadius: 0,
                                       endCenter: middle, endRadius: 295, options: [.drawsAfterEndLocation])
            let ink = NSColor(red: 0.68, green: 0.83, blue: 0.77, alpha: 1)
            draw(text("AV", .monospacedSystemFont(ofSize: 21, weight: .semibold), ink, kern: 2),
                 centeredAt: CGPoint(x: 37, y: 255))
            context.setFillColor(rgb(0.015, 0.022, 0.035, 0.30))
            for y in stride(from: 0, to: Int(size.height), by: 3) {
                context.fill(CGRect(x: 0, y: y, width: Int(size.width), height: 1))
            }
        }
    }

    static func partySwitchLabel() -> CGImage {
        make(280, 80) { context, size in
            context.setFillColor(rgb(0.76, 0.71, 0.58))
            context.fill(CGRect(origin: .zero, size: size))
            let textColor = NSColor(red: 0.23, green: 0.17, blue: 0.11, alpha: 1)
            draw(text("彩燈", .systemFont(ofSize: 59, weight: .heavy), textColor, kern: 8),
                 centeredAt: CGPoint(x: 140, y: 40))
        }
    }

    static func joinSign(qr: CGImage?, chinese: Bool, hasWeb: Bool) -> CGImage {
        make(512, 640) { context, _ in
            context.setFillColor(rgb(0.96, 0.94, 0.84))
            context.fill(CGRect(x: 0, y: 0, width: 512, height: 640))
            context.setFillColor(rgb(0.035, 0.085, 0.09))
            context.fill(CGRect(x: 0, y: 515, width: 512, height: 125))
            context.setFillColor(rgb(0.80, 0.65, 0.34))
            context.fill(CGRect(x: 0, y: 513, width: 512, height: 5))
            let ink = NSColor(red: 0.055, green: 0.13, blue: 0.13, alpha: 1)
            let gold = NSColor(red: 0.96, green: 0.80, blue: 0.43, alpha: 1)
            draw(text("Roomtone", font(["Georgia-BoldItalic"], 35, weight: .bold), gold), centeredAt: CGPoint(x: 256, y: 603))
            let heading = chinese ? "加入包廂" : "JOIN ROOM"
            draw(text(heading, .systemFont(ofSize: 42, weight: .heavy), .white), centeredAt: CGPoint(x: 256, y: 550))
            if let qr {
                context.setFillColor(NSColor.white.cgColor)
                context.fill(CGRect(x: 52, y: 98, width: 408, height: 400))
                context.interpolationQuality = .none
                context.draw(qr, in: CGRect(x: 76, y: 118, width: 360, height: 360))
            } else {
                draw(text(chinese ? "歡迎光臨" : "WELCOME", .systemFont(ofSize: 36, weight: .bold), ink),
                     centeredAt: CGPoint(x: 256, y: 303))
            }
            if hasWeb {
                let camera = chinese ? "相機 · 網頁遙控" : "Camera · Web remote"
                draw(text(camera, .systemFont(ofSize: 27, weight: .bold), ink), centeredAt: CGPoint(x: 256, y: 72))
            }
            let app = chinese ? "Roomtone Mic · 麥克風" : "Roomtone Mic · Microphone"
            draw(text(app, .systemFont(ofSize: 26, weight: .bold), ink), centeredAt: CGPoint(x: 256, y: hasWeb ? 34 : 60))
        }
    }

    /// Something moving on the TV, out of focus: what the room sees of a YouTube video.
    static func videoGlow() -> CGImage {
        make(512, 288) { context, size in
            context.setFillColor(rgb(0.12, 0.16, 0.3))
            context.fill(CGRect(origin: .zero, size: size))
            let blobs: [(CGRect, CGColor)] = [
                (CGRect(x: 40, y: 60, width: 260, height: 200), rgb(0.5, 0.42, 0.62, 0.8)),
                (CGRect(x: 250, y: 20, width: 240, height: 180), rgb(0.85, 0.6, 0.45, 0.7)),
                (CGRect(x: 150, y: 150, width: 200, height: 130), rgb(0.35, 0.6, 0.75, 0.7))
            ]
            for (rect, color) in blobs {
                context.setFillColor(color)
                context.fillEllipse(in: rect)
            }
            context.setFillColor(rgb(1, 1, 0.9, 0.85))
            context.fill(CGRect(x: 120, y: 26, width: 272, height: 14))
        }
    }

    /// The tear-off day calendar, showing today.
    static func calendar() -> CGImage {
        make(300, 425) { context, size in
            context.setFillColor(rgb(0.93, 0.91, 0.84))
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(rgb(0.72, 0.1, 0.08))
            context.fill(CGRect(x: 0, y: 345, width: 300, height: 80))
            let now = Calendar(identifier: .gregorian).dateComponents([.month, .day, .weekday], from: Date())
            let months = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "十一", "十二"]
            let days = ["日", "一", "二", "三", "四", "五", "六"]
            let serif = ["Songti TC Bold", "STSongti-TC-Bold", "PingFangTC-Semibold"]
            draw(text("\(months[((now.month ?? 1) - 1) % 12])月", font(serif, 40), NSColor(white: 0.97, alpha: 1)), centeredAt: CGPoint(x: 150, y: 385))
            let red = NSColor(red: 0.75, green: 0.1, blue: 0.08, alpha: 1)
            draw(text("\(now.day ?? 1)", font(["Times New Roman Bold", "Georgia-Bold"], 190, weight: .bold), (now.weekday ?? 2) == 1 ? red : NSColor(white: 0.08, alpha: 1)),
                 centeredAt: CGPoint(x: 150, y: 215))
            draw(text("星期\(days[((now.weekday ?? 1) - 1) % 7])", font(serif, 30), NSColor(white: 0.12, alpha: 1)), centeredAt: CGPoint(x: 150, y: 95))
            draw(text("宜 出行 會友   忌 動土", font(serif, 20), NSColor(white: 0.25, alpha: 1)), centeredAt: CGPoint(x: 150, y: 45))
        }
    }

    static func clockFace() -> CGImage {
        make(512, 512) { context, size in
            context.setFillColor(rgb(0.93, 0.92, 0.88))
            context.fillEllipse(in: CGRect(x: 6, y: 6, width: 500, height: 500))
            context.setStrokeColor(rgb(0.15, 0.15, 0.15))
            context.setLineWidth(6)
            context.strokeEllipse(in: CGRect(x: 10, y: 10, width: 492, height: 492))
            let numerals = font(["Helvetica-Bold", "Arial-BoldMT"], 52, weight: .bold)
            for hour in 1...12 {
                let angle = Double.pi / 2 - Double(hour) / 12 * 2 * .pi
                draw(text("\(hour)", numerals, NSColor(white: 0.1, alpha: 1)),
                     centeredAt: CGPoint(x: 256 + cos(angle) * 190, y: 256 + sin(angle) * 190))
            }
            draw(text("QUARTZ", font(["Helvetica"], 22), NSColor(white: 0.3, alpha: 1), kern: 3), centeredAt: CGPoint(x: 256, y: 160))
        }
    }

    /// 福, upside down for good luck arriving.
    static func fu() -> CGImage {
        make(256, 256) { context, size in
            context.setFillColor(rgb(0.66, 0.08, 0.06))
            context.fill(CGRect(origin: .zero, size: size))
            context.setStrokeColor(rgb(0.85, 0.62, 0.25))
            context.setLineWidth(6)
            context.stroke(CGRect(x: 14, y: 14, width: 228, height: 228))
            context.translateBy(x: 128, y: 128)
            context.rotate(by: .pi * 0.75)
            draw(text("福", font(["BiauKaiTC", "Kaiti TC", "STKaiti"], 170), NSColor(red: 0.1, green: 0.06, blue: 0.04, alpha: 1)),
                 centeredAt: .zero)
        }
    }

    /// A mirror ball's little square mirrors, a few catching light.
    static func mirrorTiles() -> CGImage {
        make(256, 128) { context, size in
            var dice = Dice(state: 9)
            for y in stride(from: 0.0, to: 128, by: 8) {
                for x in stride(from: 0.0, to: 256, by: 8) {
                    let v = Double.random(in: 0.25...0.75, using: &dice)
                    let lit = Double.random(in: 0...1, using: &dice) > 0.93
                    context.setFillColor(lit ? rgb(1, 0.92, 0.75) : rgb(v, v, v * 1.02))
                    context.fill(CGRect(x: x, y: y, width: 7, height: 7))
                }
            }
        }
    }

    /// A plain beer can's wrap: green, a white band and 啤酒. No real brand.
    static func beerCan() -> CGImage {
        make(256, 128) { context, size in
            context.setFillColor(rgb(0.16, 0.4, 0.28))
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(rgb(0.92, 0.9, 0.82))
            context.fill(CGRect(x: 0, y: 46, width: size.width, height: 36))
            context.setFillColor(rgb(0.75, 0.18, 0.12))
            context.fill(CGRect(x: 0, y: 40, width: size.width, height: 4))
            context.fill(CGRect(x: 0, y: 84, width: size.width, height: 4))
            let face = font(["PingFangTC-Semibold"], 26, weight: .bold)
            for x in [64.0, 192.0] {
                draw(text("啤酒", face, NSColor(red: 0.16, green: 0.35, blue: 0.25, alpha: 1)), centeredAt: CGPoint(x: x, y: 64))
            }
        }
    }

    /// Old leafy wallpaper, like a 茶室's: pale yellow paper with dark green bamboo-ish leaves. Tiles.
    static func leafWallpaper() -> CGImage {
        make(512, 512) { context, size in
            context.setFillColor(rgb(0.80, 0.79, 0.66))
            context.fill(CGRect(origin: .zero, size: size))
            var dice = Dice(state: 21)
            // Clusters of long leaves; each is drawn again shifted by the tile size so the pattern wraps.
            for _ in 0..<28 {
                let cx = Double.random(in: 0..<512, using: &dice), cy = Double.random(in: 0..<512, using: &dice)
                let base = Double.random(in: 0..<(2 * .pi), using: &dice)
                let dark = Double.random(in: 0...1, using: &dice) > 0.35
                let count = Int.random(in: 3...6, using: &dice)
                for k in 0..<count {
                    let angle = base + Double(k) * 0.42 + Double.random(in: -0.15...0.15, using: &dice)
                    let length = Double.random(in: 34...62, using: &dice)
                    let tone = dark ? rgb(0.25, 0.34, 0.24, 0.64) : rgb(0.43, 0.51, 0.36, 0.51)
                    for dx in [-512.0, 0, 512] {
                        for dy in [-512.0, 0, 512] {
                            context.saveGState()
                            context.translateBy(x: cx + dx, y: cy + dy)
                            context.rotate(by: angle)
                            let leaf = CGMutablePath()
                            leaf.move(to: .zero)
                            leaf.addQuadCurve(to: CGPoint(x: length, y: 0), control: CGPoint(x: length * 0.45, y: length * 0.16))
                            leaf.addQuadCurve(to: .zero, control: CGPoint(x: length * 0.45, y: -length * 0.12))
                            context.addPath(leaf)
                            context.setFillColor(tone)
                            context.fillPath()
                            context.restoreGState()
                        }
                    }
                }
            }
        }
    }

    /// The red LED sign's words, as lit dots on black. The sign shows part of it and scrolls.
    static func ledMarquee() -> CGImage {
        let words = "歡迎光臨  ★  歡唱 KTV  ★  祝您唱得開心  ★  好歌大家唱  ★  "
        let face = font(["PingFangTC-Semibold"], 42, weight: .bold)
        let line = text(words, face, NSColor(red: 1, green: 0.2, blue: 0.1, alpha: 1), glow: NSColor(red: 1, green: 0.1, blue: 0.05, alpha: 1), kern: 4)
        // Exactly one copy wide, so the words wrap around without a seam.
        let width = Int((line.size().width / 4).rounded(.up)) * 4
        return make(width, 64) { context, size in
            context.setFillColor(rgb(0.02, 0.005, 0.005))
            context.fill(CGRect(origin: .zero, size: size))
            line.draw(at: CGPoint(x: 0, y: 8))
            // The gaps between the LEDs.
            context.setFillColor(rgb(0.02, 0.005, 0.005, 0.85))
            for gx in stride(from: 0, to: Int(size.width), by: 4) { context.fill(CGRect(x: CGFloat(gx), y: 0, width: 1.4, height: size.height)) }
            for gy in stride(from: 0, to: Int(size.height), by: 4) { context.fill(CGRect(x: 0, y: CGFloat(gy), width: size.width, height: 1.4)) }
        }
    }

    /// The TV's speaker slots.
    /// The bezel's shadow on the TV glass, black with alpha: heavy under the top lip, lighter at the sides and bottom.
    static func tubeShadow() -> CGImage {
        make(512, 288) { context, size in
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            func band(_ alpha: CGFloat, from start: CGPoint, to end: CGPoint) {
                let colors = [CGColor(gray: 0, alpha: alpha), CGColor(gray: 0, alpha: 0)] as CFArray
                let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!
                context.drawLinearGradient(gradient, start: start, end: end, options: [])
            }
            let w = size.width, h = size.height
            band(0.8, from: CGPoint(x: 0, y: h), to: CGPoint(x: 0, y: h * 0.75))
            band(0.4, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: h * 0.12))
            band(0.5, from: CGPoint(x: 0, y: 0), to: CGPoint(x: w * 0.07, y: 0))
            band(0.5, from: CGPoint(x: w, y: 0), to: CGPoint(x: w * 0.93, y: 0))
        }
    }

    static func slots() -> CGImage {
        make(256, 64) { context, size in
            context.setFillColor(rgb(0.55, 0.55, 0.56))
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(rgb(0.05, 0.05, 0.05))
            for x in stride(from: 8, to: 248, by: 10) {
                context.fill(CGRect(x: x, y: 10, width: 5, height: 44))
            }
        }
    }

    static func badge() -> CGImage {
        make(360, 60) { context, size in
            context.setFillColor(rgb(0.62, 0.62, 0.63))
            context.fill(CGRect(origin: .zero, size: size))
            draw(text("WIDE  ·  STEREO  ·  FLAT", font(["Helvetica-Bold"], 22, weight: .bold), NSColor(white: 0.18, alpha: 1), kern: 2),
                 centeredAt: CGPoint(x: 180, y: 30))
        }
    }

    /// The photo on the cabinet: friends at KTV (`photo.jpg`), or a drawn family photo if it's missing.
    static func photo() -> CGImage {
        image("photo") ?? make(260, 360) { context, size in
            let sky = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                 colors: [rgb(0.62, 0.7, 0.72), rgb(0.82, 0.74, 0.6)] as CFArray, locations: [0, 1])!
            context.drawLinearGradient(sky, start: CGPoint(x: 0, y: 360), end: CGPoint(x: 0, y: 120), options: [])
            context.setFillColor(rgb(0.36, 0.42, 0.3))
            context.fill(CGRect(x: 0, y: 0, width: 260, height: 130))
            let people: [(Double, Double, Double, CGColor)] = [(70, 120, 1.0, rgb(0.55, 0.2, 0.18)), (135, 120, 1.15, rgb(0.2, 0.25, 0.42)),
                                                                 (200, 110, 0.7, rgb(0.85, 0.75, 0.3))]
            for (x, y, s, color) in people {
                context.setFillColor(color)
                context.fill(CGRect(x: x - 24 * s, y: y, width: 48 * s, height: 110 * s))
                context.setFillColor(rgb(0.86, 0.68, 0.55))
                context.fillEllipse(in: CGRect(x: x - 16 * s, y: y + 110 * s, width: 32 * s, height: 36 * s))
            }
            context.setFillColor(rgb(1, 0.95, 0.85, 0.18))
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    static func tissueLabel() -> CGImage {
        make(512, 188) { context, size in
            context.setFillColor(rgb(0.65, 0.71, 0.61))
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(rgb(0.12, 0.30, 0.27))
            context.fill(CGRect(x: 0, y: 31, width: 512, height: 115))
            context.setFillColor(rgb(0.82, 0.72, 0.46))
            context.fill(CGRect(x: 0, y: 32, width: 512, height: 3))
            context.fill(CGRect(x: 0, y: 142, width: 512, height: 3))
            let ink = NSColor(red: 0.94, green: 0.90, blue: 0.75, alpha: 1)
            draw(text("柔柔面紙", .systemFont(ofSize: 56, weight: .semibold), ink, kern: 3),
                 centeredAt: CGPoint(x: 256, y: 91))
        }
    }

    static func songBook() -> CGImage {
        make(300, 400) { context, size in
            context.setFillColor(rgb(0.62, 0.1, 0.12))
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(rgb(0.95, 0.78, 0.2))
            context.fill(CGRect(x: 0, y: 250, width: 300, height: 8))
            let heavy = font(["PingFangTC-Semibold"], 44, weight: .heavy)
            draw(text("卡拉OK", heavy, NSColor(red: 1, green: 0.9, blue: 0.4, alpha: 1)), centeredAt: CGPoint(x: 150, y: 320))
            draw(text("點歌本", heavy, NSColor.white), centeredAt: CGPoint(x: 150, y: 200))
            draw(text("國語 · 台語 · 粵語 · 英文", font(["PingFangTC-Regular"], 20), NSColor(white: 0.95, alpha: 1)), centeredAt: CGPoint(x: 150, y: 120))
        }
    }

    static func manualCover() -> CGImage {
        make(300, 416) { context, size in
            context.setFillColor(rgb(0.6, 0.12, 0.1))
            context.fill(CGRect(origin: .zero, size: size))
            let gold = NSColor(red: 0.96, green: 0.8, blue: 0.4, alpha: 1)
            context.setStrokeColor(gold.cgColor)
            context.setLineWidth(3)
            context.stroke(CGRect(x: 16, y: 16, width: 268, height: 384))
            draw(text("ROOMTONE", font(["Helvetica-Bold"], 34, weight: .heavy), gold, kern: 4), centeredAt: CGPoint(x: 150, y: 330))
            draw(text("KTV-2000", font(["Menlo-Bold"], 20), gold), centeredAt: CGPoint(x: 150, y: 296))
            draw(text("使用說明書", font(["PingFangTC-Semibold"], 46, weight: .heavy), gold), centeredAt: CGPoint(x: 150, y: 190))
            draw(text("OWNER’S MANUAL", font(["Helvetica-Bold"], 20, weight: .bold), gold), centeredAt: CGPoint(x: 150, y: 140))
            draw(text("怎麼連上麥克風", font(["PingFangTC-Regular"], 22), NSColor(white: 0.95, alpha: 1)), centeredAt: CGPoint(x: 150, y: 70))
        }
    }

    static func beerLabel() -> CGImage {
        make(512, 128) { context, size in
            context.setFillColor(rgb(0.86, 0.84, 0.76))
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(rgb(0.1, 0.32, 0.18))
            context.fill(CGRect(x: 0, y: 36, width: 512, height: 56))
            let bold = font(["PingFangTC-Semibold"], 30, weight: .bold)
            for x in [128.0, 384.0] {
                draw(text("啤 酒", bold, NSColor(red: 0.98, green: 0.88, blue: 0.5, alpha: 1)), centeredAt: CGPoint(x: x, y: 64))
            }
        }
    }

    static func newspaper() -> CGImage {
        make(512, 360) { context, size in
            context.setFillColor(rgb(0.82, 0.8, 0.74))
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(rgb(0.15, 0.15, 0.15))
            context.fill(CGRect(x: 30, y: 290, width: 300, height: 40))
            context.setFillColor(rgb(0.4, 0.4, 0.4))
            for column in 0..<6 {
                for line in 0..<26 {
                    if (column + line) % 9 == 0 { continue }
                    context.fill(CGRect(x: 30 + column * 77, y: 20 + line * 10, width: 66, height: 4))
                }
            }
            context.setFillColor(rgb(0.3, 0.3, 0.32))
            context.fill(CGRect(x: 350, y: 180, width: 130, height: 100))
        }
    }

    static func leaf() -> CGImage {
        make(128, 160) { context, size in
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 64, y: 6))
            path.addCurve(to: CGPoint(x: 64, y: 140), control1: CGPoint(x: 150, y: 60), control2: CGPoint(x: 110, y: 160))
            path.addCurve(to: CGPoint(x: 64, y: 6), control1: CGPoint(x: 18, y: 160), control2: CGPoint(x: -22, y: 60))
            context.addPath(path)
            context.setFillColor(rgb(0.2, 0.36, 0.12))
            context.fillPath()
            context.setStrokeColor(rgb(0.45, 0.6, 0.25, 0.8))
            context.setLineWidth(3)
            context.move(to: CGPoint(x: 64, y: 12))
            context.addLine(to: CGPoint(x: 64, y: 130))
            context.strokePath()
            context.setFillColor(rgb(0.75, 0.75, 0.3, 0.35))
            context.fillEllipse(in: CGRect(x: 70, y: 50, width: 26, height: 40))
        }
    }

    /// A round crocheted doily.
    static func doily() -> CGImage {
        make(256, 256) { context, size in
            context.setStrokeColor(rgb(0.93, 0.92, 0.88))
            context.setFillColor(rgb(0.93, 0.92, 0.88))
            for ring in stride(from: 20.0, through: 120, by: 14) {
                context.setLineWidth(3)
                context.strokeEllipse(in: CGRect(x: 128 - ring, y: 128 - ring, width: ring * 2, height: ring * 2))
            }
            for i in 0..<24 {
                let a = Double(i) / 24 * 2 * .pi
                context.setLineWidth(2)
                context.move(to: CGPoint(x: 128 + cos(a) * 20, y: 128 + sin(a) * 20))
                context.addLine(to: CGPoint(x: 128 + cos(a) * 120, y: 128 + sin(a) * 120))
                context.strokePath()
                context.fillEllipse(in: CGRect(x: 128 + cos(a) * 118 - 8, y: 128 + sin(a) * 118 - 8, width: 16, height: 16))
            }
        }
    }

    /// Dots of colored light, for the party light's lenses.
    static func dots(seed: UInt64) -> CGImage {
        make(256, 256) { context, size in
            context.setFillColor(rgb(0, 0, 0))
            context.fill(CGRect(origin: .zero, size: size))
            var dice = Dice(state: seed)
            for _ in 0..<22 {
                let x = Double.random(in: 20...236, using: &dice), y = Double.random(in: 20...236, using: &dice)
                let r = Double.random(in: 5...11, using: &dice)
                let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                          colors: [rgb(1, 1, 1), rgb(1, 1, 1, 0)] as CFArray, locations: [0.4, 1])!
                context.drawRadialGradient(gradient, startCenter: CGPoint(x: x, y: y), startRadius: 0,
                                           endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
            }
        }
    }

    /// What a mirror ball throws: many small soft spots of light.
    static func mirrorDots(seed: UInt64) -> CGImage {
        make(256, 256) { context, size in
            context.setFillColor(rgb(0, 0, 0))
            context.fill(CGRect(origin: .zero, size: size))
            var dice = Dice(state: seed)
            let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                      colors: [rgb(1, 1, 1), rgb(1, 1, 1, 0)] as CFArray, locations: [0.3, 1])!
            for _ in 0..<80 {
                let x = Double.random(in: 12...244, using: &dice), y = Double.random(in: 12...244, using: &dice)
                let r = Double.random(in: 2.2...4.2, using: &dice)
                context.drawRadialGradient(gradient, startCenter: CGPoint(x: x, y: y), startRadius: 0,
                                           endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
            }
        }
    }

    /// Small squares in party colors.
    static func facets() -> CGImage {
        make(256, 128) { context, size in
            var dice = Dice(state: 5)
            let colors = [rgb(1, 0.3, 0.1), rgb(1, 0.22, 0.48), rgb(1, 0.72, 0.2), rgb(0.95, 0.5, 0.3)]
            for y in stride(from: 0.0, to: 128, by: 10) {
                for x in stride(from: 0.0, to: 256, by: 10) {
                    context.setFillColor(colors[Int.random(in: 0..<4, using: &dice)])
                    context.fill(CGRect(x: x, y: y, width: 9, height: 9))
                }
            }
        }
    }

    /// The apartment block across the alley at night: tiled walls, lit and dark windows behind iron bars,
    /// air conditioners, and the street's orange glow from below.
    static func city() -> CGImage {
        make(2048, 1024) { context, size in
            let sky = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                 colors: [rgb(0.2, 0.11, 0.07), rgb(0.035, 0.035, 0.05)] as CFArray, locations: [0, 1])!
            context.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: 1024), options: [])
            var dice = Dice(state: 21)
            // Far blocks.
            var x = 0.0
            while x < 2048 {
                let w = Double.random(in: 160...360, using: &dice), h = Double.random(in: 500...900, using: &dice)
                context.setFillColor(rgb(0.04, 0.04, 0.05))
                context.fill(CGRect(x: x, y: 0, width: w, height: h))
                for _ in 0..<Int(w * h / 9000) {
                    if Double.random(in: 0...1, using: &dice) < 0.25 {
                        context.setFillColor(rgb(0.6, 0.45, 0.25, Double.random(in: 0.2...0.6, using: &dice)))
                        context.fill(CGRect(x: x + Double.random(in: 8...(w - 20), using: &dice),
                                            y: Double.random(in: 20...(h - 20), using: &dice), width: 9, height: 7))
                    }
                }
                x += w + Double.random(in: 10...60, using: &dice)
            }
            // The near block: a wall of small tiles, lit warmer near the street.
            let wall = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: [rgb(0.3, 0.2, 0.13), rgb(0.12, 0.1, 0.09), rgb(0.07, 0.065, 0.065)] as CFArray,
                                  locations: [0, 0.45, 1])!
            context.saveGState()
            context.clip(to: CGRect(x: 300, y: 0, width: 1500, height: 930))
            context.drawLinearGradient(wall, start: .zero, end: CGPoint(x: 0, y: 930), options: [])
            context.restoreGState()
            for floor in 0..<5 {
                let y = 40.0 + Double(floor) * 180
                for column in 0..<6 {
                    let wx = 360 + Double(column) * 240
                    let window = CGRect(x: wx, y: y + 40, width: 150, height: 100)
                    let roll = Double.random(in: 0...1, using: &dice)
                    let color: CGColor
                    if roll < 0.4 {
                        color = rgb(0.03, 0.03, 0.035)
                    } else if roll < 0.65 {
                        color = rgb(0.95, 0.68, 0.35)
                    } else if roll < 0.88 {
                        color = rgb(0.72, 0.92, 0.82)
                    } else {
                        color = rgb(0.3, 0.42, 0.85)
                    }
                    context.setFillColor(color)
                    context.fill(window)
                    // Curtains half drawn in some.
                    if roll > 0.4, Double.random(in: 0...1, using: &dice) < 0.5 {
                        context.setFillColor(rgb(0.4, 0.3, 0.25, 0.7))
                        context.fill(CGRect(x: wx, y: y + 40, width: 60, height: 100))
                    }
                    // Iron bars over every window.
                    context.setFillColor(rgb(0.08, 0.08, 0.08, 0.9))
                    for bar in stride(from: wx - 6, through: wx + 156, by: 14) {
                        context.fill(CGRect(x: bar, y: y + 32, width: 3, height: 118))
                    }
                    context.fill(CGRect(x: wx - 10, y: y + 30, width: 170, height: 4))
                    context.fill(CGRect(x: wx - 10, y: y + 148, width: 170, height: 4))
                    // An air conditioner under some.
                    if Double.random(in: 0...1, using: &dice) < 0.45 {
                        context.setFillColor(rgb(0.25, 0.24, 0.22))
                        context.fill(CGRect(x: wx + 30, y: y + 2, width: 70, height: 26))
                    }
                }
            }
            // The street light's glow from below, and a little shop sign.
            let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: [rgb(1, 0.6, 0.25, 0.55), rgb(1, 0.5, 0.2, 0)] as CFArray, locations: [0, 1])!
            context.drawRadialGradient(glow, startCenter: CGPoint(x: 1300, y: 0), startRadius: 0,
                                       endCenter: CGPoint(x: 1300, y: 0), endRadius: 520, options: [])
            context.setFillColor(rgb(0.75, 0.08, 0.08))
            context.fill(CGRect(x: 1840, y: 120, width: 60, height: 260))
            draw(text("旅\n社", font(["PingFangTC-Semibold"], 44, weight: .bold), NSColor(red: 1, green: 0.85, blue: 0.75, alpha: 1)),
                 centeredAt: CGPoint(x: 1870, y: 250))
        }
    }

    static func fanRotorSweep() -> CGImage {
        make(256, 256) { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let colors = [
                rgb(0.33, 0.50, 0.56, 0), rgb(0.33, 0.50, 0.56, 0.15),
                rgb(0.34, 0.53, 0.59, 0.31), rgb(0.34, 0.53, 0.59, 0.22),
                rgb(0.34, 0.53, 0.59, 0),
            ]
            if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray,
                                         locations: [0.04, 0.24, 0.60, 0.88, 0.99]) {
                context.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                           endCenter: center, endRadius: 127, options: [])
            }
        }
    }

    /// A dim room for shiny things to reflect: the lamp, the window and the hallway.
    static func environment() -> CGImage {
        make(256, 128) { context, size in
            let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                      colors: [rgb(0.05, 0.04, 0.035), rgb(0.22, 0.17, 0.13), rgb(0.08, 0.07, 0.065)] as CFArray,
                                      locations: [0, 0.5, 1])!
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 128), options: [])
            context.setFillColor(rgb(1, 0.72, 0.42, 0.9))
            context.fillEllipse(in: CGRect(x: 40, y: 58, width: 22, height: 16))
            context.setFillColor(rgb(0.95, 0.6, 0.3, 0.6))
            context.fill(CGRect(x: 120, y: 62, width: 34, height: 26))
            context.setFillColor(rgb(0.75, 1, 0.88, 0.6))
            context.fill(CGRect(x: 200, y: 52, width: 14, height: 36))
        }
    }
}
