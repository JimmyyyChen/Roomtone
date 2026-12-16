import CoreMotion
import SceneKit
import SwiftUI
import UIKit

/// Raise a glass, meet the room's clink, then tilt the phone to take a virtual sip.
struct CheersPhoneView: View {
    @ObservedObject var client: MicClient
    @State private var stage = CheersPhoneStage()
    @StateObject private var motion = CheersMotion()
    @State private var phase = Phase.ready
    @State private var count = 0
    @State private var level = 1.0
    @State private var flash = false
    @State private var timeout: Task<Void, Never>?
    @State private var cue: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Phase { case ready, waiting, clinking, drinking, failed }

    var body: some View {
        ZStack {
            Color.black.opacity(0.9).ignoresSafeArea()
            CheersSceneView(stage: stage)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            if flash {
                Circle()
                    .strokeBorder(RemoteColor.amber.opacity(0.75), lineWidth: 2)
                    .frame(width: 184, height: 184)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
            VStack(spacing: 10) {
                HStack {
                    Spacer()
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .bold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(RubberKey(radius: 10))
                    .frame(width: 44, height: 44)
                    .accessibilityLabel(tr("關閉", "Close"))
                }
                Text(tr("乾杯", "Cheers"))
                    .font(KTVType.heading(40))
                    .foregroundStyle(RemoteColor.amber)
                Text(status)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(RemoteColor.print)
                    .accessibilityAddTraits(.updatesFrequently)
                Spacer()
                actionKey
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
        .foregroundStyle(Palette.ink)
        .onAppear {
            motion.start { sample in
                if phase == .ready, sample.raised { raiseGlass() }
                if phase == .drinking, level > 0 {
                    level = max(0, level - sample.sip / 47)
                    stage.setDrink(level: level, tilt: reduceMotion ? 0 : sample.lean)
                }
            }
        }
        .onChange(of: client.toast) { _, round in if let round { update(round) } }
        .onDisappear {
            motion.stop(keepRemoteMotion: !reduceMotion)
            timeout?.cancel()
            cue?.cancel()
        }
    }

    private var status: String {
        let guests = tr("\(count) 人", count == 1 ? "1 guest" : "\(count) guests")
        switch phase {
        case .ready: return tr("舉起手機，或按「舉杯」。", "Raise your phone or tap Raise glass.")
        case .waiting: return count > 0 ? tr("舉杯中 · \(guests)", "Glasses up · \(guests)")
            : tr("正在舉杯…", "Raising your glass…")
        case .clinking: return tr("乾杯！ · \(guests)", "Cheers! · \(guests)")
        case .drinking: return level <= 0.001 ? tr("喝完了！", "Glass empty!")
            : tr("傾斜手機喝一口，也可以點按。", "Tilt the phone to sip, or tap the button.")
        case .failed: return tr("沒有收到 Mac 的回應，請再試一次。", "The Mac didn’t reply. Try again.")
        }
    }

    @ViewBuilder private var actionKey: some View {
        switch phase {
        case .ready, .failed:
            glassKey(phase == .failed ? tr("再試一次", "Try again") : tr("舉杯", "Raise glass"), action: raiseGlass)
        case .waiting, .clinking:
            ProgressView().tint(RemoteColor.amber).frame(height: 49)
        case .drinking:
            glassKey(level <= 0.001 ? tr("再來一杯", "Another glass") : tr("喝一口", "Take a sip")) {
                if level <= 0.001 {
                    level = 1
                    count = 0
                    stage.setDrink(level: 1, tilt: 0)
                    phase = .ready
                } else {
                    level = max(0, level - 0.26)
                    SCNTransaction.begin()
                    SCNTransaction.animationDuration = reduceMotion ? 0 : 0.25
                    stage.setDrink(level: level, tilt: 0)
                    SCNTransaction.commit()
                    KeyFeel.tick()
                }
            }
        }
    }

    private func glassKey(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(RemoteFont.key(17)).foregroundStyle(RemoteColor.ink)
        }
        .buttonStyle(RubberKey(color: RemoteColor.amber, radius: 13))
        .frame(maxWidth: 300).frame(height: 49)
    }

    private func raiseGlass() {
        guard phase == .ready || phase == .failed else { return }
        guard client.cheers() else { phase = .failed; return }
        KeyFeel.key()
        count = 0
        phase = .waiting
        timeout?.cancel()
        timeout = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4.5))
            if !Task.isCancelled, phase == .waiting { phase = .failed }
        }
    }

    private func update(_ round: CheersSnapshot) {
        guard phase == .waiting else { return }
        count = round.count
        guard round.phase == .clinking else { return }
        phase = .clinking
        timeout?.cancel()
        cue = Task { @MainActor in
            let begin = max(0, round.startsIn + CheersCenter.contact - CheersPhoneStage.contact)
            try? await Task.sleep(for: .seconds(begin))
            guard !Task.isCancelled else { return }
            stage.clink(together: round.count > 1)
            try? await Task.sleep(for: .seconds(CheersPhoneStage.contact))
            guard !Task.isCancelled else { return }
            UIImpactFeedbackGenerator(style: round.count > 1 ? .rigid : .soft).impactOccurred()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.09)) { flash = true }
            try? await Task.sleep(for: .seconds(0.14))
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { flash = false }
            try? await Task.sleep(for: .seconds(0.78))
            guard !Task.isCancelled else { return }
            phase = .drinking
        }
    }

    private func close() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { CheersCenter.shared.raising = false }
    }
}

/// Motion is optional. An upright position arms the sip so a phone left flat will not drain the glass.
@MainActor
private final class CheersMotion: ObservableObject {
    struct Sample { let raised: Bool; let sip: Double; let lean: Double }

    private var armed = false

    func start(_ updated: @escaping (Sample) -> Void) {
        armed = false
        let opened = ProcessInfo.processInfo.systemUptime
        Tilt.shared.onCheersMotion = { [weak self] motion in
            guard let self else { return }
            let g = motion.gravity, a = motion.userAcceleration
            if g.y < -0.72 { self.armed = true }
            let raised = g.y < -0.52 && a.y > 0.40 && hypot(a.x, hypot(a.y, a.z)) > 0.72
                && ProcessInfo.processInfo.systemUptime - opened > 0.55
            let sip = self.armed ? min(1, max(0, (g.y + 0.48) * 2.15)) : 0
            let lean = max(-0.32, min(0.32, atan2(g.x, max(0.2, -g.y)))) - 0.09 * sip
            updated(Sample(raised: raised, sip: sip, lean: lean))
        }
        Tilt.shared.start()
    }

    func stop(keepRemoteMotion: Bool) {
        Tilt.shared.onCheersMotion = nil
        if !keepRemoteMotion { Tilt.shared.stop() }
    }
}

private struct CheersSceneView: UIViewRepresentable {
    let stage: CheersPhoneStage

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.scene = stage.scene
        view.pointOfView = stage.cameraNode
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.isPlaying = true
        view.rendersContinuously = true
        view.preferredFramesPerSecond = 60
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {}
}

/// The phone's glass and a friend's, lit like the KTV room at night.
final class CheersPhoneStage {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    /// When the friend's glass touches yours, in seconds after the lift.
    static let contact: TimeInterval = 0.42
    private let mine = SCNNode()
    private let friend = SCNNode()
    private let myGlass = CheersGlass.make(fill: 0.72, seed: 5)

    init() {
        scene.background.contents = nil
        scene.lightingEnvironment.contents = CheersGlass.surroundings()
        scene.lightingEnvironment.intensity = 1.0

        let camera = SCNCamera()
        camera.fieldOfView = 40
        camera.zNear = 0.01
        camera.zFar = 4
        camera.wantsHDR = true
        camera.wantsExposureAdaptation = false
        camera.exposureOffset = -1.4
        camera.averageGray = 0.18
        camera.whitePoint = 1.6
        camera.bloomIntensity = 0.5
        camera.bloomThreshold = 0.9
        camera.bloomBlurRadius = 10
        camera.wantsDepthOfField = true
        camera.focusDistance = 0.3
        camera.fStop = 4
        camera.grainIntensity = 0.2
        camera.grainScale = 1.4
        camera.saturation = 0.92
        cameraNode.camera = camera
        scene.rootNode.addChildNode(cameraNode)

        func light(_ type: SCNLight.LightType, _ color: UIColor, _ intensity: CGFloat, at p: SIMD3<Float>) {
            let node = SCNNode()
            node.light = SCNLight()
            node.light?.type = type
            node.light?.color = color
            node.light?.intensity = intensity
            node.simdPosition = p
            node.simdLook(at: [0, -0.02, -0.3])
            if type == .spot {
                node.light?.spotOuterAngle = 70
                node.light?.spotInnerAngle = 20
            }
            scene.rootNode.addChildNode(node)
        }
        light(.spot, UIColor(red: 1, green: 0.74, blue: 0.48, alpha: 1), 130, at: [-0.45, 0.45, 0.1])
        light(.directional, UIColor(red: 0.62, green: 0.72, blue: 0.95, alpha: 1), 40, at: [0, 0.1, 0.5])
        light(.omni, UIColor(red: 1, green: 0.38, blue: 0.5, alpha: 1), 80, at: [0.4, 0.2, -0.7])
        light(.omni, UIColor(red: 0.3, green: 0.9, blue: 0.82, alpha: 1), 60, at: [-0.4, 0.05, -0.65])
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.color = UIColor(red: 0.35, green: 0.26, blue: 0.2, alpha: 1)
        ambient.light?.intensity = 25
        scene.rootNode.addChildNode(ambient)

        for (holder, glass) in [(mine, myGlass), (friend, CheersGlass.make(fill: 0.8, seed: 11))] {
            glass.simdPosition = [0, -CheersGlass.height * 0.55, 0]
            holder.addChildNode(glass)
            scene.rootNode.addChildNode(holder)
        }
        // Yours, held up in front of you and swaying a little; the friend's waits off the top right.
        mine.simdPosition = [0, -0.035, -0.3]
        mine.simdEulerAngles = [-0.12, 0, 0]
        let sway = SCNAction.sequence([.rotateBy(x: 0, y: 0, z: 0.05, duration: 1.4), .rotateBy(x: 0, y: 0, z: -0.05, duration: 1.4)])
        sway.timingMode = .easeInEaseOut
        mine.runAction(.repeatForever(sway), forKey: "sway")
        friend.simdPosition = [0.26, 0.2, -0.4]
        friend.simdEulerAngles = [0, 0, 0.7]
    }

    /// You lift your glass and the friend's comes down to meet it, knocks, and both go up once.
    func clink(together: Bool) {
        let contact = Self.contact
        mine.removeAllActions()
        friend.removeAllActions()
        friend.simdPosition = [0.26, 0.2, -0.4]
        friend.simdEulerAngles = [0, 0, 0.7]
        friend.isHidden = !together
        func move(_ node: SCNNode, to p: SIMD3<Float>, turn: SIMD3<Float>, _ time: TimeInterval, _ mode: SCNActionTimingMode) -> SCNAction {
            let group = SCNAction.group([.move(to: SCNVector3(p), duration: time),
                                         .rotateTo(x: CGFloat(turn.x), y: CGFloat(turn.y), z: CGFloat(turn.z), duration: time,
                                                   usesShortestUnitArc: true)])
            group.timingMode = mode
            return group
        }
        mine.runAction(.sequence([
            move(mine, to: [-0.012, -0.02, -0.31], turn: [-0.18, 0, -0.22], contact, .easeOut),
            move(mine, to: [-0.022, -0.024, -0.31], turn: [-0.18, 0, -0.27], 0.07, .easeOut),
            move(mine, to: [-0.014, -0.021, -0.31], turn: [-0.18, 0, -0.23], 0.18, .easeInEaseOut),
            .wait(duration: 0.25),
            move(mine, to: [0, -0.035, -0.3], turn: [-0.08, 0, 0], 0.30, .easeInEaseOut),
        ]))
        guard together else { return }
        friend.runAction(.sequence([
            move(friend, to: [0.06, 0.0, -0.32], turn: [0, 0, 0.32], contact, .easeIn),
            move(friend, to: [0.072, 0.006, -0.32], turn: [0, 0, 0.38], 0.07, .easeOut),
            move(friend, to: [0.062, 0.002, -0.32], turn: [0, 0, 0.33], 0.18, .easeInEaseOut),
            .wait(duration: 0.25),
            move(friend, to: [0.06, 0.035, -0.31], turn: [0, 0, 0.12], 0.35, .easeInEaseOut),
            .wait(duration: 0.2),
            move(friend, to: [0.3, 0.3, -0.4], turn: [0, 0, 0.7], 0.5, .easeIn),
        ]))
    }
    func setDrink(level: Double, tilt: Double) {
        let level = Float(max(0, min(1, level)))
        let base: Float = 0.0108
        let fill: Float = (CheersGlass.height - 0.006 - base) * 0.72
        let tilt = Float(tilt)
        mine.simdEulerAngles = [-0.08, 0, tilt]
        if let liquid = myGlass.childNode(withName: "beer", recursively: false) {
            var transform = matrix_identity_float4x4
            transform.columns.0.y = -tilt * 0.65 * level
            transform.columns.1.y = max(0.001, level)
            transform.columns.3.y = base * (1 - level)
            liquid.simdTransform = transform
            liquid.isHidden = level <= 0.001
        }
        if let foam = myGlass.childNode(withName: "foam", recursively: false) {
            foam.simdPivot.columns.3.y = base + fill
            foam.simdPosition.y = base + fill * level
            foam.simdEulerAngles.z = -tilt * 0.65 * level
            foam.simdScale.y = min(1, max(0.001, level * 2.5))
            foam.isHidden = level <= 0.001
        }
        myGlass.childNode(withName: "bubbles", recursively: false)?.isHidden = level < 0.65
    }

}
