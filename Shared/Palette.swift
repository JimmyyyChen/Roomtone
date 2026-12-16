import SwiftUI

/// Traditional Chinese display lettering for the song book, with a simpler face for small keys.
enum KTVType {
    static func heading(_ size: CGFloat) -> Font {
        guard AppLanguage.shared.chinese else { return .custom("Georgia-Bold", fixedSize: size) }
        #if os(macOS)
        return .custom("STSongti-TC-Bold", fixedSize: size)
        #else
        return key(size)
        #endif
    }

    static func key(_ size: CGFloat) -> Font {
        AppLanguage.shared.chinese ? .custom("PingFangTC-Semibold", fixedSize: size)
                                   : .system(size: size, weight: .bold).width(.condensed)
    }
}

struct MixerSlider: View {
    let control: MixerControl
    @Binding var value: Double

    var body: some View {
        let percent = Int((value * 100).rounded())
        let off = percent == 0 && control.offAtZero
        let display = off ? tr("關閉", "Off") : "\(percent)%"
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(control.title).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(display)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Palette.muted)
            }
            Slider(value: $value, in: 0...1, step: 0.01)
                .tint(Palette.accent)
                .accessibilityLabel(control == .noiseReduction ? tr("降低呼吸與口水音", "Breath and mouth noise reduction") : control.title)
                .accessibilityValue(off ? tr("關閉", "Off") : tr("\(percent)%", "\(percent) percent"))
        }
    }
}

struct VoiceSoundPicker: View {
    let selected: VoicePreset
    let choose: (VoicePreset) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
            ForEach(VoicePreset.allCases) { sound in
                Button(sound.title) { choose(sound) }
                    .buttonStyle(SoundChip(selected: sound == selected))
                    .help(sound.summary)
                    .accessibilityHint(sound.summary)
                    .accessibilityAddTraits(sound == selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(MixerControl.sound.title)
    }
}

private struct SoundChip: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .foregroundStyle(selected ? Palette.canvas : Palette.ink)
            .background(selected ? Palette.accent : Palette.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

enum Palette {
    static let canvas = Color(red: 0.065, green: 0.060, blue: 0.075)
    static let panel = Color(red: 0.115, green: 0.102, blue: 0.127)
    static let ink = Color(red: 0.99, green: 0.95, blue: 0.88)
    static let muted = Color(red: 0.72, green: 0.67, blue: 0.71)
    static let accent = Color(red: 1, green: 0.68, blue: 0.53)
    static let green = Color(red: 0.69, green: 0.88, blue: 0.73)
}

struct RoomButton: ButtonStyle {
    var filled = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .foregroundStyle(filled ? Palette.canvas : Palette.ink)
            .background(filled ? Palette.accent : Palette.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

struct LevelMeter: View {
    let level: Double
    let live: Bool

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<18) { index in
                Capsule()
                    .fill(live && Double(index) / 18 < level
                          ? (index < 15 ? Palette.green : Palette.accent)
                          : Palette.ink.opacity(0.1))
                    .frame(height: 5)
            }
        }
        .animation(.linear(duration: 0.08), value: level)
    }
}

/// A dusky rooftop skyline shared by the TV and phone. The sun sits behind the cables.
struct Rooftops: View {
    var wide = false

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let paper = Color(red: 1, green: 0.86, blue: 0.59)
            let night = Color(red: 0.04, green: 0.116, blue: 0.125)
            let sky = Gradient(colors: [Color(red: 0.09, green: 0.28, blue: 0.3),
                                        Color(red: 0.78, green: 0.39, blue: 0.31),
                                        Color(red: 1, green: 0.62, blue: 0.32)])
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .linearGradient(sky, startPoint: .zero, endPoint: CGPoint(x: 0, y: h * 0.83)))
            let sun = CGPoint(x: w * (wide ? 0.86 : 0.69), y: h * 0.58)
            let radius = min(w, h) * 0.15
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .radialGradient(Gradient(colors: [paper.opacity(0.56), .clear]), center: sun,
                                               startRadius: radius, endRadius: radius * 2.6))
            context.fill(Path(ellipseIn: CGRect(x: sun.x - radius, y: sun.y - radius,
                                                width: radius * 2, height: radius * 2)), with: .color(paper))
            for layer in 0...2 {
                let unit = w / CGFloat(22 - layer * 6)
                for i in 0...22 {
                    let x = CGFloat(i) * unit
                    if x > w { break }
                    let variation = CGFloat((i * 17 + layer * 9) % 13) / 100
                    let roof = h * (0.73 + CGFloat(layer) * 0.085 - variation)
                    let shade = night.opacity([0.32, 0.61, 1][layer])
                    context.fill(Path(CGRect(x: x, y: roof, width: unit + 1, height: h - roof)), with: .color(shade))
                    if i % 3 == 1 {
                        context.fill(Path(roundedRect: CGRect(x: x + unit * 0.3, y: roof - h * 0.063,
                                                              width: unit * 0.3, height: h * 0.07),
                                          cornerRadius: 2), with: .color(shade))
                    }
                    if layer == 2 && i % 3 != 0 {
                        context.fill(Path(CGRect(x: x + unit * 0.2, y: roof + 6, width: unit * 0.27, height: 3)),
                                     with: .color(paper.opacity(0.65)))
                    }
                }
            }
            let pole = w * (wide ? 0.11 : 0.22)
            context.fill(Path(CGRect(x: pole - 3, y: h * 0.23, width: 6, height: h * 0.63)), with: .color(night))
            for y in [0.30, 0.39, 0.44] {
                let top = h * y
                context.fill(Path(CGRect(x: pole - 22, y: top, width: 44, height: 3)), with: .color(night))
                var wire = Path()
                wire.move(to: CGPoint(x: 0, y: top - 1))
                wire.addQuadCurve(to: CGPoint(x: pole, y: top), control: CGPoint(x: pole / 2, y: top + 14))
                wire.addQuadCurve(to: CGPoint(x: w, y: top - h * 0.16),
                                  control: CGPoint(x: w * 0.72, y: top + h * 0.33))
                context.stroke(wire, with: .color(night.opacity(0.84)), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
