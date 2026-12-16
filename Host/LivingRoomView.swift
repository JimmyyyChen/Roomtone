import AVFoundation
import SceneKit
import SwiftUI

/// One living room for the whole app, kept while the window's views come and go.
@MainActor
final class LivingRoomModel: ObservableObject {
    static let shared = LivingRoomModel()

    /// The room as real photos, only if turned on (`defaults write … roomPhotos -bool YES`).
    /// Normally the 3D room is used, drawn through a film look.
    let photos: RoomPhotos? = UserDefaults.standard.bool(forKey: "roomPhotos") ? RoomPhotos.load() : nil
    private(set) lazy var scene: LivingRoomScene = {
        let scene = LivingRoomScene()
        scene.onScreenRect = { [weak self] rect in self?.screenMoved(rect) }
        scene.onMachineRect = { [weak self] rect in self?.machine = rect }
        scene.onArrival = { [weak self] spot in self?.arrived = spot }
        return scene
    }()
    /// The muted player whose picture shows on the TV for saved videos. It follows the song's sound.
    let video = LocalVideoView.Coordinator()
    @Published private(set) var spot = RoomSpot.room
    /// The spot the camera has walked to and stopped at; nil while it walks. The amp's panel and the room's
    /// movie bars wait for it.
    @Published private(set) var arrived: RoomSpot? = .room
    /// Where the TV's screen is in the view while it faces the camera.
    @Published private(set) var screen: CGRect?
    /// Where the song machine's front is in the view while the camera is at the TV.
    @Published private(set) var machine: CGRect?
    /// The knob being turned, shown by name and level for a moment.
    @Published private(set) var turning: SpeakerKnob?
    /// The mouse or keyboard was used lately, so the menus show. While a song is on the TV and nobody
    /// touches anything, the video fills the window instead.
    @Published private(set) var active = true
    /// The song book (點歌): My songs, a YouTube search and the songs in line, shown on the TV.
    @Published var bookOpen = false
    @Published var bookTab = SongBookTab.mine
    /// Where the screen was last seen, so a hidden YouTube player stays put and keeps playing.
    private(set) var lastScreen = CGRect(x: 0, y: 0, width: 320, height: 180)
    private var shown: LivingRoomTV?
    private var forget: DispatchWorkItem?
    private var idle: DispatchWorkItem?
    private var monitor: Any?

    private init() {}

    func screenMoved(_ rect: CGRect?) {
        if let rect { lastScreen = rect }
        screen = rect
    }

    func go(_ next: RoomSpot) {
        spot = next
        if photos == nil { scene.go(to: next, animated: true) } else { arrived = next }
    }

    /// Opens a page of the song book, on the TV.
    func openBook(_ tab: SongBookTab) {
        bookTab = tab
        bookOpen = true
        if spot != .tv { go(.tv) }
    }

    /// Shows the current song on the TV. A new song brings the camera to the TV; when songs stop, it goes back to the room.
    func show(_ tv: LivingRoomTV, playing: Bool) {
        var player: AVPlayer?
        if case .saved(_, let url?) = tv {
            video.show(url)
            player = video.player
        }
        if photos == nil { scene.setTV(tv, player: player, playing: playing) }
        let newSong = shown?.title != tv.title
        shown = tv
        guard newSong else { return }
        if tv == .off {
            if spot == .tv { go(.room) }
        } else {
            // A new song: close the song book and watch it, unless a knob is being turned right now.
            bookOpen = false
            if turning == nil, spot != .tv { go(.tv) }
        }
    }

    /// Shows a knob's level while it turns, then lets it fade.
    func touch(_ knob: SpeakerKnob?) {
        forget?.cancel()
        guard let knob else {
            let later = DispatchWorkItem { [weak self] in self?.turning = nil }
            forget = later
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: later)
            return
        }
        turning = knob
    }

    /// Starts listening for the mouse and keys anywhere in the app.
    func watchActivity() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel, .keyDown]
        ) { [weak self] event in
            MainActor.assumeIsolated { self?.stir() }
            return event
        }
        stir()
    }

    /// Someone touched the mouse or keyboard: show the menus, and hide them again after a few quiet seconds.
    func stir() {
        idle?.cancel()
        if !active { withAnimation(.easeInOut(duration: 0.6)) { active = true } }
        let later = DispatchWorkItem { [weak self] in
            withAnimation(.easeInOut(duration: 0.9)) { self?.active = false }
        }
        idle = later
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: later)
    }
}

/// The whole Mac window: a 3D living room set up like a 2000s Taiwanese KTV room. The TV is the song machine's
/// screen (點歌 pages, the welcome screen, 下一首), a KTV button panel sits under it, and the amp's faceplate
/// sets the mic. While a song plays and nobody touches anything, its video fills the window as it is, with no
/// film look; moving the mouse pulls back to the TV and brings the panel back.
struct LivingRoomStage<Player: View, Book: View>: View {
    @ObservedObject var room: RoomHost
    @ObservedObject var deck: LocalTrackDeck
    @ObservedObject var lyrics: LyricsStore
    let tv: LivingRoomTV
    let isPlaying: Bool
    let opening: Bool
    /// A line about the song: how it's playing, or what went wrong.
    let note: String
    let noteIsProblem: Bool
    /// The pairing QR code for Roomtone Mic.
    let pairingCode: NSImage?
    /// Plays the next song in Up next, if there is one.
    let next: (() -> Void)?
    /// The song at full quality: YouTube, a saved video with its lyrics, or the getting-ready card.
    @ViewBuilder let player: () -> Player
    /// The song machine's 點歌 pages, made for a TV screen of the given size.
    @ViewBuilder let songBook: (CGSize) -> Book
    @ObservedObject var model = LivingRoomModel.shared

    private var menusShown: Bool { model.active || model.bookOpen }

    /// The song fills the window: it's on the TV, and nobody is using the menus.
    private var fullScreen: Bool {
        model.spot == .tv && tv != .off && !menusShown && !opening
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            // Wide movie bars while looking at the room; they open up when the camera reaches the TV.
            let bar = model.spot == .room && model.arrived == .room ? max(0, (size.height - size.width / 2.1) / 2) : 0
            ZStack(alignment: .topLeading) {
                if let photos = model.photos {
                    PhotoRoomCanvasView(model: model, photos: photos, tv: tv, playing: isPlaying, levels: levels,
                                        pulse: micLevel,
                                        setLevel: { knob, value in room.setLevel(knob.control, value) },
                                        tap: tapped, escape: { tapped(nil) })
                } else {
                    LivingRoomCanvasView(model: model, levels: levels, pulse: micLevel,
                                         setLevel: { knob, value in room.setLevel(knob.control, value) },
                                         tap: tapped, songBook: { model.openBook(.mine) }, escape: { tapped(nil) })
                }
                // Film: lift the blacks a little toward warm brown.
                Color(red: 0.22, green: 0.13, blue: 0.08).opacity(0.05)
                    .allowsHitTesting(false)
                // The room goes dark behind a song that fills the window.
                Color.black
                    .opacity(fullScreen ? 1 : 0)
                    .allowsHitTesting(false)
                screenOverlay(size: size)
                machineOverlay
                VStack(spacing: 0) {
                    Color.black.frame(height: bar)
                    Spacer(minLength: 0)
                    Color.black.frame(height: bar)
                }
                .frame(width: size.width, height: size.height)
                .allowsHitTesting(false)
                .animation(.easeInOut(duration: 1.4), value: bar)
                menus(size: size)
                    .opacity(menusShown ? 1 : 0)
                    .allowsHitTesting(menusShown)
                shortcuts
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
        .background(.black)
        // Keys and screens look like hardware, so no blue focus rings.
        .focusEffectDisabled()
        .onAppear {
            model.watchActivity()
            model.show(tv, playing: isPlaying)
            paintMachine()
        }
        .onChange(of: tv) {
            model.show(tv, playing: isPlaying)
            paintMachine()
        }
        .onChange(of: isPlaying) { model.show(tv, playing: isPlaying) }
        .onChange(of: fullScreen) { _, full in
            if full { NSCursor.setHiddenUntilMouseMoves(true) }
        }
        .onChange(of: deck.position) { model.video.follow(position: deck.position, playing: deck.isPlaying) }
        .onChange(of: deck.isPlaying) { model.video.follow(position: deck.position, playing: deck.isPlaying) }
        .onDisappear { model.video.player.pause() }
    }

    private var levels: [SpeakerKnob: Double] {
        Dictionary(uniqueKeysWithValues: SpeakerKnob.allCases.map { ($0, room.mixer.level($0.control)) })
    }

    private var micLevel: Double {
        room.status == .live && !room.muted ? room.peak : 0
    }

    private var phoneMissing: Bool {
        room.status == .waiting || room.status == .starting
    }

    private func tapped(_ target: RoomSpot?) {
        model.bookOpen = false
        if let target {
            if target != model.spot { model.go(target) }
        } else if model.spot == .speaker, tv != .off {
            model.go(.tv)
        } else if model.spot != .room {
            model.go(.room)
        }
    }

    // MARK: On the TV

    /// A 16:9 picture as big as the window allows.
    private static func filling(_ size: CGSize) -> CGRect {
        let width = min(size.width, size.height * 16 / 9)
        let height = width * 9 / 16
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    @ViewBuilder
    private func screenOverlay(size: CGSize) -> some View {
        let visible = model.screen != nil
        let rect = fullScreen ? Self.filling(size) : model.screen ?? model.lastScreen
        let book = model.bookOpen && visible
        switch tv {
        case .off:
            if visible, !book {
                onTube(rect) {
                    KTVStandby(size: rect.size, queued: room.songs.upcoming.count,
                               pairingCode: phoneMissing ? pairingCode : nil,
                               openBook: { model.openBook(.mine) })
                }
            }
        case .youtube:
            // YouTube's player can't be drawn onto the 3D screen, so it sits flat on top of it, or fills the window.
            // When the camera turns away or the song book is up, it hides but keeps playing.
            player()
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .opacity(fullScreen || visible && !book ? 1 : 0)
                .allowsHitTesting(fullScreen || visible && !book && model.spot == .tv)
            if visible, !fullScreen, !book {
                marks(rect)
            }
        case .saved:
            // Full screen shows the video itself. On the TV, the 3D screen plays it through the film.
            player()
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .opacity(fullScreen ? 1 : 0)
                .allowsHitTesting(false)
            if visible, !fullScreen, !book {
                ZStack(alignment: .bottom) {
                    Color.clear
                    LyricsOverlay(store: lyrics, position: deck.position)
                        .padding(.bottom, rect.height * 0.07)
                    if opening {
                        ProgressView().controlSize(.large)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .allowsHitTesting(false)
                marks(rect)
            }
        }
        if book {
            onTube(rect) {
                songBook(rect.size)
            }
        }
    }

    /// The song machine's tags and ticker over the song on the TV.
    private func marks(_ rect: CGRect) -> some View {
        KTVScreenMarks(deck: deck, tv: tv, size: rect.size, nextTitle: room.songs.upcoming.first?.track.name,
                       problem: noteIsProblem ? note : nil, opening: opening)
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
    }

    /// Something the song machine draws, shown on the TV's tube: rounded corners, scan lines and glass.
    private func onTube<Content: View>(_ rect: CGRect, @ViewBuilder _ content: () -> Content) -> some View {
        let corner = rect.height * 0.035
        return content()
            .frame(width: rect.width, height: rect.height)
            .saturation(0.85)
            .overlay(CRTGlass().allowsHitTesting(false))
            .clipShape(RoundedRectangle(cornerRadius: corner))
            .offset(x: rect.minX, y: rect.minY)
            .transition(.opacity)
    }

    // MARK: The song machine and the amp

    private func front() -> SongMachineFront {
        SongMachineFront(room: room, deck: deck, lyrics: lyrics, tv: tv, isPlaying: isPlaying,
                         note: note, noteIsProblem: noteIsProblem,
                         nextTitle: room.songs.upcoming.first?.track.name, next: next)
    }

    /// The song machine's front, live, laid exactly over the 3D machine while the camera is at the TV.
    @ViewBuilder
    private var machineOverlay: some View {
        if let rect = model.machine, !fullScreen {
            let size = SongMachineFront.size
            front()
                .disabled(opening)
                // Lit like the rest of the cabinet: warm, and a little darker toward the bottom.
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.22)], startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false))
                .colorMultiply(Color(red: 1, green: 0.93, blue: 0.84))
                .saturation(0.85)
                .frame(width: size.width, height: size.height)
                .scaleEffect(rect.width / size.width, anchor: .topLeading)
                .frame(width: rect.width, height: rect.height, alignment: .topLeading)
                .offset(x: rect.minX, y: rect.minY)
                .transition(.opacity)
        }
    }

    /// Draws the song machine's front onto the 3D machine, for when it's seen from across the room.
    private func paintMachine() {
        guard model.photos == nil else { return }
        let renderer = ImageRenderer(content: front().frame(width: SongMachineFront.size.width,
                                                            height: SongMachineFront.size.height))
        renderer.scale = 2
        if let image = renderer.cgImage { model.scene.setMachineFace(image) }
    }

    private func menus(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 8) {
                Spacer(minLength: 0)
                if model.spot == .speaker && model.arrived == .speaker {
                    knobReadout
                        .padding(.bottom, 16)
                }
                if model.spot == .room && model.arrived == .room {
                    // In the movie bar under the room: what can be clicked.
                    Text("點電視或點歌機唱歌 · 點擴大機調麥克風 · 桌上有點歌本    Click the TV, the amp, or the song book")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(red: 0.95, green: 0.88, blue: 0.7).opacity(0.75))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 14)
                }
            }
            .frame(width: size.width, height: size.height)

            if model.spot == .speaker && model.arrived == .speaker {
                AmpFaceplate(room: room, pairingCode: pairingCode)
                    .fixedSize()
                    .scaleEffect(min(1, (size.height - 120) / 560), anchor: .topTrailing)
                    .padding(.trailing, 18)
                    .padding(.top, 18)
                    .frame(width: size.width, height: size.height, alignment: .topTrailing)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.spot)
        .animation(.easeInOut(duration: 0.25), value: model.arrived)
    }

    /// Keys that work from anywhere: ⌘F for the song book, ⌘1 to ⌘3 for the room, the TV and the amp.
    private var shortcuts: some View {
        ZStack {
            Button("Song book") {
                if model.bookOpen { model.bookOpen = false } else { model.openBook(.mine) }
            }
            .keyboardShortcut("f", modifiers: .command)
            ForEach(Array(RoomSpot.allCases.enumerated()), id: \.element) { index, place in
                Button(place.title) { tapped(place) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private var knobReadout: some View {
        VStack(spacing: 4) {
            HStack(spacing: 16) {
                ForEach(SpeakerKnob.allCases) { knob in
                    let percent = Int((room.mixer.level(knob.control) * 100).rounded())
                    VFDText(text: "\(knob.label) \(percent)", size: 14,
                            color: model.turning == knob ? KTV.yellow : KTV.vfd)
                }
            }
            VFDText(text: "轉動旋鈕：上下拖，或用滾輪  Drag or scroll a knob", size: 10, color: KTV.vfd.opacity(0.7))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(red: 0.01, green: 0.05, blue: 0.04).opacity(0.9), in: RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.black, lineWidth: 2))
    }
}

/// The glass of an old TV tube over what the song machine draws: fine scan lines, darker corners, a soft glare.
struct CRTGlass: View {
    var body: some View {
        ZStack {
            Canvas { context, size in
                for y in stride(from: 0.0, to: size.height, by: 3) {
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.black.opacity(0.16)))
                }
            }
            GeometryReader { proxy in
                let size = proxy.size
                RadialGradient(colors: [.clear, .black.opacity(0.5)], center: .center,
                               startRadius: min(size.width, size.height) * 0.35,
                               endRadius: max(size.width, size.height) * 0.78)
            }
            LinearGradient(stops: [.init(color: .white.opacity(0.09), location: 0),
                                   .init(color: .white.opacity(0.0), location: 0.4)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .blendMode(.normal)
    }
}

// MARK: - The photo room

struct PhotoRoomCanvasView: NSViewRepresentable {
    let model: LivingRoomModel
    let photos: RoomPhotos
    let tv: LivingRoomTV
    let playing: Bool
    let levels: [SpeakerKnob: Double]
    let pulse: Double
    let setLevel: (SpeakerKnob, Double) -> Void
    let tap: (RoomSpot?) -> Void
    let escape: () -> Void

    func makeNSView(context: Context) -> PhotoRoomCanvas {
        let view = PhotoRoomCanvas(photos: photos)
        view.onScreenRect = { [model] rect in model.screenMoved(rect) }
        return view
    }

    func updateNSView(_ view: PhotoRoomCanvas, context: Context) {
        if case .saved(_, _?) = tv {
            view.player = model.video.player
        } else {
            view.player = nil
        }
        view.tv = tv
        view.playing = playing
        view.pulse = pulse
        view.levels = levels
        view.spot = model.spot
        view.onKnob = setLevel
        view.onTap = tap
        view.onEscape = escape
        view.onTurning = { [model] knob in model.touch(knob) }
    }

    static func dismantleNSView(_ view: PhotoRoomCanvas, coordinator: ()) {
        view.stop()
    }
}

// MARK: - The 3D room

struct LivingRoomCanvasView: NSViewRepresentable {
    let model: LivingRoomModel
    let levels: [SpeakerKnob: Double]
    let pulse: Double
    let setLevel: (SpeakerKnob, Double) -> Void
    let tap: (RoomSpot?) -> Void
    let songBook: () -> Void
    let escape: () -> Void

    func makeNSView(context: Context) -> FilmRoomView {
        FilmRoomView(room: model.scene)
    }

    func updateNSView(_ view: FilmRoomView, context: Context) {
        let levels = levels
        view.level = { levels[$0] ?? 0 }
        view.onKnob = setLevel
        view.onTap = tap
        view.onSongBook = songBook
        view.onEscape = escape
        view.onTurning = { [model] knob in model.touch(knob) }
        model.scene.setKnobs(levels)
        model.scene.setPulse(pulse)
    }

    static func dismantleNSView(_ view: FilmRoomView, coordinator: ()) {
        view.stop()
    }
}
