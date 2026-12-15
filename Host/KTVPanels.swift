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
    static let pink = Color(red: 0.88, green: 0.56, blue: 0.68)
    static let blue = Color(red: 0.17, green: 0.27, blue: 0.55)
    static let deepBlue = Color(red: 0.06, green: 0.09, blue: 0.26)
    static let navy = Color(red: 0.03, green: 0.04, blue: 0.12)
    static let gold = Color(red: 0.82, green: 0.72, blue: 0.46)
    /// The blue-green glow of a vacuum fluorescent display.
    static let vfd = Color(red: 0.52, green: 0.9, blue: 0.78)

    static func voiceName(_ sound: VoicePreset) -> String {
        switch sound {
        case .ktv: "KTV"
        case .studio: "錄音室"
        case .concert: "演唱會"
        case .shower: "浴室"
        case .church: "教堂"
        }
    }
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
        let font = Font.system(size: size, weight: .heavy)
        let edge = max(1, size / 15)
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
            .font(.system(size: size, weight: .heavy))
            .foregroundStyle(lit ? KTV.red : .white)
            .shadow(color: lit ? .clear : .black, radius: 0, x: 1, y: 1)
            .lineLimit(1)
            .padding(.horizontal, size * 0.8)
            .padding(.vertical, size * 0.35)
            .ktvBox(corner: size * 0.45,
                    top: lit ? Color(red: 0.95, green: 0.88, blue: 0.62) : Color(red: 0.25, green: 0.37, blue: 0.66),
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

/// A chunky, glossy plastic key on the KTV button panel, with a Chinese name and a small English one.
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

/// The two-line label on a panel key.
struct KeyLabel: View {
    let zh: String
    let en: String

    init(_ zh: String, _ en: String) {
        self.zh = zh
        self.en = en
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(zh).font(.system(size: 13, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.7)
            Text(en).font(.system(size: 7, weight: .bold, design: .rounded)).tracking(0.5).opacity(0.75).lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(zh + " " + en)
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
                    silver("點歌機", size: 10, weight: .heavy)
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
                    .help("Song book (⌘F)")
                    key("已點", "QUEUE", .amber, lit: model.bookOpen && model.bookTab == .queue) {
                        if model.bookOpen && model.bookTab == .queue { model.bookOpen = false } else { model.openBook(.queue) }
                    }
                    key("切歌", "SKIP", .red) { next?() }
                        .disabled(next == nil)
                    key("重唱", "REPLAY", .blue) { deck.seek(to: 0) }
                        .disabled(!saved)
                    key(saved && !deck.isPlaying ? "播放" : "暫停", "PAUSE", .yellow) { deck.toggle() }
                        .disabled(!saved)
                    key(instrumental ? "伴唱" : "原唱", "VOCAL", .green, lit: instrumental, lamp: true) { toggleVocals() }
                        .disabled(!saved || deck.sourceURL == nil)
                        .contextMenu {
                            if let source = deck.sourceURL {
                                Toggle("Best Quality (RoFormer, Slower)", isOn: Binding(
                                    get: { LocalTrackDeck.wantsBest(for: source) },
                                    set: { deck.chooseVersion($0 ? .roformer : .demucs) }))
                            }
                        }
                }
                HStack(spacing: 5) {
                    level("音樂", "MUSIC", .music)
                    level("麥克", "MIC", .mic)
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
                    key("擴大機", "AMP", .grey) {
                        model.bookOpen = false
                        model.go(.speaker)
                    }
                    .help("Microphone, levels and pairing")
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
            key(zh + "▼", en + " −", .white) { nudge(control, -0.05, zh) }
            key(zh + "▲", en + " +", .white) { nudge(control, 0.05, zh) }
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
            Picker("Language", selection: Binding(get: { lyrics.selected }, set: { lyrics.choose($0) })) {
                ForEach(lyrics.tracks) { track in
                    Text(track.name).tag(Optional(track.id))
                }
            }
            .pickerStyle(.inline)
        }
        if lyrics.shown, lyrics.current != nil {
            Button("Show Lyrics Earlier (0.5 s)") { lyrics.nudge(-0.5) }
            Button("Show Lyrics Later (0.5 s)") { lyrics.nudge(0.5) }
            if lyrics.offset != 0 {
                Button("Reset Timing (\(String(format: "%+.1f", lyrics.offset)) s)") { lyrics.resetTiming() }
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
                    VFDText(text: "♪ " + (tv.title ?? "Roomtone KTV  請點歌"), size: 12)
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
            parts.append("STANDBY")
        case .youtube:
            parts.append("YOUTUBE " + (isPlaying ? "▶" : "■"))
        case .saved:
            parts.append(deck.timeLabel(deck.position) + "/" + deck.timeLabel(deck.duration) + (deck.isPlaying ? " ▶" : " ❚❚"))
            parts.append(instrumental ? "伴唱" : "原唱")
            if deck.semitones != 0 { parts.append(String(format: "KEY%+d", deck.semitones)) }
        }
        let live = room.status == .live && !room.muted
        parts.append(live ? "MIC●" : room.status == .live ? "MUTE" : phoneMissing ? "NO PHONE" : "MIC○")
        return parts.joined(separator: "  ")
    }

    private var noteLine: String {
        if noteIsProblem { return note }
        if let error = deck.versionError { return error }
        if let running = remover.running, running.source == deck.sourceURL {
            return "伴唱製作中 \(Int(remover.progress * 100))%"
        }
        if let nextTitle { return "下一首 ▶ " + nextTitle }
        return "已點 \(room.songs.upcoming.count) 首"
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
            .ktvBox(corner: 6 * k, top: Color(red: 0.07, green: 0.12, blue: 0.32), bottom: KTV.navy)
            footer
        }
        .padding(10 * k)
        .frame(width: size.width, height: size.height)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.13, green: 0.1, blue: 0.3), KTV.deepBlue, KTV.navy],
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
            OutlinedText("★ 點歌", size: 24 * k)
            OutlinedText("SONG BOOK", size: 11 * k, color: KTV.cyan)
            Spacer(minLength: 0)
            OutlinedText("Roomtone KTV", size: 12 * k, color: .white)
            Button("返回") { model.bookOpen = false }
                .buttonStyle(KTVScreenButton(size: 11 * k))
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close the song book")
        }
    }

    private var tabs: some View {
        HStack(spacing: 6 * k) {
            tab(.mine, "我的歌曲 \(library.songs.count)")
            tab(.search, "YouTube 搜尋")
            tab(.queue, "已點歌曲 \(room.songs.upcoming.count)")
            Spacer(minLength: 0)
            if model.bookTab == .mine {
                Button("＋ 加入檔案") { actions.addFile() }
                    .buttonStyle(KTVScreenButton(size: 10 * k))
                    .help("Add a song or video file from this Mac")
            }
        }
    }

    private func tab(_ item: SongBookTab, _ title: String) -> some View {
        Button(title) { model.bookTab = item }
            .buttonStyle(KTVScreenButton(lit: model.bookTab == item, size: 13 * k))
    }

    private var footer: some View {
        HStack(spacing: 14 * k) {
            OutlinedText("插播 = 馬上唱", size: 10 * k, color: .white)
            OutlinedText("點播 = 加入已點", size: 10 * k, color: .white)
            Spacer(minLength: 0)
            if let next = room.songs.upcoming.first {
                OutlinedText("下一首 ▶ " + next.track.name, size: 10 * k, color: KTV.cyan)
                    .frame(maxWidth: size.width * 0.45, alignment: .trailing)
            }
        }
    }

    // MARK: Pages

    private var mine: some View {
        list {
            if library.songs.isEmpty {
                message("還沒有歌。用 YouTube 搜尋，或加入檔案。")
            }
            ForEach(Array(library.songs.enumerated()), id: \.element.id) { index, song in
                row(number: index + 1, id: song.id, title: song.title, detail: savedDetail(song)) {
                    if let video = song.video, !isQueued(video) {
                        Button("點播") { actions.add(video) }
                            .buttonStyle(KTVScreenButton(size: 10 * k))
                    }
                    Button("插播") { actions.playSaved(song) }
                        .buttonStyle(KTVScreenButton(lit: true, size: 10 * k))
                }
                .contextMenu {
                    Button("Remove from My Songs…") { removing = song }
                }
            }
        }
        .confirmationDialog("Remove \(removing?.title ?? "this song") from My songs?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            if let song = removing {
                Button("Remove", role: .destructive) { library.remove(song) }
            }
        } message: {
            Text(removing?.video != nil ? "Its saved video goes to the Trash." : "The file itself stays where it is.")
        }
    }

    private var searchPage: some View {
        let pasted = YouTubeVideo(link: query)
        let saved = pasted == nil ? library.matches(query) : []
        return VStack(spacing: 5 * k) {
            HStack(spacing: 6 * k) {
                OutlinedText("搜尋", size: 13 * k, color: KTV.yellow)
                TextField("", text: $query, prompt: Text("歌名、歌手，或貼上 YouTube 連結").foregroundStyle(.white.opacity(0.4)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 14 * k, weight: .bold))
                    .foregroundStyle(.white)
                    .focused($typing)
                    .onSubmit(submit)
                    .padding(.horizontal, 8 * k)
                    .padding(.vertical, 5 * k)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4 * k))
                    .overlay(RoundedRectangle(cornerRadius: 4 * k).strokeBorder(KTV.yellow, lineWidth: 1.5))
                Button("搜尋", action: submit)
                    .buttonStyle(KTVScreenButton(lit: true, size: 12 * k))
                    .disabled(KaraokeTrack.searchURL(query) == nil && pasted == nil)
            }
            list {
                if let pasted {
                    row(number: 1, id: pasted.id, title: KaraokeTrack(video: pasted).name, detail: "YouTube 連結") {
                        videoButtons(pasted)
                    }
                } else {
                    ForEach(Array(saved.enumerated()), id: \.element.id) { index, song in
                        row(number: index + 1, id: song.id, title: song.title, detail: "我的歌曲 · " + savedDetail(song)) {
                            Button("插播") { actions.playSaved(song) }
                                .buttonStyle(KTVScreenButton(lit: true, size: 10 * k))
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
            message("輸入歌名或歌手，按 Enter 搜尋。")
        } else if !search.hasKey {
            message("YouTube 搜尋需要 API key。可以在瀏覽器搜尋，再把連結貼上來。")
            if let url = KaraokeTrack.searchURL(query) {
                Link(destination: url) { Text("用瀏覽器搜尋 ↗") }
                    .buttonStyle(KTVScreenButton(size: 10 * k))
                    .padding(6 * k)
            }
        } else if !search.shows(query) {
            message("按 Enter 搜尋 YouTube：「\(text)」")
        } else if search.searching {
            message("搜尋中…")
        } else if let failure = search.failure {
            message(Self.message(failure))
        } else if search.results.isEmpty {
            message("找不到能播放的影片，換個關鍵字試試。")
        } else {
            ForEach(Array(search.results.enumerated()), id: \.element.id) { index, result in
                row(number: offset + index + 1, id: result.id, title: result.title, detail: result.channel) {
                    videoButtons(result.video)
                }
            }
        }
    }

    @ViewBuilder
    private func videoButtons(_ video: YouTubeVideo) -> some View {
        if isQueued(video) {
            OutlinedText("已點", size: 10 * k, color: KTV.cyan)
        } else {
            Button("點播") { actions.add(video) }
                .buttonStyle(KTVScreenButton(size: 10 * k))
        }
        Button("插播") { actions.playVideo(video) }
            .buttonStyle(KTVScreenButton(lit: true, size: 10 * k))
    }

    private var queuePage: some View {
        list {
            if let current = room.songs.current {
                row(number: 0, id: "now", title: current.track.name, detail: "正在播放 ▶") {
                    if let next = room.songs.upcoming.first {
                        Button("切歌") { room.advanceSong(expected: next.id) }
                            .buttonStyle(KTVScreenButton(lit: true, size: 10 * k))
                    }
                }
            }
            if room.songs.upcoming.isEmpty {
                message("已點 0 首。到「我的歌曲」或「YouTube 搜尋」點播。手機也可以點歌。")
            }
            ForEach(Array(room.songs.upcoming.enumerated()), id: \.element.id) { index, entry in
                row(number: index + 1, id: entry.id.uuidString, title: entry.track.name, detail: queueDetail(entry)) {
                    if index == 0, room.songs.current == nil {
                        Button("開始") { room.advanceSong(expected: entry.id) }
                            .buttonStyle(KTVScreenButton(lit: true, size: 10 * k))
                    }
                    Button("刪除") { room.removeSong(entry.id) }
                        .buttonStyle(KTVScreenButton(size: 10 * k))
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
            Text(number == 0 ? "NOW" : String(format: "%03d", number))
                .font(.system(size: 11 * k, weight: .heavy, design: .monospaced))
                .foregroundStyle(KTV.yellow)
                .frame(width: 34 * k, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13 * k, weight: .heavy))
                    .foregroundStyle(lit ? KTV.yellow : .white)
                    .shadow(color: .black, radius: 0, x: 1, y: 1)
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 9.5 * k, weight: .bold))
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
        if BackingTracks.isBacking(song) { return "伴奏版" }
        guard let audio = song.preparedAudio else { return "原唱" }
        if remover.isReady(.demucs, for: audio) || remover.isReady(.roformer, for: audio) { return "伴唱 ✓" }
        if let running = remover.running, running.source == audio { return "伴唱製作中 \(Int(remover.progress * 100))%" }
        return "原唱"
    }

    private func queueDetail(_ entry: KaraokeQueue.Entry) -> String {
        if let song = library.song(for: entry.video) { return "可唱 · " + savedDetail(song) }
        guard let item = downloader.download(for: entry.video) else { return "等待下載" }
        switch item.state {
        case .waiting, .starting: return "等待下載"
        case .saving, .finishing: return "下載中 \(Int(item.progress * 100))%"
        case .failed: return "下載失敗"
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
        case .quota: "今天的 YouTube 搜尋次數用完了。可以在瀏覽器搜尋，再把連結貼上來。"
        case .offline: "連不上 YouTube，請檢查網路。"
        case .rejected(let reason): "YouTube 拒絕了這次搜尋：\(reason)"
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
                        Text(instrumental ? "伴唱" : "原唱")
                            .font(.system(size: 12 * k, weight: .heavy))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7 * k)
                            .padding(.vertical, 2 * k)
                            .ktvBox(corner: 4 * k,
                                    top: instrumental ? Color(red: 0.85, green: 0.58, blue: 0.34) : Color(red: 0.42, green: 0.64, blue: 0.44),
                                    bottom: instrumental ? Color(red: 0.55, green: 0.28, blue: 0.1) : Color(red: 0.14, green: 0.34, blue: 0.18),
                                    edge: .white)
                        if deck.semitones != 0 {
                            Text(String(format: "KEY %+d", deck.semitones))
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
                    OutlinedText("下一首", size: 11 * k, color: KTV.cyan)
                    OutlinedText(nextTitle ?? "已點 0 首 · 請點歌", size: 12 * k, color: KTV.yellow)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10 * k)
                .padding(.vertical, 3 * k)
                .background(LinearGradient(colors: [KTV.deepBlue.opacity(0.85), KTV.navy.opacity(0.85)], startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .top) { Rectangle().fill(KTV.gold.opacity(0.8)).frame(height: 1) }
            }
            if saved, !deck.isPlaying, !opening, deck.duration > 0 {
                OutlinedText("❚❚ 暫停", size: 34 * k, color: .white)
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

/// The TV with no song: the song machine's welcome screen, with the phone's QR code while none is linked.
struct KTVStandby: View {
    let size: CGSize
    let queued: Int
    let pairingCode: NSImage?
    let openBook: () -> Void

    private var k: CGFloat { min(2.2, max(0.6, size.height / 400)) }

    var body: some View {
        HStack(spacing: 22 * k) {
            VStack(spacing: 10 * k) {
                OutlinedText("Roomtone KTV", size: 34 * k)
                OutlinedText("歡迎光臨 · 請點歌", size: 16 * k, color: .white)
                Button("★ 點歌 SONG BOOK", action: openBook)
                    .buttonStyle(KTVScreenButton(lit: true, size: 15 * k))
                    .padding(.top, 6 * k)
                OutlinedText("已點 \(queued) 首", size: 11 * k, color: KTV.cyan)
            }
            if let pairingCode {
                VStack(spacing: 5 * k) {
                    OutlinedText("手機點歌", size: 14 * k)
                    Image(nsImage: pairingCode)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 112 * k, height: 112 * k)
                        .padding(5 * k)
                        .background(.white, in: RoundedRectangle(cornerRadius: 3 * k))
                        .accessibilityLabel("Room pairing QR code")
                    OutlinedText("用 Roomtone Mic 掃描", size: 9.5 * k, color: .white)
                }
                .padding(9 * k)
                .ktvBox(corner: 8 * k)
            }
        }
        .frame(width: size.width, height: size.height)
        .background {
            ZStack {
                RadialGradient(colors: [Color(red: 0.15, green: 0.13, blue: 0.38), KTV.deepBlue, KTV.navy],
                               center: .center, startRadius: 0, endRadius: max(size.width, size.height) * 0.7)
                Canvas { context, canvas in
                    // Little stars, as on the machine's idle screen.
                    for index in 0..<40 {
                        let x = CGFloat((index * 73) % 97) / 97 * canvas.width
                        let y = CGFloat((index * 41) % 89) / 89 * canvas.height
                        let r = CGFloat(1 + index % 3) * k
                        context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)), with: .color(.white.opacity(0.25)))
                    }
                }
            }
        }
    }
}

// MARK: - The amp's faceplate

/// The karaoke amp, close up: brushed metal with a level meter, − + keys, DSP sound buttons with lamps,
/// mute, and the paper sticker with the phone's pairing code.
struct AmpFaceplate: View {
    @ObservedObject var room: RoomHost
    let pairingCode: NSImage?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .firstTextBaseline) {
                engraved("ROOMTONE", size: 13, weight: .black).tracking(2)
                engraved("KA-2000", size: 10, weight: .bold, mono: true)
                Spacer()
                engraved("卡拉OK 擴大機", size: 11, weight: .heavy)
            }
            meter
            row("麥克風", "MIC", .mic)
            row("音樂", "MUSIC", .music)
            row("效果", "EFFECT", .effect)
            engraved("DSP 音效 VOICE", size: 9.5, weight: .heavy)
            HStack(spacing: 6) {
                ForEach(VoicePreset.allCases) { sound in
                    lampButton(KTV.voiceName(sound), lit: room.voicePreset == sound, lamp: .green) { room.setVoicePreset(sound) }
                        .help(sound.summary)
                }
            }
            HStack(spacing: 6) {
                lampButton(room.muted ? "靜音中" : "靜音", lit: room.muted, lamp: .red) {
                    room.setLevel(.muteOutput, room.muted ? 0 : 1)
                }
                .accessibilityLabel(room.muted ? "Unmute mic output" : "Mute mic output")
                SettingsLink {
                    VStack(spacing: 3) {
                        Color.clear.frame(width: 5, height: 5)
                        Text("細調")
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundStyle(Color(white: 0.12))
                            .frame(width: 52, height: 22)
                            .background(metalKey)
                    }
                }
                .buttonStyle(.plain)
                .help("Echo, reverb, and mic cleanup")
                Spacer()
                Button {
                    LivingRoomModel.shared.go(.tv)
                } label: {
                    VStack(spacing: 3) {
                        Color.clear.frame(width: 5, height: 5)
                        Text("返回 ▶ 電視")
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundStyle(Color(white: 0.12))
                            .frame(width: 86, height: 22)
                            .background(metalKey)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to the TV")
            }
            pairing
        }
        .padding(16)
        .frame(width: 310)
        .background(brushedMetal)
    }

    // MARK: Parts

    private var meter: some View {
        HStack(spacing: 6) {
            VFDText(text: "MIC", size: 10)
            HStack(spacing: 2) {
                ForEach(0..<18, id: \.self) { index in
                    let on = room.status == .live && !room.muted && Double(index) / 18 < room.peak
                    RoundedRectangle(cornerRadius: 1)
                        .fill(index < 12 ? KTV.vfd : index < 15 ? KTV.yellow : KTV.red)
                        .opacity(on ? 1 : 0.13)
                        .shadow(color: on ? KTV.vfd.opacity(0.7) : .clear, radius: 2)
                        .frame(width: 8, height: 9)
                }
            }
            .animation(.linear(duration: 0.08), value: room.peak)
            Spacer(minLength: 0)
            VFDText(text: statusText, size: 9.5, color: room.status == .live && !room.muted ? KTV.vfd : KTV.orange)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(Color(red: 0.02, green: 0.06, blue: 0.05), in: RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.black, lineWidth: 2))
    }

    private var statusText: String {
        switch room.status {
        case .live: room.muted ? "MUTE" : "LIVE"
        case .connected: "LINKED"
        case .waiting, .starting: "NO PHONE"
        case .failed: "ERROR"
        }
    }

    private func row(_ zh: String, _ en: String, _ control: MixerControl) -> some View {
        let value = room.mixer.level(control)
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                engraved(zh, size: 11, weight: .heavy)
                engraved(en, size: 7, weight: .bold)
            }
            .frame(width: 44, alignment: .leading)
            stepKey("−") { room.setLevel(control, max(0, value - 0.05)) }
            HStack(spacing: 2) {
                ForEach(0..<12, id: \.self) { index in
                    let on = Double(index) < (value * 12).rounded()
                    Rectangle()
                        .fill(on ? KTV.orange : Color.black.opacity(0.55))
                        .shadow(color: on ? KTV.orange.opacity(0.8) : .clear, radius: 2)
                        .frame(width: 7, height: 10)
                }
            }
            .padding(3)
            .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 2))
            stepKey("+") { room.setLevel(control, min(1, value + 0.05)) }
            engraved("\(Int((value * 100).rounded()))", size: 10, weight: .bold, mono: true)
                .frame(width: 26, alignment: .trailing)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(control.title)
    }

    private func stepKey(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 14, weight: .heavy))
                .foregroundStyle(Color(white: 0.12))
                .frame(width: 24, height: 22)
                .background(metalKey)
        }
        .buttonStyle(.plain)
    }

    private func lampButton(_ title: String, lit: Bool, lamp: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Circle()
                    .fill(lit ? lamp : Color(white: 0.25))
                    .shadow(color: lit ? lamp : .clear, radius: 3)
                    .frame(width: 5, height: 5)
                Text(title)
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(Color(white: 0.12))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 46, height: 22)
                    .background(metalKey)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(lit ? .isSelected : [])
    }

    @ViewBuilder
    private var pairing: some View {
        switch room.status {
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                engraved(message, size: 10, weight: .semibold)
                Button("重新啟動 Try again") { room.start() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(Color(white: 0.12))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(metalKey)
            }
        case .waiting, .starting:
            HStack(spacing: 10) {
                if let pairingCode {
                    Image(nsImage: pairingCode)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 84, height: 84)
                        .accessibilityLabel("Room pairing QR code")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("手機麥克風 配對")
                        .font(.system(size: 12, weight: .heavy))
                        .foregroundStyle(KTV.red)
                    Text("Open Roomtone Mic on your iPhone and scan.")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.black.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                    Button(copied ? "已複製 ✓" : "複製代碼 Copy code") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(room.ticket.code, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(KTV.blue)
                }
            }
            .padding(8)
            .background(Color(red: 0.98, green: 0.97, blue: 0.92), in: RoundedRectangle(cornerRadius: 3))
            .rotationEffect(.degrees(-1.2))
            .shadow(color: .black.opacity(0.35), radius: 1, y: 1)
        case .connected, .live:
            HStack(spacing: 8) {
                Circle().fill(KTV.vfd).shadow(color: KTV.vfd, radius: 3).frame(width: 6, height: 6)
                engraved("手機已連線 iPhone linked", size: 10.5, weight: .heavy)
                Spacer()
                Button("中斷") { room.dropPhone() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(Color(white: 0.12))
                    .frame(width: 44, height: 22)
                    .background(metalKey)
                    .accessibilityLabel("Disconnect iPhone")
            }
        }
    }

    private func engraved(_ text: String, size: CGFloat, weight: Font.Weight, mono: Bool = false) -> some View {
        Text(text)
            .font(.system(size: size, weight: weight, design: mono ? .monospaced : .default))
            .foregroundStyle(Color(white: 0.16))
            .shadow(color: .white.opacity(0.55), radius: 0, x: 0, y: 1)
            .lineLimit(2)
    }

    private var metalKey: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(LinearGradient(colors: [Color(white: 0.93), Color(white: 0.66)], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.black.opacity(0.45), lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 0.5, y: 1.5)
    }

    private var brushedMetal: some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        return shape
            .fill(LinearGradient(colors: [Color(white: 0.8), Color(white: 0.64), Color(white: 0.72)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                Canvas { context, size in
                    var seed: UInt64 = 11
                    for y in stride(from: 0.0, to: size.height, by: 1) {
                        seed = seed &* 6364136223846793005 &+ 1442695040888963407
                        let alpha = Double((seed >> 33) % 100) / 100 * 0.09
                        context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)),
                                     with: .color(seed % 2 == 0 ? .white.opacity(alpha) : .black.opacity(alpha)))
                    }
                }
                .clipShape(shape)
            }
            .overlay(shape.strokeBorder(.black.opacity(0.55), lineWidth: 1))
            .overlay {
                GeometryReader { proxy in
                    ForEach(0..<4, id: \.self) { corner in
                        Screw()
                            .position(x: corner % 2 == 0 ? 8 : proxy.size.width - 8,
                                      y: corner < 2 ? 8 : proxy.size.height - 8)
                    }
                }
            }
            .shadow(color: .black.opacity(0.7), radius: 12, y: 5)
    }
}
