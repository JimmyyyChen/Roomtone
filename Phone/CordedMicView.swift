import SwiftUI

/// The phone as an old corded karaoke mic: a silver mesh ball that glows from inside when you sing,
/// a black handle with an ON/OFF switch, and a coiled cord running off the bottom of the screen.
struct CordedMicView: View {
    @ObservedObject var client: MicClient
    let flip: () -> Void

    @State private var hint: String?
    @State private var drag: CGFloat = 0

    private var paired: Bool { client.state == .ready || client.state == .live }
    private var on: Bool { client.state == .live || client.permissionPending }
    private var level: Double { client.state == .live ? min(1, client.meter * 1.25) : 0 }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let ball = min(width * 0.64, height * 0.34)
            ZStack(alignment: .top) {
                backdrop(ball: ball)
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 8)
                    TiltStage(degrees: 9) { mic(ball: ball, height: height) }
                }
            }
            .frame(width: width, height: height)
        }
        .background(MicColor.night.ignoresSafeArea())
        .ignoresSafeArea(edges: .bottom)
    }

    /// The mic itself: ball, collar, handle and cord.
    private func mic(ball: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            MeshBall(glow: level, live: client.state == .live)
                .frame(width: ball, height: ball)
                .shadow(color: MicColor.amber.opacity(0.25 + level * 0.55), radius: 8 + level * 34)
                .animation(.linear(duration: 0.08), value: level)
                .accessibilityHidden(true)
            Collar()
                .frame(width: ball * 0.5, height: 26)
                .padding(.top, -6)
            handle(width: ball * 0.42, height: max(170, height * 0.3))
                .zIndex(1)
            // The handle's round bottom ends a little above its frame; tuck the cord into it.
            Cord()
                .frame(width: 60)
                .frame(maxHeight: .infinity)
                .padding(.top, -(ball * 0.42 * 0.68 * 0.2) - 8)
        }
    }

    private func backdrop(ball: CGFloat) -> some View {
        ZStack {
            RoomBokeh()
            RadialGradient(colors: [Color(red: 0.32, green: 0.18, blue: 0.10).opacity(0.75 + level * 0.25), .clear],
                           center: UnitPoint(x: 0.5, y: 0.3), startRadius: 0, endRadius: ball * 1.5)
            FilmSpecks()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private var topBar: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(status)
                    .font(.system(size: 15, weight: .bold, design: .monospaced))
                    .foregroundStyle(on ? MicColor.amber : MicColor.print)
                if let detail = hint ?? detail {
                    Text(detail)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(MicColor.print.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minHeight: 58, alignment: .top)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            Button(action: flip) {
                Label(tr("遙控器", "Remote"), systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .foregroundStyle(MicColor.print)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("回到遙控器", "Back to the remote"))
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private var status: String {
        switch client.state {
        case .live: client.mixer?.muted == true ? tr("收音中 · Mac 已靜音", "MIC ON · MAC MUTED") : tr("收音中", "Mic on")
        case .ready: client.permissionPending ? tr("正在開啟…", "TURNING ON…") : tr("麥克風已關閉", "Mic off")
        case .searching, .connecting: tr("正在連線…", "FINDING ROOM…")
        case .idle, .issue: tr("未連線", "Not connected")
        }
    }

    private var detail: String? {
        switch client.state {
        case .live:
            if client.mixer?.muted == true {
                return tr("回到遙控器按「解除靜音」讓 Mac 播放人聲。", "Tap Unmute on the remote to hear your voice on the Mac.")
            }
            if let song = client.songs?.current { return "▶ " + song.track.name }
            return tr("點開關或往下滑即可關閉麥克風。", "Tap the switch or slide down to mute.")
        case .ready: return tr("點開關或往上滑即可開始唱。", "Tap the switch or slide up to sing.")
        case .searching, .connecting: return tr("請保持 Mac 上的 Roomtone 開啟。", "Keep Roomtone open on the Mac.")
        case .idle: return tr("回到遙控器以連接 Mac。", "Flip to the remote to join a room.")
        case .issue(let message): return message
        }
    }

    // MARK: - Handle and switch

    private func handle(width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .top) {
            HandleShape()
                .fill(LinearGradient(stops: [
                    .init(color: Color(white: 0.06), location: 0),
                    .init(color: Color(white: 0.2), location: 0.3),
                    .init(color: Color(white: 0.11), location: 0.55),
                    .init(color: Color(white: 0.04), location: 1),
                ], startPoint: .leading, endPoint: .trailing))
            HandleShape()
                .stroke(Color.white.opacity(0.06), lineWidth: 1)
            // Grip rings near the bottom.
            VStack(spacing: 5) {
                ForEach(0..<6, id: \.self) { _ in
                    Rectangle().fill(Color.black.opacity(0.45)).frame(height: 1.2)
                }
            }
            .frame(width: width * 0.66)
            .padding(.top, height * 0.68)
            VStack(spacing: 10) {
                slideSwitch
                Text("Roomtone")
                    .font(.system(size: 11, weight: .semibold, design: .serif))
                    .italic()
                    .foregroundStyle(Color(white: 0.7))
                Text("KTV-88")
                    .font(.system(size: 7.5, weight: .bold).width(.condensed))
                    .tracking(1.5)
                    .foregroundStyle(Color(white: 0.5))
            }
            .padding(.top, 22)
        }
        .frame(width: width, height: height)
    }

    private var slideSwitch: some View {
        let travel: CGFloat = 26
        let base: CGFloat = on ? -travel / 2 : travel / 2
        let y = min(max(base + drag, -travel / 2), travel / 2)
        return HStack(spacing: 7) {
            VStack(spacing: 0) {
                Text(tr("開", "ON")).foregroundStyle(on ? MicColor.amber : Color(white: 0.55))
                Spacer()
                Text(tr("關", "OFF")).foregroundStyle(on ? Color(white: 0.55) : Color(white: 0.85))
            }
            .font(.system(size: 8, weight: .heavy).width(.condensed))
            .frame(height: 56)
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.black)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.1), lineWidth: 1))
                    .frame(width: 18, height: 56)
                RoundedRectangle(cornerRadius: 3)
                    .fill(LinearGradient(colors: [Color(white: 0.85), Color(white: 0.5)], startPoint: .top, endPoint: .bottom))
                    .overlay {
                        VStack(spacing: 2.5) {
                            ForEach(0..<4, id: \.self) { _ in Rectangle().fill(Color.black.opacity(0.35)).frame(height: 1) }
                        }
                        .padding(.horizontal, 3)
                    }
                    .frame(width: 14, height: 22)
                    .offset(y: y)
            }
            Circle()
                .fill(client.state == .live ? MicColor.led : Color(red: 0.25, green: 0.07, blue: 0.06))
                .frame(width: 6, height: 6)
                .shadow(color: client.state == .live ? MicColor.led : .clear, radius: 4)
        }
        .frame(minWidth: 68, minHeight: 84)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in drag = value.translation.height }
                .onEnded { value in
                    let moved = abs(value.translation.height) > 6
                    let wantOn = moved ? value.translation.height < 0 : !on
                    drag = 0
                    set(wantOn)
                }
        )
        .animation(.spring(response: 0.18, dampingFraction: 0.8), value: on)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("麥克風開關", "Microphone switch"))
        .accessibilityValue(on ? tr("開", "On") : tr("關", "Off"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { set(!on) }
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

/// The silver mesh ball. Its holes let out a warm light while you sing.
private struct MeshBall: View {
    let glow: Double
    let live: Bool
    @ObservedObject private var tilt = Tilt.shared

    var body: some View {
        let lightX = 0.32 + tilt.x * 0.18, lightY = 0.38 + tilt.y * 0.14
        return Canvas { context, size in
            let d = min(size.width, size.height)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = d / 2
            let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: d, height: d))
            context.fill(circle, with: .radialGradient(
                Gradient(colors: [Color(white: 0.93), Color(white: 0.66), Color(white: 0.36), Color(white: 0.16)]),
                center: CGPoint(x: center.x - radius * lightX, y: center.y - radius * lightY),
                startRadius: 0, endRadius: d * 0.95))

            // A hex grid of holes, smaller and flatter toward the edge of the ball.
            let spacing = d / 27
            let row = spacing * 0.866
            var y = -radius
            var odd = false
            while y <= radius {
                var x = -radius + (odd ? spacing / 2 : 0)
                while x <= radius {
                    let r = (x * x + y * y).squareRoot() / radius
                    if r < 0.97 {
                        let z = (1 - r * r).squareRoot()
                        let size = spacing * 0.36 * (0.45 + 0.55 * z)
                        let light = live ? glow * (0.45 + 0.55 * z) : 0
                        let hole = CGRect(x: center.x + x - size / 2, y: center.y + y - size * (0.5 + 0.5 * z) / 2,
                                          width: size, height: size * (0.5 + 0.5 * z))
                        let color = Color(red: 0.08 + 0.92 * light, green: 0.07 + 0.58 * light, blue: 0.07 + 0.22 * light)
                        context.fill(Path(ellipseIn: hole), with: .color(color))
                    }
                    x += spacing
                }
                y += row
                odd.toggle()
            }

            // The chrome band around the middle, and a soft shine on top.
            var band = Path()
            band.addArc(center: CGPoint(x: center.x, y: center.y - radius * 0.02), radius: radius,
                        startAngle: .degrees(8), endAngle: .degrees(172), clockwise: false)
            let squash = CGAffineTransform(translationX: 0, y: center.y).scaledBy(x: 1, y: 0.16).translatedBy(x: 0, y: -center.y)
            context.stroke(band.applying(squash), with: .color(Color(white: 0.92, opacity: 0.75)), lineWidth: 2.2)
            context.fill(Path(ellipseIn: CGRect(x: center.x - radius * (lightX + 0.23), y: center.y - radius * (lightY + 0.44),
                                                width: radius * 0.62, height: radius * 0.34)),
                         with: .color(.white.opacity(0.16)))
            context.stroke(circle, with: .color(.black.opacity(0.5)), lineWidth: 1.5)
        }
    }
}

/// The chrome ring between the ball and the handle, with a red stripe.
private struct Collar: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(LinearGradient(stops: [
                .init(color: Color(white: 0.25), location: 0),
                .init(color: Color(white: 0.88), location: 0.3),
                .init(color: Color(white: 0.55), location: 0.6),
                .init(color: Color(white: 0.18), location: 1),
            ], startPoint: .leading, endPoint: .trailing))
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color(red: 0.62, green: 0.16, blue: 0.12))
                    .frame(height: 4)
                    .padding(.bottom, 5)
            }
    }
}

/// The handle narrows toward the bottom.
private struct HandleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let bottom = rect.width * 0.68
        let inset = (rect.width - bottom) / 2
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.maxY - bottom / 2))
        path.addQuadCurve(to: CGPoint(x: rect.minX + inset, y: rect.maxY - bottom / 2),
                          control: CGPoint(x: rect.midX, y: rect.maxY + bottom * 0.1))
        path.closeSubpath()
        return path
    }
}

/// A black coiled cord hanging off the bottom of the screen.
private struct Cord: View {
    var body: some View {
        Canvas { context, size in
            let loops = Int(size.height / 9) + 2
            for index in 0..<loops {
                let y = CGFloat(index) * 9 - 4
                let sway = sin(CGFloat(index) * 0.18) * 7
                let rect = CGRect(x: size.width / 2 - 17 + sway, y: y, width: 34, height: 13)
                context.stroke(Path(ellipseIn: rect), with: .color(Color(white: 0.04)), lineWidth: 4.2)
                var front = Path()
                front.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: 17,
                             startAngle: .degrees(20), endAngle: .degrees(160), clockwise: false)
                let squash = CGAffineTransform(translationX: 0, y: rect.midY).scaledBy(x: 1, y: 13 / 34).translatedBy(x: 0, y: -rect.midY)
                context.stroke(front.applying(squash), with: .color(Color(white: 0.3)), lineWidth: 1.1)
            }
        }
        .accessibilityHidden(true)
    }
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
