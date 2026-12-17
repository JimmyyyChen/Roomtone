import AppKit
import AVFoundation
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
        Divider()
        LyricsSizeItems(store: lyrics)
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
        let count = room.mics.count > 1 ? "×\(room.mics.count)" : ""
        parts.append(live ? "MIC●" + count : room.status == .live ? tr("靜音", "MUTE") : phoneMissing ? tr("未連線", "OFFLINE") : "MIC○" + count)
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
    case mine, favorites, search, queue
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
    @ObservedObject private var favorites = MusicFavorites.shared
    @AppStorage("songBookFavoriteSource") private var favoriteSource = FavoriteSong.Source.appleMusic

    private var k: CGFloat { min(2.2, max(0.62, size.height / 400)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7 * k) {
            header
            tabs
            VStack(spacing: 0) {
                switch model.bookTab {
                case .mine: mine
                case .favorites: favoritesPage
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
            tab(.favorites, tr("我的最愛", "Favorites"))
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
                OutlinedText(tr("下一首 ▶ ", "Next ▶ ") + (room.songTitle(next) ?? ""), size: 12 * k, color: KTV.cyan)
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
                row(number: index + 1, code: song.number, id: song.id, title: song.title, detail: savedDetail(song)) {
                    // Shows on the row under the pointer, so the list stays calm.
                    Button(tr("移除", "Remove")) { removing = song }
                        .buttonStyle(KTVScreenButton(size: 12 * k))
                        .opacity(hovered == song.id ? 1 : 0)
                        .allowsHitTesting(hovered == song.id)
                        .help(tr("從我的歌曲移除", "Remove from My songs"))
                        .accessibilityLabel(tr("移除「\(song.title)」", "Remove \(song.title)"))
                    savedQueueButton(song)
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
            Text(removing?.video != nil
                 ? tr("影片、歌詞和伴唱版本會永久刪除，不會進垃圾桶，無法復原。", "Its video, lyrics and karaoke versions are deleted for good, not moved to the Trash. This can't be undone.")
                 : tr("伴唱版本會刪除，檔案會留在原本的位置。", "Its karaoke versions are deleted. The file itself stays where it is."))
        }
    }

    /// Songs you like in Apple Music or Spotify. Each one finds its MV on YouTube.
    private var favoritesPage: some View {
        let apple = favoriteSource == .appleMusic
        let songs = apple ? favorites.apple : favorites.spotify
        let status = apple ? favorites.appleStatus : favorites.spotifyStatus
        let connected = apple ? favorites.appleConnected : favorites.spotifyLinked
        return VStack(spacing: 5 * k) {
            HStack(spacing: 6 * k) {
                Button("Apple Music · \(favorites.apple.count)") { favoriteSource = .appleMusic }
                    .buttonStyle(KTVScreenButton(lit: apple, size: 12 * k))
                Button("Spotify · \(favorites.spotify.count)") { favoriteSource = .spotify }
                    .buttonStyle(KTVScreenButton(lit: !apple, size: 12 * k))
                Spacer(minLength: 0)
                if status == .loading {
                    OutlinedText(tr("更新中…", "Updating…"), size: 11 * k, color: KTV.cyan)
                }
                if connected {
                    Button(tr("重新整理", "Refresh")) { apple ? favorites.refreshApple() : favorites.refreshSpotify() }
                        .buttonStyle(KTVScreenButton(size: 11 * k))
                        .disabled(status == .loading)
                    Button(tr("中斷連接", "Disconnect")) { apple ? favorites.disconnectApple() : favorites.disconnectSpotify() }
                        .buttonStyle(KTVScreenButton(size: 11 * k))
                }
            }
            list {
                if case .failed(let problem) = status { message("⚠︎ " + problem) }
                if !connected {
                    if apple { appleMusicSetup } else { spotifySetup }
                } else if songs.isEmpty, status == .loading {
                    message(tr("載入中…", "Loading…"))
                }
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    row(number: index + 1, id: song.id, title: song.title, detail: song.artist) {
                        Button(tr("找 MV", "Find MV")) { findMV(song) }
                            .buttonStyle(KTVScreenButton(lit: true, size: 12 * k))
                    }
                }
            }
        }
    }

    private var appleMusicSetup: some View {
        VStack(alignment: .leading, spacing: 6 * k) {
            message(tr("讀取這台 Mac「音樂」App 裡你喜好（☆）和常聽的歌。要包含在 iPhone 上加的喜好，兩邊都要開「同步資料庫」。",
                       "Reads the songs you favorited (☆) and play most in the Music app on this Mac. To include favorites from your iPhone, turn on Sync Library on both."))
            Button(tr("連接 Apple Music", "Connect Apple Music")) { favorites.refreshApple() }
                .buttonStyle(KTVScreenButton(lit: true, size: 13 * k))
                .disabled(favorites.appleStatus == .loading)
                .padding(.horizontal, 10 * k)
        }
    }

    private var spotifySetup: some View {
        VStack(alignment: .leading, spacing: 6 * k) {
            message(tr("Spotify 要你自己建一個免費的 App（帳號需要 Premium）：\n1. 打開 Spotify 開發者後台，按 Create app。\n2. Redirect URI 加三個：\(SpotifyAuth.redirectURI)、\(SpotifyAuth.phoneRedirectURI)、\(SpotifyAuth.webRedirectURI)，API 勾 Web API。\n3. 把 Client ID 貼在下面，按「連接 Spotify」。\n4. 朋友要用自己的 Spotify：在 App 的 User Management 加入他們的 email（含你最多 5 人）。",
                       "Spotify needs a free app of your own (the account needs Premium):\n1. Open the Spotify developer dashboard and click Create app.\n2. Add three Redirect URIs: \(SpotifyAuth.redirectURI), \(SpotifyAuth.phoneRedirectURI) and \(SpotifyAuth.webRedirectURI), and tick Web API.\n3. Paste its Client ID below and click Connect Spotify.\n4. For friends to use their own Spotify, add their emails under User Management (5 people at most, you included)."))
            HStack(spacing: 6 * k) {
                Link(destination: URL(string: "https://developer.spotify.com/dashboard")!) {
                    Text(tr("開發者後台 ↗", "Dashboard ↗"))
                }
                .buttonStyle(KTVScreenButton(size: 12 * k))
                Button(tr("複製 Redirect URI", "Copy Redirect URIs")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString([SpotifyAuth.redirectURI, SpotifyAuth.phoneRedirectURI, SpotifyAuth.webRedirectURI].joined(separator: "\n"), forType: .string)
                }
                .buttonStyle(KTVScreenButton(size: 12 * k))
            }
            .padding(.horizontal, 10 * k)
            HStack(spacing: 6 * k) {
                TextField("", text: $favorites.spotifyClientID, prompt: Text("Client ID").foregroundStyle(.white.opacity(0.65)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13 * k, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .onSubmit { favorites.connectSpotify() }
                    .padding(.horizontal, 8 * k)
                    .padding(.vertical, 5 * k)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4 * k))
                    .overlay(RoundedRectangle(cornerRadius: 4 * k).strokeBorder(KTV.yellow, lineWidth: 1.5))
                Button(tr("連接 Spotify", "Connect Spotify")) { favorites.connectSpotify() }
                    .buttonStyle(KTVScreenButton(lit: true, size: 13 * k))
                    .disabled(favorites.spotifyClientID.trimmingCharacters(in: .whitespaces).isEmpty || favorites.spotifyStatus == .loading)
            }
            .padding(.horizontal, 10 * k)
            if favorites.spotifyStatus == .loading {
                message(tr("請在瀏覽器裡登入 Spotify 並按「同意」。", "Sign in to Spotify in your browser and click Agree."))
            }
        }
    }

    /// Searches YouTube for a favorite's MV, on the search page.
    private func findMV(_ song: FavoriteSong) {
        query = song.searchText
        model.bookTab = .search
        if search.hasKey { search.search(query) }
    }

    private var searchPage: some View {
        let pasted = YouTubeVideo(link: query)
        let saved = pasted == nil ? library.matches(query) : []
        return VStack(spacing: 5 * k) {
            HStack(spacing: 6 * k) {
                TextField("", text: $query, prompt: Text(tr("歌名、歌手、歌號，或貼上 YouTube 連結", "Song, artist, song number, or YouTube link")).foregroundStyle(.white.opacity(0.65)))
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
                        row(number: index + 1, code: song.number, id: song.id, title: song.title, detail: tr("我的歌曲 · ", "My songs · ") + savedDetail(song)) {
                            savedQueueButton(song)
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
            Button(tr("插播", "Next")) { room.addSongNext(KaraokeTrack(video: video)) }
                .buttonStyle(KTVScreenButton(size: 12 * k))
                .help(tr("排在下一首播放", "Play it right after the current song"))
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
                row(number: 0, id: "now", title: room.songTitle(current) ?? "", detail: tr("正在播放 ▶", "Playing ▶")) {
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
                row(number: index + 1, id: entry.id.uuidString, title: room.songTitle(entry) ?? "", detail: queueDetail(entry)) {
                    if index == 0, room.songs.current == nil {
                        Button(tr("開始", "Play")) { room.advanceSong(expected: entry.id) }
                            .buttonStyle(KTVScreenButton(lit: true, size: 12 * k))
                    }
                    if index > 0 {
                        Button(tr("插播", "Next")) { room.moveSongToFront(entry.id) }
                            .buttonStyle(KTVScreenButton(size: 12 * k))
                            .help(tr("移到下一首", "Move it to play next"))
                    }
                    Button(tr("刪除", "Remove")) { removeFromQueue(entry) }
                        .buttonStyle(KTVScreenButton(size: 12 * k))
                }
            }
        }
    }

    /// Takes a song out of the queue. If it was still downloading only for this spot, the download stops too.
    private func removeFromQueue(_ entry: KaraokeQueue.Entry) {
        room.removeSong(entry.id)
        guard let video = entry.video, library.song(for: entry) == nil, downloader.download(for: video) != nil else { return }
        let stillWanted = room.songs.upcoming.contains { $0.video == video } || room.songs.current?.video == video
        if !stillWanted { downloader.cancel(video) }
    }

    // MARK: Rows

    private func list<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) { content() }
        }
        .scrollIndicators(.automatic)
    }

    private func row<Buttons: View>(number: Int, code: String? = nil, id: String, title: String, detail: String,
                                    @ViewBuilder buttons: () -> Buttons) -> some View {
        let lit = hovered == id
        return HStack(spacing: 8 * k) {
            Text(code ?? (number == 0 ? tr("現正", "NOW") : String(format: "%03d", number)))
                .font(.system(size: 11 * k, weight: .heavy, design: .monospaced))
                .foregroundStyle(KTV.yellow)
                .frame(width: (code == nil ? 34 : 42) * k, alignment: .leading)
                .help(code == nil ? "" : tr("歌號", "Song number"))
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

    @ViewBuilder private func savedQueueButton(_ song: SavedSong) -> some View {
        if let video = song.video {
            queueButton(video)
        } else {
            let id = song.phoneID
            let queued = room.songs.current?.savedID == id || room.songs.upcoming.contains { $0.savedID == id }
            Button(queued ? tr("已點 ✓", "Queued ✓") : tr("加入待播", "Add to queue")) {
                room.addSavedSong(id, next: false)
            }
            .buttonStyle(KTVScreenButton(size: 12 * k))
            .disabled(queued)
        }
    }

    private func savedDetail(_ song: SavedSong) -> String {
        if BackingTracks.isBacking(song) { return tr("伴奏版", "Backing track") }
        guard let audio = song.preparedAudio else { return tr("原唱", "With vocals") }
        if remover.isReady(.demucs, for: audio) || remover.isReady(.roformer, for: audio) { return tr("伴唱 ✓", "Karaoke ready ✓") }
        if let running = remover.running, running.source == audio { return tr("伴唱製作中 \(Int(remover.progress * 100))%", "Preparing karaoke \(Int(remover.progress * 100))%") }
        return tr("原唱", "With vocals")
    }

    private func queueDetail(_ entry: KaraokeQueue.Entry) -> String {
        if let song = library.song(for: entry) { return tr("可唱 · ", "Ready · ") + savedDetail(song) }
        guard let video = entry.video else { return tr("找不到檔案", "File unavailable") }
        guard let item = downloader.download(for: video) else { return tr("等待下載", "Waiting to download") }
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

    private var k: CGFloat { Self.scale(for: size) }

    /// How big the screen's marks are drawn for a TV screen of this size.
    static func scale(for size: CGSize) -> CGFloat { min(2.2, max(0.6, size.height / 400)) }
    /// About how tall the 下一首 ticker is at scale `k`, so things on the screen can sit above it.
    static func tickerHeight(_ k: CGFloat) -> CGFloat { 22 * k }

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
                if let nextTitle {
                    HStack(spacing: 8 * k) {
                        Text(tr("下一首", "UP NEXT")).font(KTVType.key(11 * k)).foregroundStyle(KTV.vfd)
                        Text(nextTitle).font(KTVType.key(12 * k)).foregroundStyle(Palette.ink)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9 * k).padding(.vertical, 3 * k)
                    .background(KTV.navy.opacity(0.92), in: RoundedRectangle(cornerRadius: 4 * k))
                    .overlay(RoundedRectangle(cornerRadius: 4 * k).strokeBorder(KTV.gold.opacity(0.55)))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(5 * k)
                    // Leave the embedded YouTube player's own seek bar exposed.
                    .offset(y: saved ? 0 : -28 * k)
                }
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

/// One room code, with a white margin for phone cameras.
struct PairingBadge: View {
    @ObservedObject var room: RoomHost
    var side: CGFloat = 108
    var embedded = false
    var compact = false

    var body: some View {
        if let code = room.pairingCode {
            let linked = room.status == .live || room.status == .connected
            let hasWeb = room.webRemoteURL != nil
            VStack(spacing: 5) {
                Image(nsImage: code).interpolation(.none).resizable()
                    .frame(width: side, height: side)
                    .padding(10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel(tr("包廂 QR Code", "Room QR code"))
                if hasWeb {
                    Label(compact ? tr("相機 · 遙控", "Camera · Remote") : tr("相機 · 網頁遙控", "Camera · Web remote"),
                          systemImage: "camera.fill")
                        .foregroundStyle(KTV.cyan)
                        .padding(.horizontal, 8)
                }
                Label(compact ? tr("App · 配對", "App · Pair mic") : tr("Roomtone Mic · 麥克風", "Roomtone Mic · Microphone"),
                      systemImage: "mic.fill")
                    .foregroundStyle(KTV.yellow)
                    .padding(.horizontal, 8)
                if linked, embedded {
                    Label(tr("iPhone 已連線", "iPhone linked"), systemImage: "checkmark.circle")
                        .foregroundStyle(KTV.vfd)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.bottom, embedded ? 0 : 9)
            .background(embedded ? .clear : KTV.navy.opacity(0.96), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(KTV.gold.opacity(embedded ? 0 : 0.75)))
            .help(hasWeb ? tr("同一個 Wi-Fi 下，用手機相機掃描開啟網頁遙控，或用 Roomtone Mic 掃描配對麥克風。",
                              "On the same Wi-Fi, scan with your camera for the web remote or with Roomtone Mic to pair the mic.")
                         : tr("連上相同的 Wi-Fi，再用 Roomtone Mic 掃描。", "Join the same Wi-Fi and scan with Roomtone Mic."))
            .contextMenu {
                if let url = room.webRemoteURL {
                    Button(tr("拷貝網頁遙控網址", "Copy web remote link")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    }
                }
            }
        }
    }
}

/// The TV with no song: the song machine's 公播 screen, like a KTV room waiting for its first song.
/// A saved MV plays without sound, 熱門點播 lists the most-sung songs with their 歌號, a 歌號 box takes
/// five digits from the keyboard, and a 跑馬燈 scrolls the house rules along the bottom.
struct KTVStandby: View {
    let size: CGSize
    let queued: Int
    @ObservedObject var library: SongLibrary
    let play: (SavedSong) -> Void
    let openBook: () -> Void

    @StateObject private var reel = PublicPlay()
    @StateObject private var pad = SongNumberPad()

    private var k: CGFloat { min(2.2, max(0.6, size.height / 400)) }

    var body: some View {
        ZStack {
            background
            TimelineView(.periodic(from: .now, by: 0.6)) { timeline in
                let blink = Int(timeline.date.timeIntervalSinceReferenceDate / 0.6) % 2 == 0
                VStack(spacing: 0) {
                    HStack(alignment: .top) {
                        publicTag
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4 * k) {
                            osd(Self.clock.string(from: timeline.date), 18, KTV.osdGreen)
                            osd(tr("已點 \(queued) 首", "QUEUE \(queued)"), 13, KTV.osdYellow)
                        }
                    }
                    .padding(.horizontal, 18 * k).padding(.top, 14 * k)
                    Spacer(minLength: 0)
                    HStack(alignment: .bottom, spacing: 14 * k) {
                        VStack(alignment: .leading, spacing: 9 * k) {
                            if let song = reel.current { nowShowing(song) }
                            numberBox(blink: blink)
                            bookButton(blink: blink)
                        }
                        Spacer(minLength: 0)
                        chart
                    }
                    .padding(.horizontal, 18 * k).padding(.bottom, 10 * k)
                    Marquee(text: Self.rules(), k: k)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .onAppear {
            reel.start(library.songs.filter(\.hasPicture).shuffled())
            pad.submit = { number in
                guard let song = library.song(number: number) else { return false }
                play(song)
                return true
            }
            pad.listen()
        }
        .onDisappear {
            reel.stop()
            pad.stop()
        }
        .onChange(of: library.songs.filter(\.hasPicture).map(\.id)) {
            reel.start(library.songs.filter(\.hasPicture).shuffled())
        }
    }

    @ViewBuilder
    private var background: some View {
        // The blue AV screen shows while there's no MV, and between clips.
        LinearGradient(colors: [Color(red: 0.06, green: 0.18, blue: 0.74), Color(red: 0.03, green: 0.11, blue: 0.6)],
                       startPoint: .top, endPoint: .bottom)
        PlayerLayerView(player: reel.player)
            .opacity(reel.current == nil ? 0 : 1)
            .animation(.easeInOut(duration: 0.5), value: reel.current?.id)
        // Darker at the top and bottom, so the letters read over any MV.
        LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0), .init(color: .clear, location: 0.25),
                               .init(color: .clear, location: 0.5), .init(color: .black.opacity(0.7), location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }

    private var publicTag: some View {
        HStack(spacing: 6 * k) {
            Text(tr("公播", "PUBLIC"))
                .font(.system(size: 15 * k, weight: .heavy))
                .foregroundStyle(.white)
                .padding(.horizontal, 7 * k).padding(.vertical, 2 * k)
                .background(Color(red: 0.85, green: 0.1, blue: 0.1))
            osd(tr("歡迎光臨", "WELCOME"), 15, .white)
        }
    }

    private func nowShowing(_ song: SavedSong) -> some View {
        HStack(spacing: 7 * k) {
            Text("♪").foregroundStyle(KTV.osdYellow)
            Text(song.title).foregroundStyle(.white).lineLimit(1)
            Text(tr("歌號 ", "NO. ") + song.number).foregroundStyle(KTV.osdGreen)
        }
        .font(.system(size: 12 * k, weight: .heavy))
        .shadow(color: .black, radius: 0, x: 1.5 * k, y: 1.5 * k)
        .frame(maxWidth: size.width * 0.55, alignment: .leading)
        .transition(.opacity)
    }

    /// Five boxes, like the 伴唱機's 歌號 entry. Digits come from the keyboard.
    private func numberBox(blink: Bool) -> some View {
        let digits = Array(pad.typed)
        return VStack(alignment: .leading, spacing: 5 * k) {
            osd(pad.miss ? tr("查無此歌號", "NO SUCH SONG") : tr("請輸入歌號", "ENTER SONG NO."), 14,
                pad.miss ? Color(red: 1, green: 0.35, blue: 0.3) : KTV.osdYellow)
            HStack(spacing: 5 * k) {
                ForEach(0..<5, id: \.self) { index in
                    Text(index < digits.count ? String(digits[index]) : index == digits.count && blink ? "_" : " ")
                        .font(.system(size: 24 * k, weight: .heavy, design: .monospaced))
                        .foregroundStyle(.white)
                        .frame(width: 25 * k, height: 34 * k)
                        .background(.black.opacity(0.6))
                        .overlay(Rectangle().strokeBorder(.white.opacity(0.85), lineWidth: 1.5 * k))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("歌號 \(pad.typed)", "Song number \(pad.typed)"))
    }

    private func bookButton(blink: Bool) -> some View {
        Button(action: openBook) {
            HStack(spacing: 7 * k) {
                Text("▶").opacity(blink ? 1 : 0)
                Text(tr("點歌本  SONG BOOK", "SONG BOOK  點歌本"))
            }
            .font(.system(size: 14 * k, weight: .heavy, design: .monospaced))
            .foregroundStyle(.white)
            .shadow(color: .black, radius: 0, x: 2 * k, y: 2 * k)
            .padding(.horizontal, 12 * k).padding(.vertical, 6 * k)
            .background(.black.opacity(0.35))
            .overlay(Rectangle().strokeBorder(.white, lineWidth: 2 * k))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 熱門點播: the five most-sung songs, with their 歌號.
    @ViewBuilder
    private var chart: some View {
        let songs = library.top(5)
        if !songs.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(tr("熱門點播 TOP 5", "TOP 5 SONGS"))
                    .font(.system(size: 13 * k, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8 * k).padding(.vertical, 4 * k)
                    .background(Color(red: 0.85, green: 0.1, blue: 0.1))
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    HStack(spacing: 6 * k) {
                        Text("\(index + 1)").foregroundStyle(KTV.osdYellow).frame(width: 11 * k)
                        Text(song.number).foregroundStyle(KTV.osdGreen)
                        Text(song.title).foregroundStyle(.white).lineLimit(1)
                    }
                    .font(.system(size: 11 * k, weight: .heavy, design: .monospaced))
                    .padding(.horizontal, 8 * k).padding(.vertical, 3.5 * k)
                    .background(index.isMultiple(of: 2) ? Color.white.opacity(0.06) : .clear)
                }
            }
            .frame(width: size.width * 0.38)
            .background(.black.opacity(0.62))
            .overlay(Rectangle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
        }
    }

    private func osd(_ text: String, _ points: CGFloat, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: points * k, weight: .heavy, design: .monospaced))
            .tracking(1.5 * k)
            .foregroundStyle(color)
            .shadow(color: .black, radius: 0, x: 2 * k, y: 2 * k)
    }

    /// The 跑馬燈: real KTV house rules, and a few for a home.
    static func rules() -> String {
        [tr("文明娛樂 拒絕黃賭毒", "Clean fun only: say no to vice"),
         tr("點歌請輸入歌號，或按 SONGS 開點歌本", "Type a song number, or press SONGS for the song book"),
         tr("喝酒不開車 開車不喝酒", "If you drink, don't drive"),
         tr("珍愛生命 拒絕霸麥", "Love life. Share the mic."),
         tr("高音請量力而為", "High notes at your own risk"),
         tr("麥克風請勿甩動", "Please don't swing the mic"),
         tr("鄰居已睡 音量請適中", "The neighbors are asleep. Mind the volume."),
         tr("走音不可恥 不唱才可惜", "Off key is fine. Not singing is the crime."),
         tr("唱完請把麥克風交給下一位", "Pass the mic when your song ends"),
         tr("需要服務請找媽媽", "Need service? Ask Mom.")]
            .joined(separator: "　　★　　")
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "a h:mm"
        return formatter
    }()
}

/// A line of text that scrolls right to left, forever, like a KTV screen's 跑馬燈.
private struct Marquee: View {
    let text: String
    let k: CGFloat
    @State private var width: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
                let speed = 55 * k
                let loop = max(1, width + proxy.size.width)
                let moved = CGFloat(timeline.date.timeIntervalSinceReferenceDate) * speed
                line
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
                    .offset(x: proxy.size.width - moved.truncatingRemainder(dividingBy: loop))
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(height: 24 * k)
        .clipped()
        .background(.black.opacity(0.78))
        .overlay(alignment: .top) { Rectangle().fill(KTV.osdYellow.opacity(0.7)).frame(height: max(1, 1.5 * k)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    private var line: some View {
        Text(text)
            .font(.system(size: 14 * k, weight: .heavy))
            .foregroundStyle(KTV.osdYellow)
            .shadow(color: .black, radius: 0, x: 1.5 * k, y: 1.5 * k)
            .lineLimit(1)
    }
}

/// 公播: plays a bit of each saved MV with no sound, one after another, while the TV waits for a song.
@MainActor
final class PublicPlay: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var current: SavedSong?
    private var songs: [SavedSong] = []
    private var task: Task<Void, Never>?

    init() {
        player.isMuted = true
        player.automaticallyWaitsToMinimizeStalling = false
    }

    func start(_ list: [SavedSong]) {
        guard list.map(\.id).sorted() != songs.map(\.id).sorted() || task == nil else { return }
        stop()
        songs = list
        guard !list.isEmpty else { return }
        task = Task { [weak self] in
            var index = 0
            while !Task.isCancelled {
                guard let self else { return }
                let song = self.songs[index % self.songs.count]
                index += 1
                let asset = AVURLAsset(url: song.file)
                let seconds = (try? await asset.load(.duration).seconds) ?? 0
                guard !Task.isCancelled else { return }
                guard seconds.isFinite, seconds > 5 else {
                    if self.songs.count == 1 { return }
                    try? await Task.sleep(for: .seconds(1))
                    continue
                }
                // Start near the chorus, the way a 公播 reel cuts in.
                let start = seconds > 60 ? seconds * 0.3 : 0
                let item = AVPlayerItem(asset: asset)
                self.player.replaceCurrentItem(with: item)
                await self.player.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                                       toleranceBefore: .zero, toleranceAfter: .positiveInfinity)
                guard !Task.isCancelled else { return }
                self.player.play()
                self.current = song
                try? await Task.sleep(for: .seconds(min(22, max(5, seconds - start - 1))))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        current = nil
        songs = []
    }
}

/// The 歌號 keys: digits typed on the Mac's keyboard while the TV waits. Five digits play that song.
@MainActor
final class SongNumberPad: ObservableObject {
    @Published private(set) var typed = ""
    @Published private(set) var miss = false
    /// Plays the song with this number. Returns false if there's none.
    var submit: ((String) -> Bool)?
    private var monitor: Any?
    private var forget: Task<Void, Never>?

    func listen() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) == true ? nil : event }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        forget?.cancel()
        typed = ""
        miss = false
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              !(event.window?.firstResponder is NSText) else { return false }
        if let key = event.charactersIgnoringModifiers, key.count == 1, let digit = key.first,
           digit.isASCII, digit.isNumber {
            miss = false
            if typed.count >= 5 { typed = "" }
            typed.append(digit)
            if typed.count == 5 { finish() } else { forgetLater() }
            return true
        }
        guard !typed.isEmpty else { return false }
        switch event.keyCode {
        case 51, 117: typed.removeLast(); return true   // delete
        case 53: typed = ""; return true                // escape
        default: return false
        }
    }

    private func finish() {
        let number = typed
        if submit?(number) == true {
            typed = ""
        } else {
            miss = true
            forget?.cancel()
            forget = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.6))
                guard !Task.isCancelled else { return }
                self?.typed = ""
                self?.miss = false
            }
        }
    }

    /// Half-typed numbers clear after a while, like the real machine.
    private func forgetLater() {
        forget?.cancel()
        forget = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.typed = ""
        }
    }
}

/// An AVPlayer's picture, filling its frame.
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }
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
        let many = room.mics.count > 1
        return HStack(spacing: 12) {
            if many {
                // One short meter per mic, numbered like the phones say.
                ForEach(room.mics) { mic in
                    HStack(spacing: 5) {
                        VFDText(text: "\(mic.number)", size: 15, color: mic.live ? KTV.vfd : KTV.orange)
                        bars(room.mics.count > 2 ? 5 : 10, level: live ? mic.peak : 0)
                    }
                }
            } else {
                VFDText(text: tr("麥克風", "MIC"), size: 16)
                bars(18, level: live ? room.peak : 0)
            }
            Spacer(minLength: 0)
            VFDText(text: room.muted ? tr("已靜音", "Muted") : many ? tr("\(room.mics.count) 支麥克風", "\(room.mics.count) MICS") : room.status.label,
                    size: 16, color: live ? KTV.vfd : KTV.orange)
        }
        .padding(.horizontal, 16)
        .frame(width: 566, height: 44)
        .background(Color(red: 0.02, green: 0.06, blue: 0.05), in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.black, lineWidth: 3))
    }

    private func bars(_ count: Int, level: Double) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<count, id: \.self) { index in
                let place = Double(index) / Double(count)
                RoundedRectangle(cornerRadius: 1)
                    .fill(place < 0.67 ? KTV.vfd : place < 0.84 ? KTV.yellow : KTV.red)
                    .opacity(place < level ? 1 : 0.15)
                    .frame(width: 11, height: 14)
            }
        }.accessibilityHidden(true)
    }

    @ViewBuilder private var pairing: some View {
        HStack(spacing: 12) {
            if let pairingCode {
                Image(nsImage: pairingCode).interpolation(.none).resizable()
                    .frame(width: 104, height: 104).padding(9).background(.white)
                    .accessibilityLabel(tr("包廂 QR Code", "Room QR code"))
            }
            switch room.status {
            case .failed(let message):
                VStack {
                    Text(message).lineLimit(3)
                    Button(tr("重試", "Retry")) { room.start() }
                        .buttonStyle(PanelKey(color: .amber, width: 112, height: 40))
                }
            case .connected, .live:
                VStack(spacing: 10) {
                    Text(room.mics.count > 1 ? tr("\(room.mics.count) 支麥克風已連線", "\(room.mics.count) mics connected") : room.status.label)
                        .font(KTVType.key(18))
                    Text(room.mics.count < RoomWelcome.maxMics
                         ? tr("再用 Roomtone Mic 掃一次，就能多一支", "Scan again with Roomtone Mic to add one")
                         : tr("麥克風已滿", "All mics are in use"))
                        .font(KTVType.key(13))
                    Button(tr("說明書", "Manual")) { LivingRoomModel.shared.manualOpen = true }
                        .font(KTVType.key(14))
                        .buttonStyle(PanelKey(color: .grey, width: 120, height: 34))
                    if room.mics.count > 1 {
                        HStack(spacing: 6) {
                            ForEach(room.mics) { mic in
                                Button(tr("中斷 \(mic.number)", "Drop \(mic.number)")) { room.dropPhone(mic.number) }
                                    .font(KTVType.key(14))
                                    .buttonStyle(PanelKey(color: .grey, width: 74, height: 36))
                                    .accessibilityLabel(tr("中斷麥克風 \(mic.number)", "Disconnect mic \(mic.number)"))
                            }
                        }
                    } else {
                        Button(tr("中斷連線", "Disconnect")) { room.dropPhone() }
                            .font(KTVType.key(16))
                            .buttonStyle(PanelKey(color: .grey, width: 172, height: 44))
                    }
                }
            case .waiting, .starting:
                VStack(alignment: .leading, spacing: 7) {
                    Text(tr("連接麥克風", "Pair a mic"))
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundStyle(KTV.red)
                    if room.webRemoteURL != nil {
                        Text(tr("Roomtone Mic 掃描配對\n相機掃描開啟網頁遙控", "Roomtone Mic · Pair mic\nCamera · Web remote"))
                            .font(.system(size: 14, weight: .medium))
                    } else {
                        Text(tr("在同一個 Wi-Fi 下，用 Roomtone Mic 掃描。", "On the same Wi-Fi, scan with Roomtone Mic."))
                            .font(.system(size: 15, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                    }
                    Button(copied ? tr("已複製 ✓", "Copied ✓") : tr("複製配對碼", "Copy code")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(room.ticket.code, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    }
                    .buttonStyle(.plain).font(.system(size: 16, weight: .heavy))
                    .foregroundStyle(Color(red: 0.04, green: 0.33, blue: 0.31))
                    Button(tr("📖 說明書：怎麼連上", "📖 Manual: how to connect")) { LivingRoomModel.shared.manualOpen = true }
                        .buttonStyle(.plain).font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(KTV.red)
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
