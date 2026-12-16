import AppKit
import SwiftUI

// The room's controls, drawn like the gear in a 2000s Taiwanese KTV room: the song machine's blue
// screen on the TV (點歌 pages, 下一首 ticker, 原唱/伴唱 tags), a button panel with a green display,
// and the karaoke amp's brushed-metal faceplate.

// MARK: - Look

enum KTV {
    static let yellow = Color(red: 0.94, green: 0.84, blue: 0.45)
    static let orange = Color(red: 0.9, green: 0.6, blue: 0.32)
    static let red = Color(red: 0.72, green: 0.22, blue: 0.17)
    static let cyan = Color(red: 0.62, green: 0.84, blue: 0.86)
    /// An old TV's on-screen letters.
    static let osdGreen = Color(red: 0.35, green: 1, blue: 0.42)
    static let osdYellow = Color(red: 1, green: 0.92, blue: 0.3)
    static let pink = Color(red: 0.88, green: 0.56, blue: 0.68)
    static let blue = Color(red: 0.14, green: 0.32, blue: 0.31)
    static let deepBlue = Color(red: 0.055, green: 0.16, blue: 0.17)
    static let navy = Color(red: 0.035, green: 0.08, blue: 0.09)
    static let gold = Color(red: 0.82, green: 0.72, blue: 0.46)
    /// The blue-green glow of a vacuum fluorescent display.
    static let vfd = Color(red: 0.52, green: 0.9, blue: 0.78)

}

/// Heavy screen text with a black outline and a hard shadow, the way song machines write over video.
struct OutlinedText: View {
    let text: String
    let size: CGFloat
    let color: Color

    init(_ text: String, size: CGFloat, color: Color = KTV.yellow) {
        self.text = text
        self.size = size
        self.color = color
    }

    var body: some View {
        let font = KTVType.key(size)
        let edge = max(0.65, size / 20)
        ZStack {
            ForEach(0..<8, id: \.self) { step in
                let angle = Double(step) * .pi / 4
                Text(text).font(font).foregroundStyle(.black)
                    .offset(x: cos(angle) * edge, y: sin(angle) * edge)
            }
            Text(text).font(font).foregroundStyle(color)
        }
        .lineLimit(1)
        .shadow(color: .black.opacity(0.55), radius: 0, x: edge, y: edge * 1.3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// A glossy blue box with a gold edge, the song machine's basic shape.
struct KTVBox: ViewModifier {
    var corner: CGFloat = 8
    var top = KTV.blue
    var bottom = KTV.deepBlue
    var edge = KTV.gold

    func body(content: Content) -> some View {
        content.background {
            let shape = RoundedRectangle(cornerRadius: corner)
            shape.fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
                .overlay {
                    // The hard gloss line across the middle.
                    shape.fill(LinearGradient(stops: [.init(color: .white.opacity(0.3), location: 0),
                                                      .init(color: .white.opacity(0.08), location: 0.48),
                                                      .init(color: .clear, location: 0.5)],
                                              startPoint: .top, endPoint: .bottom))
                }
                .overlay(shape.strokeBorder(edge, lineWidth: 1.6))
                .overlay(shape.inset(by: -1).stroke(.black.opacity(0.75), lineWidth: 1))
        }
    }
}

extension View {
    func ktvBox(corner: CGFloat = 8, top: Color = KTV.blue, bottom: Color = KTV.deepBlue, edge: Color = KTV.gold) -> some View {
        modifier(KTVBox(corner: corner, top: top, bottom: bottom, edge: edge))
    }
}

/// A button on the song machine's screen: blue with white text, or lit yellow with red text.
struct KTVScreenButton: ButtonStyle {
    var lit = false
    var size: CGFloat = 13

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(KTVType.key(size))
            .foregroundStyle(lit ? Color(red: 0.38, green: 0.10, blue: 0.07) : .white)
            .shadow(color: lit ? .clear : .black, radius: 0, x: 1, y: 1)
            .lineLimit(1)
            .padding(.horizontal, size * 0.8)
            .padding(.vertical, size * 0.35)
            .ktvBox(corner: size * 0.45,
                    top: lit ? Color(red: 0.95, green: 0.88, blue: 0.62) : Color(red: 0.21, green: 0.37, blue: 0.35),
                    bottom: lit ? KTV.orange : KTV.deepBlue,
                    edge: lit ? .white : KTV.gold)
            .brightness(configuration.isPressed ? -0.15 : 0)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

/// The colors of the panel's buttons.
enum KeyColor {
    case red, yellow, green, blue, amber, purple, grey, white

    var faces: (Color, Color) {
        switch self {
        case .red: (Color(red: 0.7, green: 0.33, blue: 0.28), Color(red: 0.42, green: 0.13, blue: 0.11))
        case .yellow: (Color(red: 0.84, green: 0.76, blue: 0.5), Color(red: 0.62, green: 0.5, blue: 0.22))
        case .green: (Color(red: 0.42, green: 0.58, blue: 0.42), Color(red: 0.18, green: 0.32, blue: 0.2))
        case .blue: (Color(red: 0.4, green: 0.5, blue: 0.68), Color(red: 0.17, green: 0.24, blue: 0.4))
        case .amber: (Color(red: 0.82, green: 0.6, blue: 0.4), Color(red: 0.55, green: 0.32, blue: 0.16))
        case .purple: (Color(red: 0.54, green: 0.46, blue: 0.66), Color(red: 0.28, green: 0.2, blue: 0.4))
        case .grey: (Color(white: 0.38), Color(white: 0.2))
        case .white: (Color(red: 0.84, green: 0.82, blue: 0.77), Color(red: 0.6, green: 0.58, blue: 0.53))
        }
    }

    var ink: Color { self == .yellow || self == .white ? Color(white: 0.08) : .white }
}

/// A chunky, glossy plastic key on the KTV button panel, with a localized name.
struct PanelKey: ButtonStyle {
    let color: KeyColor
    var lit = false
    /// Whether the key has a lamp: keys that switch something on, or pick one of several.
    var lamp = false
    var width: CGFloat = 56
    var height: CGFloat = 38

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, color: color, lit: lit, lamp: lamp, width: width, height: height)
    }

    private struct Face: View {
        let configuration: Configuration
        let color: KeyColor
        let lit: Bool
        let lamp: Bool
        let width: CGFloat
        let height: CGFloat
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let pressed = configuration.isPressed
            let (top, bottom) = color.faces
            let shape = RoundedRectangle(cornerRadius: 6)
            return configuration.label
                .foregroundStyle(color.ink)
                .frame(width: width, height: height)
                .background {
                    shape.fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
                        .overlay {
                            shape.fill(LinearGradient(stops: [.init(color: .white.opacity(0.28), location: 0),
                                                              .init(color: .white.opacity(0.06), location: 0.45),
                                                              .init(color: .clear, location: 0.47)],
                                                      startPoint: .top, endPoint: .bottom))
                                .padding(1.5)
                        }
                        .overlay(shape.strokeBorder(.black.opacity(0.65), lineWidth: 1))
                        .shadow(color: lit ? top.opacity(0.6) : .clear, radius: 5)
                        .shadow(color: .black.opacity(0.8), radius: pressed ? 0 : 1, y: pressed ? 0.5 : 2.5)
                }
                .overlay(alignment: .topTrailing) {
                    if lamp {
                        Circle()
                            .fill(lit ? Color(red: 1, green: 0.25, blue: 0.15) : Color(red: 0.25, green: 0.05, blue: 0.04))
                            .overlay(Circle().strokeBorder(.black.opacity(0.5), lineWidth: 0.5))
                            .shadow(color: lit ? .red : .clear, radius: 3)
                            .frame(width: 5, height: 5)
                            .padding(4)
                    }
                }
                .brightness(pressed ? -0.18 : 0)
                .saturation(enabled ? 1 : 0.35)
                .opacity(enabled ? 1 : 0.5)
                .offset(y: pressed ? 1.5 : 0)
                .contentShape(shape)
        }
    }
}

/// The localized label on a panel key.
struct KeyLabel: View {
    let zh: String
    let en: String

    init(_ zh: String, _ en: String) {
        self.zh = zh
        self.en = en
    }

    var body: some View {
        Text(tr(zh, en))
            .font(KTVType.key(14))
            .lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 4)
    }
}

private struct Screw: View {
    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [Color(white: 0.6), Color(white: 0.25)], center: .topLeading, startRadius: 0, endRadius: 6))
            .overlay(Rectangle().fill(.black.opacity(0.6)).frame(width: 5, height: 1).rotationEffect(.degrees(35)))
            .frame(width: 6, height: 6)
    }
}

/// Text on a vacuum fluorescent display: blue-green and glowing.
struct VFDText: View {
    let text: String
    var size: CGFloat = 12
    var color = KTV.vfd

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .semibold, design: .monospaced))
            .foregroundStyle(color)
            .shadow(color: color.opacity(0.8), radius: 3)
            .lineLimit(1)
    }
}

// MARK: - The song machine's front

/// The front of the song machine (點歌機) in the cabinet under the TV: a green display, two mic jacks and
/// rows of loud plastic keys. It is drawn onto the 3D machine, and laid over it, live, when the camera is at the TV.
struct SongMachineFront: View {
    /// The front's size in points. The 3D front has the same shape (`LivingRoomScene.machineSize`).
    static let size = CGSize(width: 650, height: 140)

    @ObservedObject var room: RoomHost
    @ObservedObject var deck: LocalTrackDeck
    @ObservedObject var lyrics: LyricsStore
    @ObservedObject var model = LivingRoomModel.shared
    @ObservedObject private var remover = VocalRemover.shared
    let tv: LivingRoomTV
    let isPlaying: Bool
    let note: String
    let noteIsProblem: Bool
    let nextTitle: String?
    let next: (() -> Void)?
    @State private var flash: (text: String, until: Date)?

    private var saved: Bool {
        if case .saved = tv { return deck.duration > 0 }
        return false
    }

    private var instrumental: Bool { deck.version != .original || deck.wantedVersion != nil }

    private var phoneMissing: Bool { room.status == .waiting || room.status == .starting }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    silver("ROOMTONE", size: 10, weight: .black).tracking(1.5)
                    silver("KTV-2000", size: 8, weight: .bold, mono: true)
                    Spacer(minLength: 0)
                    silver(tr("點歌機", "KARAOKE"), size: 10, weight: .heavy)
                }
                display
                HStack(spacing: 8) {
                    jack("MIC 1")
                    jack("MIC 2")
                    Spacer(minLength: 0)
                    VStack(spacing: 2) {
                        Circle()
                            .fill(Color(red: 1, green: 0.2, blue: 0.12))
                            .shadow(color: .red, radius: 3)
                            .frame(width: 5, height: 5)
                        silver("POWER", size: 6.5, weight: .bold)
                    }
                }
            }
            .frame(width: 196)
            VStack(spacing: 5) {
                HStack(spacing: 5) {
                    key("點歌", "SONGS", .amber, lit: model.bookOpen && model.bookTab != .queue) {
                        if model.bookOpen && model.bookTab != .queue { model.bookOpen = false } else { model.openBook(.mine) }
                    }
                    .help(tr("點歌（⌘F）", "Song book (⌘F)"))
                    key("待播", "QUEUE", .amber, lit: model.bookOpen && model.bookTab == .queue) {
                        if model.bookOpen && model.bookTab == .queue { model.bookOpen = false } else { model.openBook(.queue) }
                    }
                    key("切歌", "SKIP", .red) { next?() }
                        .disabled(next == nil)
                    key("重唱", "REPLAY", .blue) { deck.seek(to: 0) }
                        .disabled(!saved)
                    key(saved && !deck.isPlaying ? "播放" : "暫停", saved && !deck.isPlaying ? "PLAY" : "PAUSE", .yellow) { deck.toggle() }
                        .disabled(!saved)
                    key(instrumental ? "伴唱" : "原唱", instrumental ? "KARAOKE" : "VOCALS", .green, lit: instrumental, lamp: true) { toggleVocals() }
                        .disabled(!saved || deck.sourceURL == nil)
                        .contextMenu {
                            if let source = deck.sourceURL {
                                Toggle(tr("最高品質（RoFormer，較慢）", "Best Quality (RoFormer, Slower)"), isOn: Binding(
                                    get: { LocalTrackDeck.wantsBest(for: source) },
                                    set: { deck.chooseVersion($0 ? .roformer : .demucs) }))
                            }
                        }
                }
                HStack(spacing: 5) {
                    level("音樂", "MUSIC", .music)
                    level("麥克風", "MIC", .mic)
                    level("迴音", "ECHO", .echo)
                }
                HStack(spacing: 5) {
                    key("降 ♭", "KEY −", .purple) { deck.setKey(deck.semitones - 1) }
                        .disabled(!saved || deck.semitones == LocalTrackDeck.keyRange.lowerBound)
                    key("升 ♯", "KEY +", .purple) { deck.setKey(deck.semitones + 1) }
                        .disabled(!saved || deck.semitones == LocalTrackDeck.keyRange.upperBound)
                    key("歌詞", "LYRICS", .grey, lit: lyrics.shown && !lyrics.tracks.isEmpty, lamp: true) { lyrics.shown.toggle() }
                        .disabled(lyrics.tracks.isEmpty)
                        .contextMenu { lyricsMenu }
                    key("客廳", "ROOM", .grey) {
                        model.bookOpen = false
                        model.go(.room)
                    }
                    key("混音", "MIXER", .grey) {
                        model.bookOpen = false
                        model.go(.speaker)
                    }
                    .help(tr("麥克風、音量和配對", "Microphone, levels and pairing"))
                    key("全螢幕", "FULL", .white) { NSApp.keyWindow?.toggleFullScreen(nil) }
                }
            }
        }
        .padding(8)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(faceplate)
    }

    // MARK: Parts

    private func key(_ zh: String, _ en: String, _ color: KeyColor, lit: Bool = false, lamp: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) { KeyLabel(zh, en) }
            .buttonStyle(PanelKey(color: color, lit: lit, lamp: lamp, width: 66, height: 37))
    }

    /// A − and + pair for one level, which shows on the display as it changes.
    private func level(_ zh: String, _ en: String, _ control: MixerControl) -> some View {
        HStack(spacing: 5) {
            key(zh + "▼", en + " −", .white) { nudge(control, -0.05, tr(zh, en)) }
            key(zh + "▲", en + " +", .white) { nudge(control, 0.05, tr(zh, en)) }
        }
    }

    private func nudge(_ control: MixerControl, _ step: Double, _ name: String) {
        let value = min(1, max(0, room.mixer.level(control) + step))
        room.setLevel(control, value)
        let bars = Int((value * 10).rounded())
        flash = (name + " " + String(repeating: "█", count: bars) + String(repeating: "░", count: 10 - bars)
                 + " \(Int((value * 100).rounded()))", Date().addingTimeInterval(1.6))
    }

    private func toggleVocals() {
        guard let source = deck.sourceURL else { return }
        deck.chooseVersion(instrumental ? .original : LocalTrackDeck.wantsBest(for: source) ? .roformer : .demucs)
    }

    @ViewBuilder
    private var lyricsMenu: some View {
        if lyrics.tracks.count > 1 {
            Picker(tr("歌詞語言", "Lyrics language"), selection: Binding(get: { lyrics.selected }, set: { lyrics.choose($0) })) {
                ForEach(lyrics.tracks) { track in
                    Text(track.name).tag(Optional(track.id))
                }
            }
            .pickerStyle(.inline)
        }
        if lyrics.shown, lyrics.current != nil {
            Button(tr("歌詞提早 0.5 秒", "Show lyrics 0.5 s earlier")) { lyrics.nudge(-0.5) }
            Button(tr("歌詞延後 0.5 秒", "Show lyrics 0.5 s later")) { lyrics.nudge(0.5) }
            if lyrics.offset != 0 {
                Button(tr("重設時間（\(String(format: "%+.1f", lyrics.offset)) 秒）", "Reset timing (\(String(format: "%+.1f", lyrics.offset)) s)")) { lyrics.resetTiming() }
            }
        }
    }

    private func silver(_ text: String, size: CGFloat, weight: Font.Weight, mono: Bool = false) -> some View {
        Text(text)
            .font(.system(size: size, weight: weight, design: mono ? .monospaced : .default))
            .foregroundStyle(Color(red: 0.8, green: 0.79, blue: 0.75))
            .lineLimit(1)
    }

    /// A 6.3 mm mic jack.
    private func jack(_ name: String) -> some View {
        HStack(spacing: 4) {
            ZStack {
                Circle().fill(RadialGradient(colors: [Color(white: 0.75), Color(white: 0.35)], center: .topLeading,
                                             startRadius: 0, endRadius: 12))
                Circle().fill(.black).padding(4.5)
            }
            .frame(width: 17, height: 17)
            silver(name, size: 7.5, weight: .bold)
        }
    }

    private var faceplate: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.27), Color(white: 0.16), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
            Canvas { context, size in
                var seed: UInt64 = 7
                for y in stride(from: 0.0, to: size.height, by: 1) {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    let alpha = Double((seed >> 33) % 100) / 100 * 0.06
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)),
                                 with: .color(seed % 2 == 0 ? .white.opacity(alpha) : .black.opacity(alpha)))
                }
            }
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.3), .black.opacity(0.6)], startPoint: .top, endPoint: .bottom),
                              lineWidth: 1.5)
        }
    }

    // MARK: Display

    private var display: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            VStack(alignment: .leading, spacing: 3) {
                if let flash, flash.until > context.date {
                    VFDText(text: flash.text, size: 12)
                } else {
                    VFDText(text: "♪ " + (tv.title ?? tr("請選一首歌", "Pick a song")), size: 12)
                }
                VFDText(text: statusLine, size: 10)
                VFDText(text: noteLine, size: 9.5, color: noteIsProblem ? KTV.orange : KTV.vfd.opacity(0.8))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: 3)
                    .fill(LinearGradient(colors: [Color(red: 0.02, green: 0.09, blue: 0.08), Color(red: 0.01, green: 0.04, blue: 0.04)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay {
                        // The display's fine grid.
                        Canvas { context, size in
                            for y in stride(from: 0.0, to: size.height, by: 2) {
                                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.6)), with: .color(.black.opacity(0.35)))
                            }
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.black, lineWidth: 2))
                    .overlay(RoundedRectangle(cornerRadius: 3).inset(by: -2).stroke(.white.opacity(0.12), lineWidth: 1))
            }
        }
    }

    private var statusLine: String {
        var parts: [String] = []
        switch tv {
        case .off:
            parts.append(tr("待機", "READY"))
        case .youtube:
            parts.append("YOUTUBE " + (isPlaying ? "▶" : "■"))
        case .saved:
            parts.append(deck.timeLabel(deck.position) + "/" + deck.timeLabel(deck.duration) + (deck.isPlaying ? " ▶" : " ❚❚"))
            parts.append(instrumental ? tr("伴唱", "KTV") : tr("原唱", "VOC"))
            if deck.semitones != 0 { parts.append(String(format: "KEY%+d", deck.semitones)) }
        }
        let live = room.status == .live && !room.muted
        parts.append(live ? "MIC●" : room.status == .live ? tr("靜音", "MUTE") : phoneMissing ? tr("未連線", "OFFLINE") : "MIC○")
        return parts.joined(separator: "  ")
    }

    private var noteLine: String {
        if noteIsProblem { return note }
        if let error = deck.versionError { return error }
        if let running = remover.running, running.source == deck.sourceURL {
            return tr("伴唱製作中 \(Int(remover.progress * 100))%", "Preparing karaoke \(Int(remover.progress * 100))%")
        }
        if let nextTitle { return tr("下一首 ▶ ", "Next ▶ ") + nextTitle }
        return tr("已點 \(room.songs.upcoming.count) 首", "Queue · \(room.songs.upcoming.count)")
    }
}

// MARK: - The song book, on the TV

enum SongBookTab: Hashable {
    case mine, search, queue
}

/// What the song book can do with a song.
struct SongBookActions {
    /// Sings a song from My songs now.
    let playSaved: (SavedSong) -> Void
    /// Sings a YouTube video now.
    let playVideo: (YouTubeVideo) -> Void
    /// Adds a YouTube video to 已點 (Up next).
    let add: (YouTubeVideo) -> Void
    /// Opens a song or video file from the Mac.
    let addFile: () -> Void
}

/// The song machine's 點歌 pages, filling the TV's screen: My songs, a YouTube search, and the songs in line.
struct KTVSongBook: View {
    @ObservedObject var room: RoomHost
    @ObservedObject var library: SongLibrary
    @ObservedObject var downloader: VideoDownloader
    @ObservedObject var search: YouTubeSearch
    @ObservedObject var model = LivingRoomModel.shared
    @ObservedObject private var remover = VocalRemover.shared
    @Binding var query: String
    /// The TV screen's size. Everything is sized from it.
    let size: CGSize
    let actions: SongBookActions
    @FocusState private var typing: Bool
    @State private var hovered: String?
    @State private var removing: SavedSong?

    private var k: CGFloat { min(2.2, max(0.62, size.height / 400)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7 * k) {
            header
            tabs
            VStack(spacing: 0) {
                switch model.bookTab {
                case .mine: mine
                case .search: searchPage
                case .queue: queuePage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(5 * k)
            .background(KTV.navy.opacity(0.79), in: RoundedRectangle(cornerRadius: 6 * k))
            .overlay(RoundedRectangle(cornerRadius: 6 * k).strokeBorder(KTV.gold.opacity(0.5)))
            footer
        }
        .padding(10 * k)
        .frame(width: size.width, height: size.height)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.39, green: 0.18, blue: 0.14), KTV.deepBlue, KTV.navy],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                // Light streaks, like the song machine's background loop.
                Canvas { context, canvas in
                    for index in 0..<7 {
                        let x = canvas.width * (CGFloat(index) / 6) - canvas.height * 0.4
                        var stripe = Path()
                        stripe.move(to: CGPoint(x: x, y: canvas.height))
                        stripe.addLine(to: CGPoint(x: x + canvas.height * 0.6, y: 0))
                        context.stroke(stripe, with: .color(.white.opacity(0.035)), lineWidth: 18 * k)
                    }
                }
            }
        }
        .onAppear { if model.bookTab == .search { typing = true } }
        .onChange(of: model.bookTab) { _, tab in typing = tab == .search }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8 * k) {
            Text(tr("點歌本", "Song book"))
                .font(KTVType.heading(25 * k))
                .tracking((AppLanguage.shared.chinese ? 3 : 0.3) * k)
                .foregroundStyle(KTV.yellow)
            Spacer(minLength: 0)
            Text("ROOMTONE  KTV").font(KTVType.key(12 * k)).tracking(1.5 * k).foregroundStyle(KTV.gold)
            Button(tr("返回", "Back")) { model.bookOpen = false }
                .buttonStyle(KTVScreenButton(size: 11 * k))
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(tr("關閉點歌本", "Close song book"))
        }
    }

    private var tabs: some View {
        HStack(spacing: 6 * k) {
            tab(.mine, tr("我的歌曲 \(library.songs.count)", "My songs · \(library.songs.count)"))
            tab(.search, tr("YouTube 搜尋", "Search YouTube"))
            tab(.queue, tr("待播清單 · \(room.songs.upcoming.count)", "Queue · \(room.songs.upcoming.count)"))
            Spacer(minLength: 0)
            if model.bookTab == .mine {
                Button(tr("＋ 加入檔案", "＋ Add file")) { actions.addFile() }
                    .buttonStyle(KTVScreenButton(size: 12 * k))
                    .help(tr("從 Mac 加入歌曲或影片", "Add audio or video from this Mac"))
            }
        }
    }

    private func tab(_ item: SongBookTab, _ title: String) -> some View {
        Button(title) { model.bookTab = item }
            .buttonStyle(KTVScreenButton(lit: model.bookTab == item, size: 14 * k))
    }

    private var footer: some View {
        HStack(spacing: 14 * k) {
            OutlinedText(tr("立即播放會取代現在的歌曲", "Play now replaces the current song"),
                         size: 11 * k, color: .white)
            Spacer(minLength: 0)
            if let next = room.songs.upcoming.first {
                OutlinedText(tr("下一首 ▶ ", "Next ▶ ") + next.track.name, size: 12 * k, color: KTV.cyan)
                    .frame(maxWidth: size.width * 0.45, alignment: .trailing)
            }
        }
    }

    // MARK: Pages

    private var mine: some View {
        list {
            if library.songs.isEmpty {
                message(tr("還沒有歌。用 YouTube 搜尋，或加入檔案。", "Search YouTube or add a file from this Mac to get started."))
            }
            ForEach(Array(library.songs.enumerated()), id: \.element.id) { index, song in
                row(number: index + 1, id: song.id, title: song.title, detail: savedDetail(song)) {
                    queueButton(song.video)
                    Button(tr("立即播放", "Play now")) { actions.playSaved(song) }
                        .buttonStyle(KTVScreenButton(lit: true, size: 12 * k))
                }
                .contextMenu {
                    Button(tr("從我的歌曲移除…", "Remove from My Songs…")) { removing = song }
                }
            }
        }
        .confirmationDialog(tr("從我的歌曲移除「\(removing?.title ?? "這首歌")」？", "Remove \(removing?.title ?? "this song") from My songs?"),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            if let song = removing {
                Button(tr("移除", "Remove"), role: .destructive) { library.remove(song) }
            }
        } message: {
            Text(removing?.video != nil ? tr("已儲存的影片會移到垃圾桶。", "Its saved video goes to the Trash.") : tr("檔案會留在原本的位置。", "The file itself stays where it is."))
        }
    }

    private var searchPage: some View {
        let pasted = YouTubeVideo(link: query)
        let saved = pasted == nil ? library.matches(query) : []
        return VStack(spacing: 5 * k) {
            HStack(spacing: 6 * k) {
                TextField("", text: $query, prompt: Text(tr("歌名、歌手，或貼上 YouTube 連結", "Song, artist, or YouTube link")).foregroundStyle(.white.opacity(0.65)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 14 * k, weight: .bold))
                    .foregroundStyle(.white)
                    .focused($typing)
                    .onSubmit(submit)
                    .padding(.horizontal, 8 * k)
                    .padding(.vertical, 5 * k)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4 * k))
                    .overlay(RoundedRectangle(cornerRadius: 4 * k).strokeBorder(KTV.yellow, lineWidth: 1.5))
                Button(tr("搜尋", "Search"), action: submit)
                    .buttonStyle(KTVScreenButton(lit: true, size: 12 * k))
                    .disabled(KaraokeTrack.searchURL(query) == nil && pasted == nil)
            }
            list {
                if let pasted {
                    row(number: 1, id: pasted.id, title: KaraokeTrack(video: pasted).name, detail: tr("YouTube 連結", "YouTube link")) {
                        videoButtons(pasted)
                    }
                } else {
                    ForEach(Array(saved.enumerated()), id: \.element.id) { index, song in
                        row(number: index + 1, id: song.id, title: song.title, detail: tr("我的歌曲 · ", "My songs · ") + savedDetail(song)) {
                            queueButton(song.video)
                            Button(tr("立即播放", "Play now")) { actions.playSaved(song) }
                                .buttonStyle(KTVScreenButton(lit: true, size: 12 * k))
                        }
                    }
                    youtubeResults(startingAt: saved.count)
                }
            }
        }
    }

    @ViewBuilder
    private func youtubeResults(startingAt offset: Int) -> some View {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            message(tr("輸入歌名或歌手，按 Enter 搜尋。", "Type a song or artist, then press Return."))
        } else if !search.hasKey {
            message(tr("YouTube 搜尋需要 API key。可以在瀏覽器搜尋，再把連結貼上來。", "Search in your browser and paste a link here. In-app search needs a YouTube API key."))
            if let url = KaraokeTrack.searchURL(query) {
                Link(destination: url) { Text(tr("用瀏覽器搜尋 ↗", "Open browser ↗")) }
                    .buttonStyle(KTVScreenButton(size: 12 * k))
                    .padding(6 * k)
            }
        } else if !search.shows(query) {
            message(tr("按 Enter 搜尋 YouTube：「\(text)」", "Press Return to search YouTube for “\(text)”."))
        } else if search.searching {
            message(tr("搜尋中…", "Searching…"))
        } else if let failure = search.failure {
            message(Self.message(failure))
        } else if search.results.isEmpty {
            message(tr("找不到能播放的影片，換個關鍵字試試。", "No playable videos found. Try another search."))
        } else {
            ForEach(Array(search.results.enumerated()), id: \.element.id) { index, result in
                row(number: offset + index + 1, id: result.id, title: result.title, detail: result.channel) {
                    videoButtons(result.video)
                }
            }
        }
    }

    @ViewBuilder
    private func queueButton(_ video: YouTubeVideo?) -> some View {
        if let video, isQueued(video) {
            OutlinedText(tr("已加入", "Queued"), size: 12 * k, color: KTV.cyan)
        } else if let video {
            Button(tr("加入待播", "+ Queue")) { actions.add(video) }
                .buttonStyle(KTVScreenButton(size: 12 * k))
        }
    }

    @ViewBuilder
    private func videoButtons(_ video: YouTubeVideo) -> some View {
        queueButton(video)
        Button(tr("立即播放", "Play now")) { actions.playVideo(video) }
            .buttonStyle(KTVScreenButton(lit: true, size: 12 * k))
    }

    private var queuePage: some View {
        list {
            if let current = room.songs.current {
                row(number: 0, id: "now", title: current.track.name, detail: tr("正在播放 ▶", "Playing ▶")) {
                    if let next = room.songs.upcoming.first {
                        Button(tr("切歌", "Skip")) { room.advanceSong(expected: next.id) }
                            .buttonStyle(KTVScreenButton(lit: true, size: 12 * k))
                    }
                }
            }
            if room.songs.upcoming.isEmpty {
                message(tr("待播清單是空的。從「我的歌曲」或「YouTube 搜尋」加歌。", "The queue is empty. Add a song from My songs or Search YouTube."))
            }
            ForEach(Array(room.songs.upcoming.enumerated()), id: \.element.id) { index, entry in
                row(number: index + 1, id: entry.id.uuidString, title: entry.track.name, detail: queueDetail(entry)) {
                    if index == 0, room.songs.current == nil {
                        Button(tr("開始", "Play")) { room.advanceSong(expected: entry.id) }
                            .buttonStyle(KTVScreenButton(lit: true, size: 12 * k))
                    }
                    Button(tr("刪除", "Remove")) { room.removeSong(entry.id) }
                        .buttonStyle(KTVScreenButton(size: 12 * k))
                }
            }
        }
    }

    // MARK: Rows

    private func list<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) { content() }
        }
        .scrollIndicators(.automatic)
    }

    private func row<Buttons: View>(number: Int, id: String, title: String, detail: String,
                                    @ViewBuilder buttons: () -> Buttons) -> some View {
        let lit = hovered == id
        return HStack(spacing: 8 * k) {
            Text(number == 0 ? tr("現正", "NOW") : String(format: "%03d", number))
                .font(.system(size: 11 * k, weight: .heavy, design: .monospaced))
                .foregroundStyle(KTV.yellow)
                .frame(width: 34 * k, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(KTVType.key(15 * k))
                    .foregroundStyle(lit ? KTV.yellow : .white)
                    .shadow(color: .black, radius: 0, x: 1, y: 1)
                    .lineLimit(1)
                    .help(title)
                Text(detail)
                    .font(.system(size: 11 * k, weight: .bold))
                    .foregroundStyle(KTV.cyan.opacity(0.85))
                    .lineLimit(1)
            }
            Spacer(minLength: 6 * k)
            buttons()
        }
        .padding(.horizontal, 8 * k)
        .padding(.vertical, 4 * k)
        .background(lit ? Color.white.opacity(0.12) : number.isMultiple(of: 2) ? Color.white.opacity(0.05) : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.06)).frame(height: 1) }
        .contentShape(Rectangle())
        .onHover { inside in hovered = inside ? id : hovered == id ? nil : hovered }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12 * k, weight: .bold))
            .foregroundStyle(.white.opacity(0.8))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10 * k)
    }

    // MARK: Status

    private func isQueued(_ video: YouTubeVideo) -> Bool {
        room.songs.current?.video == video || room.songs.upcoming.contains { $0.video == video }
    }

    private func savedDetail(_ song: SavedSong) -> String {
        if BackingTracks.isBacking(song) { return tr("伴奏版", "Backing track") }
        guard let audio = song.preparedAudio else { return tr("原唱", "With vocals") }
        if remover.isReady(.demucs, for: audio) || remover.isReady(.roformer, for: audio) { return tr("伴唱 ✓", "Karaoke ready ✓") }
        if let running = remover.running, running.source == audio { return tr("伴唱製作中 \(Int(remover.progress * 100))%", "Preparing karaoke \(Int(remover.progress * 100))%") }
        return tr("原唱", "With vocals")
    }

    private func queueDetail(_ entry: KaraokeQueue.Entry) -> String {
        if let song = library.song(for: entry.video) { return tr("可唱 · ", "Ready · ") + savedDetail(song) }
        guard let item = downloader.download(for: entry.video) else { return tr("等待下載", "Waiting to download") }
        switch item.state {
        case .waiting, .starting: return tr("等待下載", "Waiting to download")
        case .saving, .finishing: return tr("下載中 \(Int(item.progress * 100))%", "Downloading \(Int(item.progress * 100))%")
        case .failed: return tr("下載失敗", "Download failed")
        }
    }

    private func submit() {
        if let video = YouTubeVideo(link: query) {
            actions.playVideo(video)
        } else if search.hasKey {
            search.search(query)
        }
    }

    private static func message(_ failure: YouTubeSearch.Failure) -> String {
        switch failure {
        case .quota: tr("今天的 YouTube 搜尋次數用完了。可以在瀏覽器搜尋，再把連結貼上來。", "Daily YouTube limit reached. Search in a browser and paste the link.")
        case .offline: tr("連不上 YouTube，請檢查網路。", "Check your internet connection and try again.")
        case .rejected(let reason): tr("YouTube 拒絕了這次搜尋：\(reason)", "YouTube declined this search. \(reason)")
        }
    }
}

// MARK: - On the TV, while a song plays or nothing does

/// The song machine's own marks on the TV: 原唱/伴唱 and key tags, the 下一首 ticker, pause, and problems.
struct KTVScreenMarks: View {
    @ObservedObject var deck: LocalTrackDeck
    let tv: LivingRoomTV
    let size: CGSize
    let nextTitle: String?
    let problem: String?
    let opening: Bool

    private var k: CGFloat { min(2.2, max(0.6, size.height / 400)) }

    var body: some View {
        let saved: Bool = { if case .saved = tv { return true } else { return false } }()
        let instrumental = deck.version != .original || deck.wantedVersion != nil
        ZStack {
            VStack(spacing: 0) {
                HStack(spacing: 6 * k) {
                    if saved {
                        Text(instrumental ? tr("伴唱", "Karaoke") : tr("原唱", "Vocals"))
                            .font(.system(size: 12 * k, weight: .heavy))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7 * k)
                            .padding(.vertical, 2 * k)
                            .ktvBox(corner: 4 * k,
                                    top: instrumental ? Color(red: 0.85, green: 0.58, blue: 0.34) : Color(red: 0.42, green: 0.64, blue: 0.44),
                                    bottom: instrumental ? Color(red: 0.55, green: 0.28, blue: 0.1) : Color(red: 0.14, green: 0.34, blue: 0.18),
                                    edge: .white)
                        if deck.semitones != 0 {
                            Text(String(format: tr("音調 %+d", "KEY %+d"), deck.semitones))
                                .font(.system(size: 11 * k, weight: .heavy, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6 * k)
                                .padding(.vertical, 2 * k)
                                .ktvBox(corner: 4 * k, top: Color(red: 0.55, green: 0.45, blue: 0.72), bottom: Color(red: 0.26, green: 0.18, blue: 0.4), edge: .white)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(8 * k)
                Spacer(minLength: 0)
                // The ticker along the bottom.
                HStack(spacing: 8 * k) {
                    OutlinedText(tr("下一首", "Up next"), size: 11 * k, color: KTV.cyan)
                    OutlinedText(nextTitle ?? tr("已點 0 首 · 請點歌", "Queue empty · Pick a song"), size: 12 * k, color: KTV.yellow)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10 * k)
                .padding(.vertical, 3 * k)
                .background(LinearGradient(colors: [KTV.deepBlue.opacity(0.85), KTV.navy.opacity(0.85)], startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .top) { Rectangle().fill(KTV.gold.opacity(0.8)).frame(height: 1) }
                // Leave the embedded YouTube player's own seek bar exposed.
                .offset(y: saved ? 0 : 32 * k)
            }
            if saved, !deck.isPlaying, !opening, deck.duration > 0 {
                OutlinedText(tr("❚❚ 暫停", "❚❚ Paused"), size: 34 * k, color: .white)
            }
            if let problem {
                Text(problem)
                    .font(.system(size: 12 * k, weight: .heavy))
                    .foregroundStyle(KTV.yellow)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 12 * k)
                    .padding(.vertical, 8 * k)
                    .ktvBox(corner: 6 * k, top: Color(red: 0.66, green: 0.24, blue: 0.2), bottom: Color(red: 0.34, green: 0.08, blue: 0.07))
                    .frame(maxWidth: size.width * 0.8)
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }
}

/// The same room ticket on every page, with a white margin around the code for phone cameras.
struct PairingBadge: View {
    @ObservedObject var room: RoomHost
    var side: CGFloat = 108

    var body: some View {
        if let code = room.pairingCode {
            let linked = room.status == .live || room.status == .connected
            VStack(spacing: 5) {
                Image(nsImage: code).interpolation(.none).resizable()
                    .frame(width: side, height: side)
                    .padding(10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel(tr("包廂配對 QR Code", "Room pairing QR code"))
                Text(linked ? tr("iPhone 已連線", "iPhone linked") : tr("掃描配對", "Pair iPhone"))
                    .font(KTVType.key(14)).foregroundStyle(KTV.yellow)
                Text("Roomtone Mic").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.ink)
            }
            .padding(.bottom, 9)
            .background(KTV.navy.opacity(0.96), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(KTV.gold.opacity(0.75)))
            .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
            .help(linked ? tr("如需更換手機，請先在擴大機中斷連線。", "Disconnect the current iPhone on the mixer before switching phones.")
                         : tr("連上相同的 Wi-Fi，再用 Roomtone Mic 掃描。", "Join the same Wi-Fi and scan with Roomtone Mic."))
        }
    }
}

/// The TV with no song: the song machine’s welcome screen.
struct KTVStandby: View {
    let size: CGSize
    let queued: Int
    let openBook: () -> Void

    private var k: CGFloat { min(2.2, max(0.6, size.height / 400)) }

    /// An old TV's AV-input blue screen with the set's own green and white on-screen letters,
    /// the way a home KTV box sat waiting for a song around 2005.
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.6)) { timeline in
            let blink = Int(timeline.date.timeIntervalSinceReferenceDate / 0.6) % 2 == 0
            ZStack {
                VStack {
                    HStack(alignment: .top) {
                        osd("AV 1", 22, KTV.osdGreen)
                        Spacer()
                        osd(Self.clock.string(from: timeline.date), 18, KTV.osdGreen)
                    }
                    Spacer()
                    HStack {
                        osd(tr("已點 \(queued) 首", "QUEUE \(queued)"), 15, KTV.osdYellow)
                        Spacer()
                        osd("STEREO", 15, KTV.osdGreen)
                    }
                }
                .padding(.horizontal, 26 * k).padding(.vertical, 18 * k)
                VStack(spacing: 8 * k) {
                    Text(tr("請點歌", "SELECT A SONG"))
                        .font(.system(size: 46 * k, weight: .heavy))
                        .foregroundStyle(.white)
                        .shadow(color: .black, radius: 0, x: 3 * k, y: 3 * k)
                    osd(tr("PLEASE SELECT A SONG", "請點歌"), 14, .white)
                    Button(action: openBook) {
                        HStack(spacing: 8 * k) {
                            Text("▶").opacity(blink ? 1 : 0)
                            Text(tr("點歌本  SONG BOOK", "SONG BOOK  點歌本"))
                        }
                        .font(.system(size: 17 * k, weight: .heavy, design: .monospaced))
                        .foregroundStyle(.white)
                        .shadow(color: .black, radius: 0, x: 2 * k, y: 2 * k)
                        .padding(.horizontal, 16 * k).padding(.vertical, 7 * k)
                        .overlay(Rectangle().strokeBorder(.white, lineWidth: 2 * k)
                            .shadow(color: .black, radius: 0, x: 2 * k, y: 2 * k))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 12 * k)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .background(LinearGradient(colors: [Color(red: 0.06, green: 0.18, blue: 0.74), Color(red: 0.03, green: 0.11, blue: 0.6)],
                                   startPoint: .top, endPoint: .bottom))
    }

    private func osd(_ text: String, _ points: CGFloat, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: points * k, weight: .heavy, design: .monospaced))
            .tracking(1.5 * k)
            .foregroundStyle(color)
            .shadow(color: .black, radius: 0, x: 2 * k, y: 2 * k)
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "a h:mm"
        return formatter
    }()
}

// MARK: - The amplifier

enum AmpLayout {
    static let width: CGFloat = 1000, height: CGFloat = 500
    static func center(_ knob: SpeakerKnob) -> CGPoint {
        CGPoint(x: 136 + 182 * CGFloat(knob.rawValue), y: 163)
    }
}

/// Printed once for the 3D receiver. The physical knobs protrude through the panel.
/// Only the changing readouts, buttons and pairing slip are drawn over it at close range.
struct AmpFaceplate: View {
    @ObservedObject var room: RoomHost
    let pairingCode: NSImage?
    var printing = false
    @State private var copied = false

    var body: some View {
        ZStack {
            // Cover the baked controls at close range but leave the 3D dials exposed to mouse events.
            metal.mask {
                Canvas { context, size in
                    var plate = Path(CGRect(origin: .zero, size: size))
                    if !printing {
                        for knob in SpeakerKnob.allCases {
                            let p = AmpLayout.center(knob)
                            plate.addEllipse(in: CGRect(x: p.x - 78, y: p.y - 78, width: 156, height: 156))
                        }
                    }
                    context.fill(plate, with: .color(.white), style: FillStyle(eoFill: true))
                }
            }.allowsHitTesting(false)
            HStack(spacing: 18) {
                Text("Roomtone").italic().font(.system(size: 35, weight: .bold, design: .serif))
                Text("KA–2000").tracking(2).font(.system(size: 14, weight: .heavy, design: .monospaced))
                    .foregroundStyle(KTV.orange)
                Spacer()
                meter
            }
            .frame(width: 890)
            .position(x: 500, y: 49)
            ForEach(SpeakerKnob.allCases) { knob in
                let p = AmpLayout.center(knob)
                if printing {
                    ForEach(0...20, id: \.self) { index in
                        Capsule().fill(index % 5 == 0 ? KTV.orange : Palette.ink.opacity(0.78))
                            .frame(width: 3, height: index % 5 == 0 ? 13 : 6)
                            .offset(y: -69)
                            .rotationEffect(.degrees(Double(index) * 13.5 - 135))
                            .position(p)
                    }
                }
                level(knob).position(x: p.x, y: 269)
            }
            HStack(spacing: 26) {
                pairing.frame(width: 344, height: 142)
                VStack(spacing: 15) {
                    HStack(spacing: 9) {
                        ForEach(VoicePreset.allCases) { preset in
                            let chosen = room.voicePreset == preset
                            Button(preset == .ktv ? "KTV" : preset.title) { room.setVoicePreset(preset) }
                                .buttonStyle(PanelKey(color: chosen ? .yellow : .grey, lit: chosen, lamp: true,
                                                      width: 98, height: 42))
                                .accessibilityAddTraits(chosen ? .isSelected : [])
                                .help(preset.summary)
                        }
                    }
                    HStack(spacing: 12) {
                        Button(room.muted ? tr("解除靜音", "Unmute mic") : tr("麥克風靜音", "Mute mic")) {
                            room.setLevel(.muteOutput, room.muted ? 0 : 1)
                        }
                        .buttonStyle(PanelKey(color: .red, lit: room.muted, lamp: true, width: 164, height: 44))
                        SettingsLink { Text(tr("細調與降噪", "Fine-tune")) }
                            .buttonStyle(PanelKey(color: .white, width: 162, height: 44))
                            .help(tr("迴音、殘響與降噪", "Echo, reverb and mic cleanup"))
                        Button(tr("回到電視  ▶", "Back to TV  ▶")) { LivingRoomModel.shared.go(.tv) }
                            .buttonStyle(PanelKey(color: .green, width: 176, height: 44))
                    }
                    Text(tr("上下拖曳旋鈕、捲動滾輪或按 − / ＋ 調整", "Drag a dial up or down, scroll, or press − / +"))
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.ink.opacity(0.85))
                }
                .font(KTVType.key(17))
            }
            .position(x: 500, y: 397)
        }
        .frame(width: AmpLayout.width, height: AmpLayout.height)
        .foregroundStyle(Palette.ink)
    }

    private var metal: some View {
        LinearGradient(colors: [Color(red: 0.32, green: 0.28, blue: 0.23),
                                Color(red: 0.18, green: 0.17, blue: 0.15),
                                Color(red: 0.105, green: 0.14, blue: 0.135)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                Canvas { context, size in
                    for y in stride(from: 0, to: Int(size.height), by: 2) {
                        context.fill(Path(CGRect(x: 0, y: CGFloat(y), width: size.width, height: 1)),
                                     with: .color(.white.opacity(Double(y % 13) / 180)))
                    }
                }
                Rectangle().fill(KTV.gold.opacity(0.6)).frame(width: 916, height: 2).position(x: 500, y: 308)
                ForEach([20, 980], id: \.self) { x in
                    ForEach([20, 480], id: \.self) { y in
                        Screw().scaleEffect(2.3).position(x: CGFloat(x), y: CGFloat(y))
                    }
                }
            }
            .overlay(Rectangle().strokeBorder(.white.opacity(0.24), lineWidth: 3))
    }

    private func level(_ knob: SpeakerKnob) -> some View {
        let value = room.mixer.level(knob.control)
        let percent = Int(room.mixer[knob.control])
        let change: (Double) -> Void = { delta in
            room.setLevel(knob.control, min(1, max(0, value + delta)))
        }
        return VStack(spacing: 6) {
            Text(knob.label).font(KTVType.key(19))
            HStack(spacing: 6) {
                Button("−") { change(-0.05) }
                    .accessibilityLabel(tr("降低", "Decrease ") + knob.label)
                VFDText(text: "\(percent)", size: 20, color: KTV.orange)
                    .frame(width: 54, height: 33)
                    .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel(knob.label)
                    .accessibilityValue("\(percent)%")
                    .accessibilityAdjustableAction { change($0 == .increment ? 0.05 : -0.05) }
                Button("+") { change(0.05) }
                    .accessibilityLabel(tr("提高", "Increase ") + knob.label)
            }
            .font(.system(size: 23, weight: .bold))
            .buttonStyle(PanelKey(color: .grey, width: 41, height: 33))
        }
    }

    private var meter: some View {
        let live = room.status == .live && !room.muted
        return HStack(spacing: 12) {
            VFDText(text: tr("麥克風", "MIC"), size: 16)
            HStack(spacing: 3) {
                ForEach(0..<18, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(index < 12 ? KTV.vfd : index < 15 ? KTV.yellow : KTV.red)
                        .opacity(live && Double(index) / 18 < room.peak ? 1 : 0.15)
                        .frame(width: 11, height: 14)
                }
            }.accessibilityHidden(true)
            Spacer(minLength: 0)
            VFDText(text: room.muted ? tr("已靜音", "Muted") : room.status.label,
                    size: 16, color: live ? KTV.vfd : KTV.orange)
        }
        .padding(.horizontal, 16)
        .frame(width: 566, height: 44)
        .background(Color(red: 0.02, green: 0.06, blue: 0.05), in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.black, lineWidth: 3))
    }

    @ViewBuilder private var pairing: some View {
        HStack(spacing: 12) {
            if let pairingCode {
                Image(nsImage: pairingCode).interpolation(.none).resizable()
                    .frame(width: 104, height: 104).padding(9).background(.white)
                    .accessibilityLabel(tr("配對 QR Code", "Pairing QR code"))
            }
            switch room.status {
            case .failed(let message):
                VStack {
                    Text(message).lineLimit(3)
                    Button(tr("重試", "Retry")) { room.start() }
                        .buttonStyle(PanelKey(color: .amber, width: 112, height: 40))
                }
            case .connected, .live:
                VStack(spacing: 12) {
                    Text(room.status.label).font(KTVType.key(18))
                    Button(tr("中斷 iPhone 連線", "Disconnect iPhone")) { room.dropPhone() }
                        .font(KTVType.key(16))
                        .buttonStyle(PanelKey(color: .grey, width: 172, height: 44))
                }
            case .waiting, .starting:
                VStack(alignment: .leading, spacing: 7) {
                    Text(tr("連接 iPhone", "Pair iPhone"))
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundStyle(KTV.red)
                    Text(tr("在同一個 Wi-Fi 下，用 Roomtone Mic 掃描。", "On the same Wi-Fi, scan with Roomtone Mic."))
                        .font(.system(size: 15, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                    Button(copied ? tr("已複製 ✓", "Copied ✓") : tr("複製配對碼", "Copy code")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(room.ticket.code, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    }
                    .buttonStyle(.plain).font(.system(size: 16, weight: .heavy))
                    .foregroundStyle(Color(red: 0.04, green: 0.33, blue: 0.31))
                }
            }
        }
        .padding(10)
        .foregroundStyle(.black)
        .background(Color(red: 1, green: 0.95, blue: 0.83), in: RoundedRectangle(cornerRadius: 4))
        .compositingGroup()
        .shadow(color: .black.opacity(0.55), radius: 3, y: 3)
    }
}
