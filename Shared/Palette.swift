import SwiftUI

struct MixerSlider: View {
    let control: MixerControl
    @Binding var value: Double

    var body: some View {
        let percent = Int((value * 100).rounded())
        let display = percent == 0 && control == .noiseReduction ? "Off" : "\(percent)%"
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
                .accessibilityLabel(control == .noiseReduction ? "Breath and mouth noise reduction" : control.title)
                .accessibilityValue(percent == 0 && control == .noiseReduction ? "Off" : "\(percent) percent")
        }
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
