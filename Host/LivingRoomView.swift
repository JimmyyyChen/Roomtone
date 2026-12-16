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
        scene.onAmpRect = { [weak self] rect in self?.amp = rect }
        scene.onMachineRect = { [weak self] rect in self?.machine = rect }
        scene.onArrival = { [weak self] spot in self?.arrived = spot }
        return scene
    }()
    /// The muted player whose picture shows on the TV for saved videos. It follows the song's sound.
    let video = LocalVideoView.Coordinator()
    @Published private(set) var spot = RoomSpot.room
    /// The amp's controls appear once the camera stops moving.
    @Published private(set) var arrived: RoomSpot? = .room
    /// Where the TV's screen is in the view while it faces the camera.
    @Published private(set) var screen: CGRect?
    /// Where the song machine's front is in the view while the camera is at the TV.
    @Published private(set) var machine: CGRect?
    @Published private(set) var amp: CGRect?
    /// Current knob, retained briefly after a scroll gesture.
    @Published private(set) var turning: SpeakerKnob?
    /// The video fills the stage. Mouse motion reveals the TV without switching Spaces.
    @Published private(set) var videoExpanded = false
    /// While the video fills the stage, moving the mouse shows a "Back to TV" button for a few seconds.
    /// The video stays big until that button (or Esc) is used.
    @Published private(set) var controlsShown = false
    /// The user went back to the TV on purpose: don't make the video big again until they ask or a new song starts.
    private var stayAtTV = false
    private var hideControls: DispatchWorkItem?
    enum VideoMode { case absent, away, paused, playing }
    private var videoMode = VideoMode.absent
    weak var stageView: NSView?
    private var requestedFullScreen = false
    private var restoreWindow: DispatchWorkItem?
    private var scanning = false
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
        guard next != spot else { return }
        leaveTV()
        spot = next
        if photos == nil { scene.go(to: next, animated: true) } else { arrived = next }
    }

    /// Opens a page of the song book, on the TV.
    func openBook(_ tab: SongBookTab) {
        leaveTV()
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
            // Keep the mixer in view when someone starts a song from their phone.
            bookOpen = false
            if turning == nil, spot == .room { go(.tv) }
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

    private func leaveTV() {
        idle?.cancel()
        scanning = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if videoExpanded { videoExpanded = false }
        controlsShown = false
    }

    func updateVideo(_ mode: VideoMode) {
        if mode == .absent { stayAtTV = false }
        videoMode = mode
        idle?.cancel()
        restoreWindow?.cancel()
        guard mode == .playing || mode == .paused else {
            leaveTV()
            if mode == .absent, requestedFullScreen {
                // Give the next queued video time to open without a round trip through the desktop.
                let restore = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    requestedFullScreen = false
                    if let window = stageView?.window, window.styleMask.contains(.fullScreen) {
                        window.toggleFullScreen(nil)
                    }
                }
                restoreWindow = restore
                DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: restore)
            }
            return
        }
        if monitor == nil {
            stageView?.window?.acceptsMouseMovedEvents = true
            // A stationary click, scroll, or keystroke must not change the picture size.
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            ) { [weak self] event in
                MainActor.assumeIsolated {
                    if let view = self?.stageView, let window = view.window,
                       event.window === window, event.deltaX != 0 || event.deltaY != 0,
                       view.bounds.contains(view.convert(event.locationInWindow, from: nil)) {
                        self?.pointerMoved()
                    }
                }
                return event
            }
        }
        guard mode == .playing, !videoExpanded, !stayAtTV else { return }
        if requestedFullScreen {
            scheduleExpansion()
        } else {
            expandVideo()
        }
    }

    func expandVideo() {
        guard videoMode == .playing || videoMode == .paused else { return }
        idle?.cancel()
        if scanning || NSEvent.pressedMouseButtons != 0 || stageView?.window?.attachedSheet != nil {
            scheduleExpansion()
            return
        }
        if !requestedFullScreen, let window = stageView?.window, window.isKeyWindow,
           !window.styleMask.contains(.fullScreen), window.styleMask.contains(.resizable) {
            requestedFullScreen = true
            window.toggleFullScreen(nil)
        }
        stayAtTV = false
        videoExpanded = true
        controlsShown = false
    }

    /// Back to the TV on purpose (the button, Esc): the video stays on the TV until "Expand video".
    func revealTV() {
        idle?.cancel()
        hideControls?.cancel()
        controlsShown = false
        stayAtTV = true
        if videoExpanded { videoExpanded = false }
    }

    /// The mouse moved: over a big video, show the Back to TV button for a moment; the video stays big.
    func pointerMoved() {
        if videoExpanded {
            showControls()
        } else {
            scheduleExpansion()
        }
    }

    func showControls() {
        guard videoExpanded else { return }
        controlsShown = true
        hideControls?.cancel()
        let later = DispatchWorkItem { [weak self] in
            guard let self, videoExpanded else { return }
            controlsShown = false
            if stageView?.window?.isKeyWindow == true { NSCursor.setHiddenUntilMouseMoves(true) }
        }
        hideControls = later
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: later)
    }

    func hoverCode(_ inside: Bool) {
        scanning = inside
        scheduleExpansion()
    }

    private func scheduleExpansion() {
        idle?.cancel()
        guard videoMode == .playing, !scanning, !videoExpanded, !stayAtTV else { return }
        let later = DispatchWorkItem { [weak self] in self?.expandVideo() }
        idle = later
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: later)
    }
}

/// The whole Mac window: a 3D living room set up like a 2000s Taiwanese KTV room. The TV is the song machine's
/// screen (點歌 pages, the welcome screen, 下一首), a KTV button panel sits under it, and the amp's faceplate
/// sets the mic. Music videos fill the stage while the pointer is still.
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
    let hasVideo: Bool
    /// Plays the next song in Up next, if there is one.
    let next: (() -> Void)?
    /// The song at full quality: YouTube, a saved video with its lyrics, or the getting-ready card.
    @ViewBuilder let player: () -> Player
    /// The song machine's 點歌 pages, made for a TV screen of the given size.
    @ViewBuilder let songBook: (CGSize) -> Book
    @ObservedObject var model = LivingRoomModel.shared

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var videoMode: LivingRoomModel.VideoMode {
        guard hasVideo, !opening, !noteIsProblem else { return .absent }
        guard model.spot == .tv, model.arrived == .tv, model.screen != nil, !model.bookOpen else { return .away }
        return isPlaying ? .playing : .paused
    }

    private var ampShowsCode: Bool {
        model.spot == .speaker && model.arrived == .speaker && (model.amp != nil || model.photos != nil)
    }

    private var hasTimeline: Bool {
        guard case .saved = tv else { return false }
        return !opening && !model.bookOpen && deck.duration > 0 && deck.error == nil
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                if let photos = model.photos {
                    PhotoRoomCanvasView(model: model, photos: photos, tv: tv, playing: isPlaying, levels: levels,
                                        pulse: micLevel,
                                        setLevel: { knob, value in room.setLevel(knob.control, value) },
                                        tap: tapped, escape: { tapped(nil) })
                } else {
                    LivingRoomCanvasView(model: model, coveredByVideo: model.videoExpanded, levels: levels, pulse: micLevel,
                                         setLevel: { knob, value in room.setLevel(knob.control, value) },
                                         tap: tapped, songBook: { model.openBook(.mine) }, escape: { tapped(nil) })
                }
                // Film: lift the blacks a little toward warm brown.
                Color(red: 0.22, green: 0.13, blue: 0.08).opacity(0.05)
                    .allowsHitTesting(false)
                // The room goes dark behind a song that fills the window.
                Color.black
                    .opacity(model.videoExpanded ? 1 : 0)
                    .allowsHitTesting(model.videoExpanded)
                screenOverlay(size: size)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: model.videoExpanded)
                machineOverlay
                if hasTimeline, model.spot == .tv, model.arrived == .tv,
                   !model.videoExpanded, let screen = model.screen {
                    // The TV's lower bezel, between the lyrics and the physical keys.
                    let bottom = model.machine?.minY ?? size.height
                    TrackTransport(deck: deck)
                        .id(deck.sourceURL)
                        .frame(width: screen.width * 0.90)
                        .position(x: screen.midX, y: (screen.maxY + bottom) / 2)
                }
                ampOverlay(size: size)
                if !model.videoExpanded {
                    menus(size: size)
                    if !ampShowsCode {
                        PairingBadge(room: room)
                            .onHover { model.hoverCode($0) }
                            .onDisappear { model.hoverCode(false) }
                            .padding(.top, 60).padding(.trailing, 14)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                if model.videoExpanded, model.controlsShown {
                    expandedControls
                        .transition(.opacity)
                }
                shortcuts
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.controlsShown)
            .frame(width: size.width, height: size.height)
            .clipped()
        }
        .background(.black)
        // Keys and screens look like hardware, so no blue focus rings.
        .focusEffectDisabled()
        .onAppear {
            model.show(tv, playing: isPlaying)
            paintMachine()
            paintAmp()
        }
        .onChange(of: AppLanguage.shared.chinese) {
            paintMachine()
            paintAmp()
        }
        .onChange(of: tv) {
            model.show(tv, playing: isPlaying)
            paintMachine()
        }
        .onChange(of: isPlaying) { model.show(tv, playing: isPlaying) }
        .onChange(of: videoMode, initial: true) { _, mode in model.updateVideo(mode) }
        .onChange(of: model.videoExpanded) { _, expanded in
            NSCursor.setHiddenUntilMouseMoves(expanded && model.stageView?.window?.isKeyWindow == true)
        }
        .onChange(of: deck.position) { model.video.follow(position: deck.position, playing: deck.isPlaying) }
        .onChange(of: deck.isPlaying) { model.video.follow(position: deck.position, playing: deck.isPlaying) }
        .onDisappear {
            model.updateVideo(.absent)
            NSCursor.setHiddenUntilMouseMoves(false)
            model.video.player.pause()
        }
    }

    private var levels: [SpeakerKnob: Double] {
        Dictionary(uniqueKeysWithValues: SpeakerKnob.allCases.map { ($0, room.mixer.level($0.control)) })
    }

    private var micLevel: Double {
        room.status == .live && !room.muted ? room.peak : 0
    }

    private func tapped(_ target: RoomSpot?) {
        if model.videoExpanded {
            if target == nil || target == .tv {
                model.showControls()
                return
            }
            model.revealTV()
        }
        if target == nil && model.bookOpen {
            model.bookOpen = false
            return
        }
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
        let expanded = model.videoExpanded
        let rect = expanded ? Self.filling(size) : model.screen ?? model.lastScreen
        let book = model.bookOpen && visible
        switch tv {
        case .off:
            if visible, !book {
                onTube(rect) {
                    KTVStandby(size: rect.size, queued: room.songs.upcoming.count,
                               openBook: { model.openBook(.mine) })
                }
            }
        case .youtube:
            // YouTube's player can't be drawn onto the 3D screen, so it sits flat on top of it, or fills the window.
            // When the camera turns away or the song book is up, it hides but keeps playing.
            player()
                .frame(width: rect.width, height: rect.height)
                .overlay {
                    // On the TV, the picture sits inside the tube: the bezel's shadow, scan lines and glass.
                    if !expanded { CRTGlass().allowsHitTesting(false) }
                }
                .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : rect.height * 0.02))
                .offset(x: rect.minX, y: rect.minY)
                .opacity(expanded || visible && !book ? 1 : 0)
                .allowsHitTesting(expanded || visible && !book && model.spot == .tv)
            if visible, !expanded, !book {
                marks(rect)
            }
        case .saved:
            // The expanded player shows the video itself. The 3D TV plays it through the film.
            player()
                .frame(width: rect.width, height: rect.height)
                .overlay(alignment: .bottom) {
                    if expanded {
                        LyricsOverlay(store: lyrics, position: deck.position)
                    }
                }
                .offset(x: rect.minX, y: rect.minY)
                .opacity(expanded ? 1 : 0)
                .allowsHitTesting(false)
            if visible, !expanded, !book {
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
            // Let the book extend past the bezel on small TVs so the song list stays readable.
            let width = min(size.width - 180, (size.height - 124) * 16 / 9)
            let bookSize = CGSize(width: width, height: width * 9 / 16)
            Color.black.opacity(0.66)
                .onTapGesture { model.bookOpen = false }
            songBook(bookSize)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(KTV.gold.opacity(0.65)))
                .shadow(color: .black.opacity(0.7), radius: 18)
                .position(x: min(size.width / 2, size.width - 156 - width / 2), y: size.height / 2)
                .transition(.opacity)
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
        if let rect = model.machine, !model.videoExpanded, !model.bookOpen {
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

    private func paintAmp() {
        guard model.photos == nil else { return }
        let renderer = ImageRenderer(content: AmpFaceplate(room: room, pairingCode: nil, printing: true))
        renderer.scale = 2
        if let image = renderer.cgImage { model.scene.setAmpFace(image) }
    }

    @ViewBuilder private func ampOverlay(size: CGSize) -> some View {
        if model.spot == .speaker, model.arrived == .speaker {
            if let rect = model.amp {
                AmpFaceplate(room: room, pairingCode: room.pairingCode)
                    .scaleEffect(x: rect.width / AmpLayout.width, y: rect.height / AmpLayout.height,
                                 anchor: .topLeading)
                    .frame(width: rect.width, height: rect.height, alignment: .topLeading)
                    .offset(x: rect.minX, y: rect.minY)
                    .transition(.opacity)
            } else if model.photos != nil {
                AmpFaceplate(room: room, pairingCode: room.pairingCode, printing: true)
                    .scaleEffect(min(size.width / AmpLayout.width, size.height / 640))
                    .position(x: size.width / 2, y: size.height / 2)
            }
        }
    }

    private func menus(size: CGSize) -> some View {
        VStack {
            HStack {
                if model.spot != .room {
                    viewButton(RoomSpot.room.title, icon: "chevron.left") { tapped(.room) }
                    if model.spot == .tv, !model.bookOpen {
                        viewButton(tr("點歌", "Songs"), icon: "music.note.list") { model.openBook(.mine) }
                        viewButton(tr("配對與混音", "Pair & mix"), icon: "dial.medium") { tapped(.speaker) }
                    }
                }
                Spacer()
                if videoMode == .playing || videoMode == .paused {
                    viewButton(tr("放大播放", "Expand video"), icon: "arrow.up.left.and.arrow.down.right") {
                        model.expandVideo()
                    }
                    .help(tr("全螢幕播放，按 Esc 或「回到電視」回來", "Fill the window; press Esc or Back to TV to return"))
                }
                LanguageSwitch()
            }
            Spacer()
            if hasTimeline, model.spot == .room, model.arrived == .room {
                TrackTransport(deck: deck)
                    .id(deck.sourceURL)
                    .frame(maxWidth: min(840, size.width * 0.8))
            }
            if model.spot == .room {
                HStack(spacing: 12) {
                    roomButton(tr("點歌", "Pick a song"), icon: "music.note.list", primary: true) {
                        model.openBook(.mine)
                    }
                    roomButton(RoomSpot.tv.title, icon: "tv") { tapped(.tv) }
                    roomButton(tr("配對與混音", "Pair & mix"), icon: "dial.medium") { tapped(.speaker) }
                }
            }
        }
        .padding(14)
        .frame(width: size.width, height: size.height)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.spot)
    }

    /// Over a big video: one button back to the TV, plus play/pause for saved songs.
    private var expandedControls: some View {
        VStack {
            HStack(spacing: 10) {
                Spacer()
                if hasTimeline {
                    viewButton(deck.isPlaying ? tr("暫停", "Pause") : tr("播放", "Play"),
                               icon: deck.isPlaying ? "pause.fill" : "play.fill") { deck.toggle() }
                }
                viewButton(tr("回到電視", "Back to TV"), icon: "arrow.down.right.and.arrow.up.left") {
                    model.revealTV()
                }
                .help(tr("或按 Esc", "Or press Esc"))
            }
            Spacer()
        }
        .padding(18)
        .onHover { inside in if inside { model.showControls() } }
    }

    private func viewButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(KTVType.key(15))
                .padding(.horizontal, 14).frame(height: 34)
                .background(KTV.navy.opacity(0.91), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(KTV.gold.opacity(0.65)))
        }
        .buttonStyle(.plain)
    }

    private func roomButton(_ title: String, icon: String, primary: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(KTVType.key(16))
                .padding(.horizontal, 21).frame(height: 40)
                .foregroundStyle(primary ? Color.black : Palette.ink)
                .background(primary ? KTV.yellow : KTV.navy.opacity(0.92), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(KTV.gold.opacity(0.75)))
        }
        .buttonStyle(.plain)
    }

    /// Keys that work from anywhere: ⌘F for the song book, ⌘1 to ⌘3 for the room, the TV and the amp.
    private var shortcuts: some View {
        ZStack {
            if model.videoExpanded {
                Button(tr("回到電視", "Back to TV")) { model.revealTV() }
                    .keyboardShortcut(.cancelAction)
                if hasTimeline {
                    Button(tr("播放或暫停", "Play or pause")) { deck.toggle() }
                        .keyboardShortcut(.space, modifiers: [])
                }
            }
            Button(tr("點歌", "Song book")) {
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

}

/// The glass of an old TV tube over what the song machine draws: fine scan lines, darker corners, a soft glare,
/// and the shadow the bezel casts onto the glass set back inside it.
struct CRTGlass: View {
    var body: some View {
        ZStack {
            GeometryReader { proxy in
                let size = proxy.size
                ZStack {
                    LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: size.height * 0.2)
                        .frame(maxHeight: .infinity, alignment: .top)
                    LinearGradient(colors: [.black.opacity(0.3), .clear], startPoint: .bottom, endPoint: .top)
                        .frame(height: size.height * 0.1)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                    LinearGradient(colors: [.black.opacity(0.38), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: size.width * 0.06)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    LinearGradient(colors: [.black.opacity(0.38), .clear], startPoint: .trailing, endPoint: .leading)
                        .frame(width: size.width * 0.06)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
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
        model.stageView = view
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
    let coveredByVideo: Bool
    let levels: [SpeakerKnob: Double]
    let pulse: Double
    let setLevel: (SpeakerKnob, Double) -> Void
    let tap: (RoomSpot?) -> Void
    let songBook: () -> Void
    let escape: () -> Void

    func makeNSView(context: Context) -> FilmRoomView {
        let view = FilmRoomView(room: model.scene)
        model.stageView = view
        return view
    }

    func updateNSView(_ view: FilmRoomView, context: Context) {
        let levels = levels
        view.coveredByVideo = coveredByVideo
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
