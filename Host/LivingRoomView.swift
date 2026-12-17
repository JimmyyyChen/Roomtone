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
        scene.onJoinStandRect = { [weak self] rect in self?.joinStandRect = rect }
        scene.onPartySwitchRect = { [weak self] rect in self?.partySwitchRect = rect }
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
    @Published private(set) var joinStandRect: CGRect?
    @Published private(set) var partySwitchRect: CGRect?
    @Published var colorfulLights = false {
        didSet { if photos == nil { scene.setPartySwitch(colorfulLights) } }
    }
    /// Current knob, retained briefly after a scroll gesture.
    @Published private(set) var turning: SpeakerKnob?
    /// The video fills the stage. Mouse motion reveals the TV without switching Spaces.
    @Published private(set) var videoExpanded = false
    /// While the video fills the stage, moving the mouse shows a "Back to TV" button for a few seconds.
    /// The video stays big until that button (or Esc) is used.
    @Published private(set) var controlsShown = false
    @Published var joinOpen = false {
        didSet {
            if joinOpen { idle?.cancel() } else { scheduleExpansion() }
        }
    }
    var hoveringJoinCode = false {
        didSet { scheduleExpansion() }
    }
    /// A panel over the big video is open (such as Up next), so its controls stay up.
    var holdControls = false {
        didSet { if !holdControls { showControls() } }
    }
    /// The progress bar under a song on the TV (or in the room) shows while the mouse moves, and hides when it rests.
    @Published private(set) var barShown = true
    /// The mouse is on the progress bar, so it stays.
    var holdBar = false {
        didSet { if !holdBar { nudgeBar() } }
    }
    /// The mouse is on the TV's screen while a song plays: it says a click fills the window.
    @Published var hoveringTV = false
    private var hideBar: DispatchWorkItem?
    /// The user went back to the TV on purpose: don't make the video big again until they ask or a new song starts.
    private var stayAtTV = false
    private var roomPinned = false
    private var hideControls: DispatchWorkItem?
    enum VideoMode { case absent, away, paused, playing }
    private var videoMode = VideoMode.absent
    weak var stageView: NSView?
    private var requestedFullScreen = false
    private var restoreWindow: DispatchWorkItem?
    /// The song book (點歌): My songs, a YouTube search and the songs in line, shown on the TV.
    @Published var bookOpen = false
    @Published var bookTab = SongBookTab.mine
    /// The printed manual, open over the room.
    @Published var manualOpen = false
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
        if next == .tv { roomPinned = false }
        guard next != spot else { return }
        leaveTV()
        spot = next
        if photos == nil { scene.go(to: next, animated: true) } else { arrived = next }
    }

    func stayInRoom() {
        roomPinned = true
        go(.room)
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
            if turning == nil, spot == .room, !roomPinned { go(.tv) }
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
            hoveringTV = false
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
        nudgeBar()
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
        guard mode == .playing, !videoExpanded, !stayAtTV, !joinOpen, !hoveringJoinCode else { return }
        if requestedFullScreen {
            scheduleExpansion()
        } else {
            expandVideo()
        }
    }

    func expandVideo() {
        guard videoMode == .playing || videoMode == .paused else { return }
        idle?.cancel()
        if joinOpen || hoveringJoinCode || NSEvent.pressedMouseButtons != 0 || stageView?.window?.attachedSheet != nil {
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
    /// On the TV, the progress bar comes up for a moment.
    func pointerMoved() {
        if videoExpanded {
            showControls()
        } else {
            nudgeBar()
            scheduleExpansion()
        }
    }

    /// Shows the progress bar, and hides it again once the mouse has rested a few seconds.
    func nudgeBar() {
        if !barShown { barShown = true }
        hideBar?.cancel()
        let later = DispatchWorkItem { [weak self] in
            guard let self, !holdBar else { return }
            barShown = false
        }
        hideBar = later
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: later)
    }

    func showControls() {
        guard videoExpanded else { return }
        controlsShown = true
        hideControls?.cancel()
        let later = DispatchWorkItem { [weak self] in
            guard let self, videoExpanded, !holdControls else { return }
            controlsShown = false
            if stageView?.window?.isKeyWindow == true { NSCursor.setHiddenUntilMouseMoves(true) }
        }
        hideControls = later
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: later)
    }

    private func scheduleExpansion() {
        idle?.cancel()
        guard videoMode == .playing, !joinOpen, !hoveringJoinCode, !videoExpanded, !stayAtTV else { return }
        let later = DispatchWorkItem { [weak self] in self?.expandVideo() }
        idle = later
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: later)
    }
}

/// The whole Mac window: a 3D living room set up like a 2000s Taiwanese KTV room. The TV is the song machine's
/// screen (點歌 pages, the welcome screen, 下一首), a KTV button panel sits under it, and the amp's faceplate
/// sets the mic. Music videos fill the stage while the pointer is still.
struct LivingRoomStage<Player: View, Book: View, Idle: View>: View {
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
    /// The song machine's 公播 screen, for a TV of the given size, while no song is on.
    @ViewBuilder let standby: (CGSize) -> Idle
    @ObservedObject var model = LivingRoomModel.shared

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Up next, open over the big video.
    @State private var queueOpen = false
    @State private var dockHovered = false
    @State private var qrHovered = false

    private var keepFullScreenControls: Bool { queueOpen || dockHovered || qrHovered || model.joinOpen }

    private var compactCodeShown: Bool {
        guard room.pairingCode != nil, !model.joinOpen else { return false }
        if model.videoExpanded { return model.controlsShown }
        return model.photos != nil && model.spot == .tv && model.arrived == .tv && !model.bookOpen
            && (!isPlaying || model.barShown || qrHovered)
    }

    private var videoMode: LivingRoomModel.VideoMode {
        guard hasVideo, !opening, !noteIsProblem else { return .absent }
        guard model.spot == .tv, model.arrived == .tv, model.screen != nil, !model.bookOpen else { return .away }
        return isPlaying ? .playing : .paused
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
                                         pairingCode: room.pairingCode, webAvailable: room.webRemoteURL != nil,
                                         chinese: AppLanguage.shared.chinese, showStandCode: !model.joinOpen,
                                         setLevel: { knob, value in room.setLevel(knob.control, value) },
                                         tap: tapped, songBook: { model.openBook(.mine) },
                                         manual: { model.manualOpen = true }, escape: { tapped(nil) })
                }
                // Film: lift the blacks a little toward warm brown.
                Color(red: 0.22, green: 0.13, blue: 0.08).opacity(0.05)
                    .allowsHitTesting(false)
                // The room goes dark behind a song that fills the window.
                Color.black
                    .opacity(model.videoExpanded ? 1 : 0)
                    .allowsHitTesting(model.videoExpanded)
                if videoMode == .playing || videoMode == .paused, model.spot == .tv, model.arrived == .tv,
                   !model.videoExpanded, !model.bookOpen, let screen = model.screen {
                    // Under the screen's own layer, so the lyrics on it can still be dragged.
                    tvClickTarget(screen)
                }
                screenOverlay(size: size)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: model.videoExpanded)
                machineOverlay
                if hasTimeline, model.spot == .tv, model.arrived == .tv,
                   !model.videoExpanded, let screen = model.screen {
                    // On the TV's screen, just above the 下一首 ticker, like the song machine's own on-screen bar.
                    let k = KTVScreenMarks.scale(for: screen.size)
                    hidingBar(TrackTransport(deck: deck).id(deck.sourceURL).frame(width: screen.width * 0.86))
                        .position(x: screen.midX,
                                  y: screen.maxY - KTVScreenMarks.tickerHeight(k) - 8 * k - TrackTransport.height / 2)
                }
                ampOverlay(size: size)
                if !model.videoExpanded {
                    menus(size: size)
                    if model.spot == .room, model.arrived == .room, let lightSwitch = model.partySwitchRect {
                        partySwitchTarget(lightSwitch)
                    }
                }
                if model.videoExpanded, model.controlsShown {
                    expandedControls
                        .transition(.opacity)
                } else if model.videoExpanded, hasTimeline, deck.isPlaying,
                          (1...10).contains(deck.duration - deck.position),
                          room.remoteNotice == nil, let nextTitle = room.songTitle(room.songs.upcoming.first) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tr("下一首", "UP NEXT")).font(KTVType.key(11)).foregroundStyle(KTV.vfd)
                        Text(nextTitle).font(KTVType.key(16)).foregroundStyle(Palette.ink).lineLimit(2)
                    }
                    .padding(12)
                    .frame(maxWidth: 360, alignment: .leading)
                    .background { consolePlate }
                    .padding(18)
                    .allowsHitTesting(false)
                }
                if compactCodeShown {
                    compactJoinCode
                        .padding(.top, model.videoExpanded ? 18 : 58)
                        .padding(.trailing, 16)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .transition(.opacity)
                }
                remoteNotice(size: size)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: room.remoteNotice)
                // 乾杯 from a phone (or the beers on the table): glasses clink over whatever is showing.
                CheersOverlay()
                    .allowsHitTesting(false)
                if model.joinOpen {
                    joinPanel
                        .padding(.top, 60).padding(.trailing, 18)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .transition(.opacity)
                }
                shortcuts
                if model.manualOpen {
                    ManualBook { model.manualOpen = false }
                }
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
        .onChange(of: keepFullScreenControls, initial: true) { _, held in model.holdControls = held }
        .onChange(of: model.videoExpanded) { _, expanded in
            if !expanded {
                queueOpen = false
                dockHovered = false
            }
            NSCursor.setHiddenUntilMouseMoves(expanded && !model.joinOpen && model.stageView?.window?.isKeyWindow == true)
        }
        .onChange(of: deck.position) { model.video.follow(position: deck.position, playing: deck.isPlaying) }
        .onChange(of: deck.isPlaying) { model.video.follow(position: deck.position, playing: deck.isPlaying) }
        .onDisappear {
            model.hoveringJoinCode = false
            model.joinOpen = false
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

    /// The progress bar comes up while the mouse moves, and stays while it's paused or the mouse is on it.
    /// It only fades, so the space bar still plays and pauses.
    private func hidingBar<Bar: View>(_ bar: Bar) -> some View {
        let visible = model.barShown || !deck.isPlaying
        return bar
            .onHover { model.holdBar = $0 }
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: visible)
    }

    /// The TV's screen is the button that fills the window. While the mouse moves over it, it says so.
    private func tvClickTarget(_ screen: CGRect) -> some View {
        let k = KTVScreenMarks.scale(for: screen.size)
        let hint = model.hoveringTV && model.barShown
        return Color.clear
            .contentShape(Rectangle())
            .frame(width: screen.width, height: screen.height)
            .overlay {
                HStack(spacing: 8 * k) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 13 * k, weight: .heavy))
                    Text(tr("點擊放大播放", "CLICK TO FILL THE SCREEN"))
                        .font(.system(size: 15 * k, weight: .heavy, design: .monospaced))
                }
                .foregroundStyle(KTV.osdGreen)
                .shadow(color: .black, radius: 0, x: 1.5 * k, y: 1.5 * k)
                .padding(.horizontal, 14 * k)
                .padding(.vertical, 7 * k)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4 * k))
                .opacity(hint ? 1 : 0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: hint)
                .allowsHitTesting(false)
            }
            .position(x: screen.midX, y: screen.midY)
            .onHover { model.hoveringTV = $0 }
            .onTapGesture { model.expandVideo() }
            .pointerStyle(.link)
            .accessibilityElement()
            .accessibilityLabel(tr("放大播放", "Fill the screen"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.expandVideo() }
    }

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
                onTube(rect) { standby(rect.size) }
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
                .allowsHitTesting(expanded)
            if visible, !expanded, !book {
                marks(rect)
            }
        case .saved:
            // The expanded player shows the video itself. The 3D TV plays it through the film.
            player()
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .opacity(expanded ? 1 : 0)
                .allowsHitTesting(false)
            if expanded {
                LyricsOverlay(store: lyrics, position: deck.position, adjustable: true, stageContrast: true,
                              displayScale: min(1.65, max(0.9, size.height / 560)),
                              tap: { model.showControls() })
                    .frame(maxWidth: min(960, size.width - 36))
                    .padding(.bottom, hasTimeline ? 115 : 70)
                    .frame(width: rect.width, height: rect.height, alignment: .bottom)
                    .offset(x: rect.minX, y: rect.minY)
            }
            if visible, !expanded, !book {
                ZStack(alignment: .bottom) {
                    Color.clear.allowsHitTesting(false)
                    LyricsOverlay(store: lyrics, position: deck.position, adjustable: model.spot == .tv,
                                  displayScale: min(1.1, max(0.42, rect.height / 390)),
                                  tap: { model.expandVideo() }, tapHint: tr("點一下放大播放", "Click to fill the screen"))
                        .frame(maxWidth: rect.width * 0.94)
                        .padding(.bottom, hasTimeline && model.spot == .tv
                                 // Clear the on-screen progress bar and the ticker under it.
                                 ? KTVScreenMarks.tickerHeight(KTVScreenMarks.scale(for: rect.size))
                                    + TrackTransport.height + 14 * KTVScreenMarks.scale(for: rect.size)
                                 : rect.height * 0.07)
                    if opening {
                        ProgressView().controlSize(.large)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                marks(rect)
            }
        }
        if book, !expanded {
            // The song book is the song machine's own screen, so it lives on the TV's tube.
            onTube(rect) { songBook(rect.size) }
        }
    }

    /// The song machine's tags and ticker over the song on the TV.
    private func marks(_ rect: CGRect) -> some View {
        KTVScreenMarks(deck: deck, tv: tv, size: rect.size, nextTitle: room.songTitle(room.songs.upcoming.first),
                       problem: noteIsProblem ? note : nil, opening: opening)
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .allowsHitTesting(false)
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
                         nextTitle: room.songTitle(room.songs.upcoming.first), next: next)
    }

    /// The song machine's front, live, laid exactly over the 3D machine while the camera is at the TV.
    @ViewBuilder
    private var machineOverlay: some View {
        if let rect = model.machine, !model.videoExpanded {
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
                AmpFaceplate(room: room, pairingCode: model.joinOpen ? nil : room.pairingCode)
                    .scaleEffect(x: rect.width / AmpLayout.width, y: rect.height / AmpLayout.height,
                                 anchor: .topLeading)
                    .frame(width: rect.width, height: rect.height, alignment: .topLeading)
                    .offset(x: rect.minX, y: rect.minY)
                    .transition(.opacity)
            } else if model.photos != nil {
                AmpFaceplate(room: room, pairingCode: model.joinOpen ? nil : room.pairingCode, printing: true)
                    .scaleEffect(min(size.width / AmpLayout.width, size.height / 640))
                    .position(x: size.width / 2, y: size.height / 2)
            }
        }
    }

    private func menus(size: CGSize) -> some View {
        VStack {
            HStack {
                if model.spot == .speaker {
                    viewButton(RoomSpot.room.title, icon: "chevron.left") { tapped(.room) }
                }
                Spacer()
                if !compactCodeShown, (model.spot == .speaker || model.joinStandRect == nil || model.joinOpen) {
                    joinButton
                }
                LanguageSwitch()
            }
            Spacer()
            if hasTimeline, model.spot == .room, model.arrived == .room {
                hidingBar(TrackTransport(deck: deck).id(deck.sourceURL).frame(maxWidth: min(840, size.width * 0.8)))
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

    private var joinButton: some View {
        viewButton(tr("加入包廂", "Join room"), icon: "qrcode", lit: model.joinOpen) {
            model.joinOpen.toggle()
            if model.joinOpen { model.showControls() }
        }
    }

    private var compactJoinCode: some View {
        Button {
            model.joinOpen = true
        } label: {
            PairingBadge(room: room, side: 96, compact: true)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .accessibilityLabel(tr("加入包廂 QR Code", "Join room QR code"))
        .help(tr("相機開啟網頁遙控，Roomtone Mic 掃描配對。按一下放大。", "Scan from the camera for the remote or from Roomtone Mic to pair. Click to enlarge."))
        .onHover { over in
            qrHovered = over
            model.hoveringJoinCode = over
            if over && model.videoExpanded { model.showControls() }
        }
        .onDisappear {
            qrHovered = false
            model.hoveringJoinCode = false
        }
    }

    private func partySwitchTarget(_ rect: CGRect) -> some View {
        Button { model.colorfulLights.toggle() } label: {
            Color.clear
                .frame(width: max(44, rect.width), height: max(44, rect.height))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .position(x: rect.midX, y: rect.midY)
        .pointerStyle(.link)
        .accessibilityLabel(tr("彩燈開關", "Color lights switch"))
        .accessibilityValue(model.colorfulLights ? tr("彩燈開啟", "Color lights on") : tr("暖光", "Warm light"))
        .help(model.colorfulLights ? tr("切回暖光", "Switch to warm light") : tr("開啟彩燈", "Turn on color lights"))
    }

    private var joinPanel: some View {
        VStack(spacing: 12) {
            HStack {
                Label(tr("加入包廂", "Join room"), systemImage: "qrcode")
                    .font(KTVType.key(16))
                Spacer()
                viewButton(tr("完成", "Done"), icon: "xmark") { model.joinOpen = false }
            }
            PairingBadge(room: room, side: 174, embedded: true)
            Text(tr("手機和 Mac 請連同一個 Wi-Fi", "Connect your phone and Mac to the same Wi-Fi"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.ink.opacity(0.8))
                .multilineTextAlignment(.center)
            viewButton(tr("說明書：怎麼連上", "Manual: how to connect"), icon: "book.closed") {
                model.joinOpen = false
                model.manualOpen = true
            }
        }
        .padding(14)
        .frame(width: 320)
        .foregroundStyle(Palette.ink)
        .background { consolePlate }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("加入包廂", "Join room"))
    }

    /// Over the full-screen video: one see-through bar at the bottom, in the TV's own on-screen style.
    /// The transport sits on top; every key is in one row below it. Queue and playback settings open above the bar.
    private var expandedControls: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            if queueOpen {
                fullScreenQueue.transition(.opacity)
            }
            VStack(spacing: 8) {
                if hasTimeline {
                    TrackTransport(deck: deck, prominent: true, glass: true).id(deck.sourceURL)
                }
                HStack(spacing: 8) {
                    osdKey(tr("回到電視", "Back to TV"), icon: "arrow.down.right.and.arrow.up.left") { model.revealTV() }
                        .help(tr("或按 Esc", "Or press Esc"))
                    osdKey(tr("待播 \(room.songs.upcoming.count)", "Queue \(room.songs.upcoming.count)"),
                           icon: "list.bullet", lit: queueOpen) {
                        queueOpen.toggle()
                    }
                    if let next = room.songs.upcoming.first {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tr("下一首", "UP NEXT"))
                                .font(KTVType.key(10)).foregroundStyle(KTV.osdGreen)
                            Text(room.songTitle(next) ?? "")
                                .font(KTVType.key(13)).lineLimit(1)
                        }
                        .shadow(color: .black, radius: 0, x: 1, y: 1)
                        .layoutPriority(1)
                        osdKey(tr("切歌", "Skip"), icon: "forward.end.fill") { room.advanceSong(expected: next.id) }
                            .accessibilityHint(room.songTitle(next) ?? "")
                    } else {
                        Text(tr("待播清單是空的", "Queue is empty"))
                            .font(KTVType.key(12))
                            .shadow(color: .black, radius: 0, x: 1, y: 1)
                            .opacity(0.8)
                    }
                    Spacer(minLength: 6)
                    if !compactCodeShown {
                        osdKey(tr("加入包廂", "Join room"), icon: "qrcode", lit: model.joinOpen) {
                            model.joinOpen.toggle()
                            if model.joinOpen { model.showControls() }
                        }
                    }
                }
                // Key, vocals and lyrics, always out below: no settings key to open first.
                if hasTimeline || !lyrics.tracks.isEmpty {
                    playbackSettings.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(8)
            .frame(maxWidth: 900)
            .foregroundStyle(.white)
            .background { osdPlate }
            .onHover { dockHovered = $0 }
        }
        .padding(18)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: queueOpen)
    }

    /// A key on the TV's on-screen menu, the same as the song book's.
    private func osdKey(_ title: String, icon: String?, lit: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if let icon { Label(title, systemImage: icon) } else { Text(title) }
        }
        .buttonStyle(KTVScreenButton(lit: lit, size: 14))
    }

    /// What the full-screen controls sit on: dark glass with a thin gold edge, so the video shows through.
    private var osdPlate: some View {
        RoundedRectangle(cornerRadius: 9)
            .fill(Color(red: 0.02, green: 0.06, blue: 0.07).opacity(0.45))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(KTV.gold.opacity(0.45)))
    }

    private var consolePlate: some View {
        RoundedRectangle(cornerRadius: 9)
            .fill(KTV.navy.opacity(0.96))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(KTV.gold.opacity(0.65)))
            .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
    }

    private var playbackSettings: some View {
        HStack(spacing: 8) {
            if hasTimeline {
                HStack(spacing: 8) {
                    osdKey(tr("降 ♭", "Key −"), icon: nil) { deck.setKey(deck.semitones - 1) }
                        .disabled(deck.semitones == LocalTrackDeck.keyRange.lowerBound)
                    VFDText(text: deck.semitones == 0 ? tr("原調", "Key 0") : String(format: "%+d", deck.semitones), size: 14)
                        .frame(minWidth: 46)
                    osdKey(tr("升 ♯", "Key +"), icon: nil) { deck.setKey(deck.semitones + 1) }
                        .disabled(deck.semitones == LocalTrackDeck.keyRange.upperBound)
                    let instrumental = deck.version != .original || deck.wantedVersion != nil
                    osdKey(instrumental ? tr("伴唱", "Karaoke") : tr("原唱", "Vocals"), icon: "music.mic",
                               lit: instrumental) { room.perform(.control(.vocals)) }
                        .disabled(deck.sourceURL == nil)
                }
            }
            if hasTimeline && !lyrics.tracks.isEmpty {
                Rectangle().fill(KTV.gold.opacity(0.4)).frame(width: 1, height: 24).padding(.horizontal, 4)
            }
            if !lyrics.tracks.isEmpty {
                HStack(spacing: 8) {
                    osdKey(tr("歌詞", "Lyrics"), icon: "captions.bubble", lit: lyrics.shown) { lyrics.shown.toggle() }
                    osdKey("A−", icon: nil) { lyrics.resize(-1) }
                        .disabled(lyrics.size <= LyricsStore.sizeRange.lowerBound)
                        .accessibilityLabel(tr("縮小歌詞", "Smaller lyrics"))
                    osdKey("A+", icon: nil) { lyrics.resize(1) }
                        .disabled(lyrics.size >= LyricsStore.sizeRange.upperBound)
                        .accessibilityLabel(tr("放大歌詞", "Larger lyrics"))
                }
            }
        }
    }

    /// Up next over the big video: 插播 moves a song to the front, 刪除 takes it out.
    private var fullScreenQueue: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                OutlinedText(tr("待播清單", "Up next"), size: 16, color: KTV.yellow)
                Spacer()
                Button(tr("點歌 ▸", "Pick a song ▸")) {
                    queueOpen = false
                    model.revealTV()
                    model.openBook(.mine)
                }
                .buttonStyle(KTVScreenButton(size: 13))
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            Rectangle().fill(KTV.gold.opacity(0.5)).frame(height: 1)
            if room.songs.upcoming.isEmpty {
                Text(tr("待播清單是空的。", "Nothing in line yet."))
                    .font(KTVType.key(14))
                    .foregroundStyle(Palette.ink.opacity(0.7))
                    .padding(12)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(room.songs.upcoming.enumerated()), id: \.element.id) { index, entry in
                            HStack(spacing: 8) {
                                Text("\(index + 1)")
                                    .font(.system(size: 14, weight: .heavy, design: .monospaced))
                                    .foregroundStyle(KTV.osdGreen)
                                    .frame(width: 24, alignment: .trailing)
                                Text(room.songTitle(entry) ?? "")
                                    .font(KTVType.key(14))
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                if index > 0 {
                                    Button(tr("插播", "Next")) { room.moveSongToFront(entry.id) }
                                        .buttonStyle(KTVScreenButton(size: 12))
                                        .help(tr("移到下一首", "Move it to play next"))
                                }
                                Button(tr("刪除", "Remove")) { room.removeSong(entry.id) }
                                    .buttonStyle(KTVScreenButton(size: 12))
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                        }
                    }
                }
                .frame(maxHeight: 230)
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black, radius: 0, x: 1, y: 1)
        .frame(width: 460)
        .background(Color(red: 0.02, green: 0.06, blue: 0.07).opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(KTV.gold.opacity(0.5)))
    }

    /// What the phone's remote just did, in an old TV's green on-screen text: on the TV's screen, over the big video,
    /// or at the top of the room when the TV is out of view.
    @ViewBuilder
    private func remoteNotice(size: CGSize) -> some View {
        if let notice = room.remoteNotice {
            if model.videoExpanded {
                RemoteOSD(notice: notice, scale: 1.25)
                    .padding(.top, 26).padding(.leading, 30)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .allowsHitTesting(false)
                    .id(notice.id)
                    .transition(.opacity)
            } else if model.spot == .tv, let screen = model.screen, !model.bookOpen {
                let k = KTVScreenMarks.scale(for: screen.size)
                RemoteOSD(notice: notice, scale: k * 0.9)
                    .padding(.top, 9 * k).padding(.trailing, 12 * k)
                    .frame(width: screen.width, height: screen.height, alignment: .topTrailing)
                    .offset(x: screen.minX, y: screen.minY)
                    .allowsHitTesting(false)
                    .id(notice.id)
                    .transition(.opacity)
            } else {
                RemoteOSD(notice: notice, scale: 1)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(KTV.osdGreen.opacity(0.35)))
                    .padding(.top, 58)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .allowsHitTesting(false)
                    .id(notice.id)
                    .transition(.opacity)
            }
        }
    }

    private func viewButton(_ title: String, icon: String?, lit: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let icon { Label(title, systemImage: icon) } else { Text(title) }
            }
            .font(KTVType.key(15))
            .foregroundStyle(lit ? Color.black : Palette.ink)
            .padding(.horizontal, 14).frame(height: 34)
            .background(lit ? KTV.yellow.opacity(0.95) : KTV.navy.opacity(0.91), in: RoundedRectangle(cornerRadius: 7))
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
            if model.joinOpen || model.videoExpanded {
                Button(tr("返回", "Back")) {
                    if model.joinOpen { model.joinOpen = false } else { model.revealTV() }
                }
                .keyboardShortcut(.cancelAction)
            }
            Button(tr("加入包廂", "Join room")) {
                model.joinOpen.toggle()
                if model.joinOpen { model.showControls() }
            }
            .keyboardShortcut("j", modifiers: .command)
            if model.photos == nil {
                Button(tr("切換彩燈", "Toggle color lights")) { model.colorfulLights.toggle() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
            }
            if model.videoExpanded {
                if hasTimeline {
                    Button(tr("播放或暫停", "Play or pause")) { deck.toggle() }
                        .keyboardShortcut(.space, modifiers: [])
                }
            }
            Button(tr("點歌", "Song book")) {
                if model.bookOpen { model.bookOpen = false } else { model.openBook(.mine) }
            }
            .keyboardShortcut("f", modifiers: .command)
            // ⌘+ / ⌘− / ⌘0: lyric size.
            Button(tr("歌詞放大", "Bigger lyrics")) { lyrics.resize(1) }
                .keyboardShortcut("=", modifiers: .command)
            Button(tr("歌詞縮小", "Smaller lyrics")) { lyrics.resize(-1) }
                .keyboardShortcut("-", modifiers: .command)
            Button(tr("歌詞大小還原", "Normal lyrics size")) { lyrics.size = 1 }
                .keyboardShortcut("0", modifiers: .command)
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

/// What the phone's remote just did, like the green text an old TV or VCR flashes in the corner.
struct RemoteOSD: View {
    let notice: RoomHost.RemoteNotice
    let scale: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 4 * scale) {
            HStack(spacing: 7 * scale) {
                Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                    .font(.system(size: 15 * scale, weight: .bold))
                Text(notice.text)
                    .font(.system(size: 22 * scale, weight: .heavy, design: .monospaced))
                    .tracking(1.5 * scale)
            }
            .foregroundStyle(KTV.osdGreen)
            if let detail = notice.detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 15 * scale, weight: .heavy, design: .monospaced))
                    .foregroundStyle(KTV.osdYellow)
                    .lineLimit(1)
                    .frame(maxWidth: 420 * scale, alignment: .leading)
            }
        }
        .shadow(color: .black, radius: 0, x: 2 * scale, y: 2 * scale)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(notice.text + " " + (notice.detail ?? ""))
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
    let pairingCode: NSImage?
    let webAvailable: Bool
    let chinese: Bool
    let showStandCode: Bool
    let setLevel: (SpeakerKnob, Double) -> Void
    let tap: (RoomSpot?) -> Void
    let songBook: () -> Void
    let manual: () -> Void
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
        view.onManual = manual
        view.onEscape = escape
        view.onTurning = { [model] knob in model.touch(knob) }
        model.scene.setKnobs(levels)
        model.scene.setPulse(pulse)
        model.scene.setJoinStand(code: pairingCode, chinese: chinese, hasWeb: webAvailable, uncovered: showStandCode)
    }

    static func dismantleNSView(_ view: FilmRoomView, coordinator: ()) {
        view.stop()
    }
}
