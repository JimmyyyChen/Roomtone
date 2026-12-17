import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct RoomtoneHostApp: App {
    @StateObject private var room = RoomHost()
    @StateObject private var deck = LocalTrackDeck()

    var body: some Scene {
        Window("Roomtone", id: "stage") {
            StageView(room: room, deck: deck)
                .preferredColorScheme(.dark)
                .task { room.start() }
        }
        .defaultSize(width: 1240, height: 780)
        .windowResizability(.contentMinSize)
        .commands {
            VoiceCommands(room: room)
            AVSyncCommands()
            CommandGroup(replacing: .help) {
                Button(tr("Roomtone 使用說明書", "Roomtone Manual")) { LivingRoomModel.shared.manualOpen = true }
                    .keyboardShortcut("?", modifiers: .command)
            }
        }

        Window(tr("音畫同步", "Picture and Sound Sync"), id: "avsync") {
            AVSyncCalibrationView()
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)

        Settings {
            SoundSettingsView(room: room)
                .preferredColorScheme(.dark)
        }
    }
}

// For people who know what they want: pick a sound, mute, or open the fine-tune settings
// from the menu bar without the side panel.
private struct VoiceCommands: Commands {
    @ObservedObject var room: RoomHost

    var body: some Commands {
        CommandMenu(tr("人聲", "Voice")) {
            Picker(tr("人聲音效", "Voice Sound"), selection: Binding(get: { room.voicePreset }, set: { room.setVoicePreset($0) })) {
                ForEach(VoicePreset.allCases) { sound in
                    Text(sound.title).tag(sound)
                }
            }
            .pickerStyle(.inline)
            Button(tr("重設迴音與殘響", "Reset Echo and Reverb")) { room.setVoicePreset(room.voicePreset) }
                .disabled(room.mixer[.echo] == room.voicePreset.echo && room.mixer[.reverb] == room.voicePreset.reverb)
            Divider()
            Toggle(tr("麥克風輸出靜音", "Mute Mic Output"), isOn: Binding(get: { room.muted }, set: { room.setLevel(.muteOutput, $0 ? 1 : 0) }))
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Divider()
            SettingsLink { Text(tr("迴音、殘響與降噪…", "Echo, Reverb, and Mic Cleanup…")) }
        }
    }
}

/// Keep notices off the amp, song list and expanded video.
private struct PlaybackNotice<Content: View>: View {
    @ObservedObject var model = LivingRoomModel.shared
    @ViewBuilder var content: () -> Content

    var body: some View {
        if model.spot == .tv && !model.bookOpen && !model.videoExpanded { content() }
    }
}

private struct StageView: View {
    /// What the stage shows: a saved song, with key and vocal controls, a song getting ready, or a YouTube video.
    enum NowPlaying: Equatable {
        case nothing
        /// Played from YouTube with its singer, only when you choose that after a download fails.
        case youtube(KaraokeQueue.Entry)
        /// Downloading, or having its singer removed. It plays by itself when it's ready.
        case preparing(PendingSong)
        case saved(SavedSong)
    }

    @ObservedObject var room: RoomHost
    @ObservedObject var deck: LocalTrackDeck
    private final class StageOptions: ObservableObject {
        @Published var nowPlaying = NowPlaying.nothing
        @Published var showFilePicker = false
        @Published var importError: String?
        @Published var songInput = ""
        @Published var showResults = false
        @Published var playback: YouTubePlayer.PlaybackState?
        @Published var playerError: String?
        @Published var localVideo: URL?
        @Published var opening: URL?
        /// The saved song that starts by itself once it opens.
        var autoplay: SavedSong.ID?
        /// The song "Find a 伴奏 version" is looking for a backing track for.
        @Published var backingFor: BackingSwap?
        /// Queued videos that started saving by themselves. Each is tried once, so one you stop isn't restarted.
        var autoSaved: Set<String> = []
        /// Songs you chose to sing as they are, with the singer, after Roomtone couldn't get them ready.
        var playAsIs: Set<String> = []
        /// What went wrong getting the song on stage ready. Roomtone asks what to do.
        @Published var problem: StageProblem?
        /// The problem you closed, so it isn't asked again until something changes.
        var dismissedProblem: StageProblem?
        /// The song whose "singer is on for now" notice you closed.
        @Published var noticeClosedFor: URL?
        /// Songs whose lyrics were looked up online this session.
        var lyricsLookups: Set<SavedSong.ID> = []
    }

    @StateObject private var options = StageOptions()
    @StateObject private var search = YouTubeSearch()
    @StateObject private var downloader = VideoDownloader()
    @StateObject private var lyrics = LyricsStore()
    @StateObject private var library = SongLibrary()
    /// Its own search, so looking for a backing track keeps the results of the main search.
    @StateObject private var backingSearch = YouTubeSearch()
    @ObservedObject private var remover = VocalRemover.shared

    var body: some View {
        // One view: the living room. Songs, the mixer and pairing all live in it.
        livingRoom
        .frame(minWidth: 900, minHeight: 560)
        .background(Palette.canvas)
        .foregroundStyle(Palette.ink)
        .onReceive(tickClock) { _ in deck.tick() }
        // Like a KTV machine: when a song ends, the next one in line starts.
        .onChange(of: deck.playedToEnd) { songEnded() }
        .onChange(of: options.playback) { _, state in if state == .ended { songEnded() } }
        .onReceive(stateClock) { _ in
            // The phone gets the lyrics of a saved song once, so it can drag them into line.
            var saved = false
            if case .saved = options.nowPlaying { saved = true }
            if room.lyricsID != (saved ? lyrics.sheetID : nil) { room.setLyrics(saved ? lyrics.sheet : nil) }
            room.setPlayerState(playerState)
        }
        .task {
            downloader.onSaved = { video, file in songSaved(video, file) }
            // The phone's song book lists My songs and can sing one now (插播).
            room.onPlaySaved = { id in
                if let song = library.songs.first(where: { $0.phoneID == id }) { playSaved(song) }
            }
            room.onControl = { control in remoteControl(control) }
            room.onLyricsTiming = { offset in lyrics.setTiming(offset) }
            // A remote in any phone's browser, for friends without the app.
            WebRemote.shared.start(room: room)
            // Apple Music and Spotify favorites, for the song books on the phone and the web remote.
            MusicFavorites.shared.watch { room.setFavorites($0, spotifyClientID: $1) }
            shareLibrary()
        }
        .onChange(of: library.songs) { _, _ in shareLibrary() }
        .onChange(of: remover.revision) { _, _ in shareLibrary() }
        .onChange(of: room.songs.current?.id, initial: true) { _, _ in currentSongChanged() }
        .onChange(of: room.songs.upcoming, initial: true) { _, _ in updateUpNext() }
        .onChange(of: library.songs) { _, _ in
            updateUpNext()
            checkStage()
        }
        .onChange(of: remover.revision) { _, _ in
            checkStage()
            if let audio = deck.sourceURL { alignLyrics(audio) }
        }
        .onChange(of: remover.failures) { _, _ in checkStage() }
        .onChange(of: downloader.downloads) { _, _ in checkStage() }
        .onChange(of: isStreaming, initial: true) { _, streaming in downloader.streaming = streaming }
        .onChange(of: room.mixer[.music], initial: true) { _, percent in
            deck.volume = Double(percent) / 100
        }
        .sheet(item: $options.backingFor) { swap in
            BackingTrackSheet(search: backingSearch, room: room, swap: swap,
                              use: { useBacking($0, for: swap) },
                              cancel: { options.backingFor = nil })
        }
        .alert(options.problem?.title ?? "", isPresented: Binding(
            get: { options.problem != nil },
            set: { shown in
                if !shown, let problem = options.problem {
                    options.dismissedProblem = problem
                    options.problem = nil
                }
            }), presenting: options.problem) { problem in
            problemButtons(problem)
            Button(tr("稍後再說", "Not now"), role: .cancel) {}
        } message: { problem in
            Text(problem.message)
        }
        .fileImporter(isPresented: $options.showFilePicker, allowedContentTypes: [.audio, .movie]) { result in
            switch result {
            case .success(let url):
                if let song = library.add(url) { playSaved(song) }
            case .failure(let error):
                options.importError = error.localizedDescription
            }
        }
    }

    // MARK: The phone's remote

    /// The song on stage, as the phone shows it.
    /// Kept across redraws: a timer made in `body` starts over each time the view redraws, so one slower than
    /// the redraws (the song's time moves 20 times a second) would never fire.
    @State private var tickClock = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()
    @State private var stateClock = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var playerState: PlayerState {
        var state = PlayerState()
        state.title = nowPlayingTitle
        state.bigVideo = LivingRoomModel.shared.videoExpanded
        if case .youtube = options.nowPlaying { state.vocals = .youtube }
        guard case .saved = options.nowPlaying, deck.duration > 0 else { return state }
        state.saved = true
        state.playing = deck.isPlaying
        state.position = Int(deck.position)
        state.duration = Int(deck.duration)
        state.semitones = deck.semitones
        state.karaoke = deck.version != .original || deck.wantedVersion != nil
        state.karaokePending = deck.version == .original && deck.wantedVersion != nil
        vocalsState(into: &state)
        state.lyricsAvailable = !lyrics.tracks.isEmpty
        state.lyricsShown = lyrics.shown && !lyrics.tracks.isEmpty
        state.lyricsSize = lyrics.size
        if let id = lyrics.sheetID {
            state.lyricsID = id
            state.lyricsOffset = lyrics.offset
            state.exactPosition = (deck.position * 10).rounded() / 10
        }
        return state
    }

    /// What the 原唱/伴唱 key can do, how far the karaoke version is, and why it can't when it can't.
    private func vocalsState(into state: inout PlayerState) {
        guard let source = deck.sourceURL else { return }
        if deck.playsAsIs { state.vocals = .backing; return }
        if deck.version != .original { state.vocals = .karaoke; return }
        if let wanted = deck.wantedVersion {
            state.vocals = .making
            if let running = remover.running, running.source == source, running.version == wanted {
                state.karaokePercent = Int(remover.progress * 100)
                state.karaokeMinutes = remover.secondsLeft.map { max(1, Int(($0 / 60).rounded(.up))) }
            } else {
                state.karaokeMinutes = Self.minutes(toMake: wanted, seconds: deck.duration)
            }
            return
        }
        if remover.isReady(.demucs, for: source) || remover.isReady(.roformer, for: source) { state.vocals = .vocals; return }
        if !VocalRemover.isInstalled { state.vocals = .unavailable; return }
        if let error = deck.versionError {
            state.vocals = .failed
            state.vocalsNote = error
            return
        }
        state.vocals = .notMade
        state.karaokeMinutes = Self.minutes(toMake: .demucs, seconds: deck.duration)
    }

    /// About how many minutes this Mac takes to make a karaoke version of a song this long.
    private static func minutes(toMake version: VocalVersion, seconds: Double) -> Int {
        max(1, Int(((seconds * VocalRemover.speed(for: version) + 15) / 60).rounded(.up)))
    }

    /// A key on the phone's remote.
    private func remoteControl(_ control: PlayerControl) {
        let model = LivingRoomModel.shared
        let saved: Bool = { if case .saved = options.nowPlaying { return deck.duration > 0 } else { return false } }()
        switch control {
        case .playPause: if saved { deck.toggle() }
        case .replay: if saved { deck.seek(to: 0) }
        case .back10: if saved { deck.seek(to: max(0, deck.position - 10)) }
        case .forward10: if saved { deck.seek(to: min(deck.duration - 1, deck.position + 10)) }
        case .keyDown: if saved { deck.setKey(deck.semitones - 1) }
        case .keyUp: if saved { deck.setKey(deck.semitones + 1) }
        case .keyReset: if saved { deck.setKey(0) }
        case .vocals:
            // It switches only between two versions that are both there. Otherwise nothing changes and the TV says why:
            // a backing track, a stream, karaoke not made yet (or still being made), or no vocal remover on this Mac.
            let before = playerState
            guard saved, let source = deck.sourceURL, [.vocals, .karaoke].contains(before.vocals) else {
                return announceVocals(before)
            }
            defer { announceVocals(before) }
            let instrumental = deck.version != .original || deck.wantedVersion != nil
            deck.chooseVersion(instrumental ? .original : LocalTrackDeck.wantsBest(for: source) ? .roformer : .demucs)
        case .lyrics, .lyricsBigger, .lyricsSmaller:
            // No lyrics: nothing to switch, only say so.
            guard !lyrics.tracks.isEmpty else {
                return room.announce(tr("這首沒有歌詞", "NO LYRICS FOR THIS SONG"))
            }
            if control == .lyrics { lyrics.shown.toggle() } else { lyrics.resize(control == .lyricsBigger ? 1 : -1) }
        case .bigVideo:
            if model.videoExpanded {
                model.revealTV()
            } else {
                model.bookOpen = false
                model.go(.tv)
                model.expandVideo()
            }
        }
        room.setPlayerState(playerState)
        announce(control)
    }

    /// The TV says what the remote just did, like a KTV machine's on-screen text.
    private func announce(_ control: PlayerControl) {
        let state = playerState
        let key = state.semitones == 0 ? tr("原調", "ORIGINAL") : String(format: "%+d", state.semitones)
        switch control {
        case .playPause: room.announce(state.playing ? tr("▶ 播放", "▶ PLAY") : tr("❚❚ 暫停", "❚❚ PAUSE"))
        case .replay: room.announce(tr("重唱 ⟲", "FROM THE TOP ⟲"))
        case .back10: room.announce(tr("◀◀ 倒退 10 秒", "◀◀ BACK 10 S"), PlayerState.time(state.position))
        case .forward10: room.announce(tr("▶▶ 快轉 10 秒", "▶▶ AHEAD 10 S"), PlayerState.time(state.position))
        case .keyDown: room.announce(tr("降 ♭", "KEY ♭"), key)
        case .keyUp: room.announce(tr("升 ♯", "KEY ♯"), key)
        case .keyReset: room.announce(tr("音調", "KEY"), key)
        case .vocals: break  // Said from the state before the press, by announceVocals.
        case .lyrics: room.announce(lyrics.shown ? tr("歌詞 開", "LYRICS ON") : tr("歌詞 關", "LYRICS OFF"))
        case .lyricsBigger, .lyricsSmaller: room.announce(tr("歌詞大小", "LYRICS SIZE"), "\(Int((lyrics.size * 100).rounded()))%")
        case .bigVideo: break
        }
    }

    /// A song played to its end: the next one in line starts by itself.
    private func songEnded() {
        guard let next = room.songs.upcoming.first else { return }
        let title = room.songTitle(next)
        room.advanceSong(expected: next.id)
        room.announce(tr("下一首 ▶", "NEXT SONG ▶"), title)
    }

    /// The TV says what 原唱/伴唱 did, from how things were when it was pressed.
    private func announceVocals(_ before: PlayerState) {
        let said = before.vocalsPress
        room.announce(said.title, said.detail)
    }

    /// Sends My songs to the phone's song book.
    private func shareLibrary() {
        room.setLibrary(library.songs.map(\.forPhone))
    }

    // MARK: Living room

    private var livingRoom: some View {
        let problem = options.importError ?? deck.error
        return LivingRoomStage(room: room, deck: deck, lyrics: lyrics, tv: livingRoomTV, isPlaying: livingRoomPlaying,
                               opening: options.opening != nil,
                               note: problem ?? nowPlayingNote,
                               noteIsProblem: problem != nil || options.playerError != nil,
                               hasVideo: hasVideo,
                               next: room.songs.upcoming.first.map { next in { room.advanceSong(expected: next.id) } }) {
            playerArea
        } songBook: { size in
            KTVSongBook(room: room, library: library, downloader: downloader, search: search,
                        query: $options.songInput, size: size,
                        actions: SongBookActions(playSaved: playSaved,
                                                 playVideo: { room.loadSong(KaraokeTrack(video: $0), autoplay: true) },
                                                 add: { room.addSong(KaraokeTrack(video: $0)) },
                                                 addFile: { options.showFilePicker = true }))
        } standby: { size in
            KTVStandby(size: size, queued: room.songs.upcoming.count, library: library, play: playSaved,
                       openBook: { LivingRoomModel.shared.openBook(.mine) })
        }
        .overlay(alignment: .top) { PlaybackNotice { vocalNotice }.padding(.top, 60) }
    }

    /// The song book's pages: search, then Up next and My songs.
    private var songBook: some View {
        VStack(alignment: .leading, spacing: 0) {
            songSearch
                .padding(14)
            Divider().overlay(Palette.ink.opacity(0.10))
            SongSidebar(room: room, library: library, downloader: downloader,
                        nowPlayingTitle: nowPlayingTitle, nowPlayingSaved: isSaved,
                        play: playSaved, addFile: { options.showFilePicker = true })
        }
    }

    /// Play, position, key, vocals and lyrics for a saved song, under the TV.
    private var songControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            TrackTransport(deck: deck)
            HStack(spacing: 14) {
                keyControls.fixedSize()
                Spacer(minLength: 0)
                LyricsMenu(store: lyrics)
            }
            VocalVersionPicker(deck: deck)
        }
    }

    // MARK: Vocals notice

    /// A short note while the singer is on because the instrumental isn't made yet, and when the instrumental takes over.
    @ViewBuilder
    private var vocalNotice: some View {
        if case .saved = options.nowPlaying, options.opening == nil {
            if deck.switchedToInstrumental {
                notice("checkmark.circle", tr("已切換為伴唱。", "Switched to instrumental."), closable: false)
            } else if deck.version == .original, deck.wantedVersion != nil, options.noticeClosedFor != deck.sourceURL {
                notice("person.wave.2", instrumentalWait, closable: true)
            }
        }
    }

    private var instrumentalWait: String {
        var text = tr("正在製作伴唱，完成後會自動切換", "Playing with vocals until the instrumental is ready")
        if let running = remover.running, running.source == deck.sourceURL, let left = remover.secondsLeft {
            text += left < 60 ? tr("，還需不到一分鐘", " in under a minute")
                : tr("，約需 \(Int((left / 60).rounded())) 分鐘", " in about \(VocalVersionPicker.minutes(left))")
        }
        return text + tr("。", ".")
    }

    private func notice(_ icon: String, _ text: String, closable: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Palette.accent)
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            if closable {
                Button(tr("好", "OK")) { options.noticeClosedFor = deck.sourceURL }
                    .buttonStyle(RoomButton())
            }
        }
        .task(id: deck.sourceURL) {
            // It hides by itself after a while; the song still switches when the instrumental is ready.
            guard closable, let source = deck.sourceURL else { return }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { options.noticeClosedFor = source }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.ink.opacity(0.15)))
        .frame(maxWidth: 560)
        .animation(.easeInOut(duration: 0.3), value: deck.switchedToInstrumental)
    }

    /// What the living room's TV shows: the current song, as a YouTube video or a saved one.
    private var livingRoomTV: LivingRoomTV {
        switch options.nowPlaying {
        case .nothing: .off
        case .youtube(let entry): .youtube(title: room.songTitle(entry) ?? "")
        // The getting-ready card sits on the TV like a YouTube video does.
        case .preparing(let pending): .youtube(title: pending.title)
        case .saved(let song): .saved(title: song.title, video: options.opening == nil ? options.localVideo : nil)
        }
    }

    /// The preparing card uses the same TV surface as YouTube, but should never take over the screen.
    private var hasVideo: Bool {
        switch options.nowPlaying {
        case .youtube: options.playback != .ended && options.playerError == nil
        case .saved: options.opening == nil && options.localVideo != nil && deck.error == nil
            && (deck.isPlaying || deck.position < deck.duration)
        case .nothing, .preparing: false
        }
    }

    /// A song is playing, so the room wakes up.
    private var livingRoomPlaying: Bool {
        switch options.nowPlaying {
        case .nothing, .preparing: false
        case .youtube: options.playback == .playing
        case .saved: deck.isPlaying
        }
    }

    // MARK: Stage

    private var nowPlayingTitle: String? {
        switch options.nowPlaying {
        case .nothing: nil
        case .youtube(let entry): room.songTitle(entry)
        case .preparing(let pending): pending.title
        case .saved(let song): song.title
        }
    }

    /// A YouTube video is playing, so downloads hold back.
    private var isStreaming: Bool {
        if case .youtube = options.nowPlaying { return options.playback == .playing }
        return false
    }

    /// False while the song on stage is still getting ready.
    private var isSaved: Bool {
        if case .preparing = options.nowPlaying { return false }
        return true
    }

    private var nowPlayingNote: String {
        switch options.nowPlaying {
        case .nothing:
            return tr("打開點歌本搜尋，或從我的歌曲選歌。", "Open the song book to search or pick a saved song.")
        case .youtube(let entry):
            if let error = options.playerError { return error }
            let state = options.playback.map { $0.label + " · " } ?? ""
            if BackingTracks.isBacking(entry.video, title: room.songTitle(entry) ?? "") { return state + tr("正在播放 YouTube 伴奏。", "Playing a backing track from YouTube.") }
            return state + tr("正在播放 YouTube 原唱。", "Playing from YouTube, with the singer.")
        case .preparing(let pending):
            if let problem = failure(of: pending) { return problem.title }
            return tr("準備中 · ", "Getting ready · ") + preparingStep(pending).text
        case .saved:
            return options.opening != nil ? tr("開啟中…", "Opening…") : tr("已儲存在 Mac，可調整音調或切換伴唱。", "Saved on this Mac. Use the controls below to change key or vocals.")
        }
    }

    @ViewBuilder
    private var playerArea: some View {
        switch options.nowPlaying {
        case .nothing:
            VStack(spacing: 14) {
                Image(systemName: "music.mic")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Palette.accent)
                Text(tr("選一首歌", "Find a song to sing"))
                    .font(.system(size: 24, design: .serif))
                Text(tr("請在點歌本中搜尋或選一首歌。", "Open the song book to search or play a saved song."))
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.panel)
        case .preparing(let pending):
            preparingPanel(pending)
        case .youtube(let current):
            if let video = current.video {
                YouTubePlayer(entryID: current.id, video: video,
                          playOnLoad: room.autoplaySong == current.id || options.playAsIs.contains(current.id.uuidString),
                          volume: mixerBinding(.music),
                          failed: { message in
                              if room.songs.current?.id == current.id { options.playerError = message }
                          },
                          stateChanged: { state in
                              guard room.songs.current?.id == current.id else { return }
                              options.playback = state
                              if state == .playing { options.playerError = nil }
                          })
                    .background(.black)
            }
        case .saved(let song):
            Group {
                if let video = options.localVideo {
                    LocalVideoView(url: video, position: deck.position, isPlaying: deck.isPlaying)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black)
                        .accessibilityLabel(song.title)
                } else {
                    VStack(spacing: 15) {
                        Image(systemName: "waveform")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(Palette.accent)
                            .accessibilityHidden(true)
                        Text(song.title)
                            .font(.system(size: 34, weight: .medium, design: .serif))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                    .background(
                        RadialGradient(colors: [Color(red: 0.26, green: 0.13, blue: 0.21), Palette.panel],
                                       center: .topLeading, startRadius: 0, endRadius: 700)
                    )
                }
            }
            .overlay {
                if options.opening != nil {
                    ProgressView().controlSize(.large)
                }
            }
        }
    }

    private var keyControls: some View {
        HStack(spacing: 10) {
            Text("Key")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 62, alignment: .leading)
            Button {
                deck.setKey(deck.semitones - 1)
            } label: {
                Label("Lower", systemImage: "minus")
            }
            .buttonStyle(RoomButton())
            .disabled(deck.semitones == LocalTrackDeck.keyRange.lowerBound)

            Text(keyLabel)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .frame(minWidth: 92)
                .accessibilityLabel("Song key \(keyLabel)")

            Button {
                deck.setKey(deck.semitones + 1)
            } label: {
                Label("Higher", systemImage: "plus")
            }
            .buttonStyle(RoomButton())
            .disabled(deck.semitones == LocalTrackDeck.keyRange.upperBound)

            Button("Reset") { deck.setKey(0) }
                .buttonStyle(RoomButton())
                .disabled(deck.semitones == 0)
                .accessibilityLabel("Reset to original key")
            Spacer(minLength: 0)
        }
        .disabled(deck.title == nil)
    }

    private var keyLabel: String {
        if deck.semitones == 0 { return "Original" }
        let offset = String(format: "%+d", deck.semitones)
        return offset + (abs(deck.semitones) == 1 ? " semitone" : " semitones")
    }

    // MARK: Search

    private var songSearch: some View {
        let track = YouTubeVideo(link: options.songInput).map(KaraokeTrack.init(video:))
        let browserSearch = KaraokeTrack.searchURL(options.songInput)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                TextField("Search a song or artist, or paste a YouTube link", text: $options.songInput)
                    .textFieldStyle(.plain)
                    .padding(11)
                    .background(Palette.panel, in: RoundedRectangle(cornerRadius: 9))
                    .onSubmit { submitSearch(track: track, browserSearch: browserSearch) }
                    .popover(isPresented: $options.showResults, arrowEdge: .trailing) {
                        SongResultsPanel(search: search, downloader: downloader, library: library,
                                         input: options.songInput, queue: room.songs, browserSearch: browserSearch,
                                         playSaved: { song in
                                             options.showResults = false
                                             playSaved(song)
                                         },
                                         add: { room.addSong(KaraokeTrack(video: $0.video)) },
                                         play: { result in
                                             options.showResults = false
                                             room.loadSong(KaraokeTrack(video: result.video), autoplay: true)
                                         })
                    }
                if let track {
                    Button("Play") { room.loadSong(track, autoplay: true) }
                        .buttonStyle(RoomButton())
                    Button("Add to Up next") { room.addSong(track) }
                        .buttonStyle(RoomButton(filled: true))
                } else {
                    Button {
                        submitSearch(track: nil, browserSearch: browserSearch)
                    } label: {
                        Label(tr("搜尋", "Search"), systemImage: "magnifyingglass")
                    }
                    .buttonStyle(RoomButton(filled: true))
                    .disabled(browserSearch == nil)
                }
            }
        }
    }

    private func submitSearch(track: KaraokeTrack?, browserSearch: URL?) {
        if let track {
            room.loadSong(track, autoplay: true)
        } else if browserSearch != nil {
            if search.hasKey { search.search(options.songInput) }
            options.showResults = true
        }
    }

    // MARK: Playing songs

    /// Plays a song from My songs. A saved YouTube song becomes the current song, so the iPhone shows it too.
    private func playSaved(_ song: SavedSong) {
        options.autoplay = song.id
        if let video = song.video {
            room.loadSong(KaraokeTrack(video: video))
        } else {
            room.loadSavedSong(song.phoneID)
        }
    }

    private func currentSongChanged() {
        resetPlayerStatus()
        downloader.stage = nil
        options.problem = nil
        options.dismissedProblem = nil
        guard let current = room.songs.current else {
            let fromQueue: Bool
            switch options.nowPlaying {
            case .youtube: fromQueue = true
            case .preparing(let pending): fromQueue = pending.entry != nil
            case .nothing, .saved: fromQueue = false
            }
            if fromQueue {
                options.nowPlaying = .nothing
                VocalRemover.shared.playing = nil
            }
            return
        }
        if current.savedID != nil {
            guard let song = library.song(for: current) else {
                deck.pause()
                options.nowPlaying = .nothing
                options.importError = tr("找不到這首歌的檔案。", "This song's file is unavailable.")
                VocalRemover.shared.playing = nil
                return
            }
            prepare(PendingSong(entry: current, local: song), force: true)
        } else {
            downloader.stage = current.video
            prepare(PendingSong(entry: current, local: nil), force: true)
        }
    }

    /// Tells the vocal remover which saved songs are coming up, so their versions are made in that order.
    /// Queued songs also download by themselves, and their instrumental always gets made, whichever you usually choose.
    private func updateUpNext() {
        let saved = room.songs.upcoming.compactMap { library.song(for: $0) }
        let videos = room.songs.upcoming.compactMap(\.video)
        VocalRemover.shared.upNext = saved.compactMap(\.preparedAudio)
        downloader.upNext = videos
        autoSave(videos)
        for song in saved where !BackingTracks.isBacking(song) {
            guard let audio = song.preparedAudio else { continue }
            guard VocalRemover.shared.failure(.demucs, for: audio) == nil else { continue }
            VocalRemover.shared.make(.demucs, for: audio, asked: false)
        }
    }

    /// Starts saving queued YouTube songs that aren't saved. Each is asked for once,
    /// so a song you stopped saving, or one that failed, isn't tried again by itself.
    private func autoSave(_ videos: [YouTubeVideo]) {
        let new = videos.filter { video in
            library.song(for: video) == nil && downloader.download(for: video) == nil
                && options.autoSaved.insert(video.id).inserted
        }
        if !new.isEmpty { downloader.save(new) }
    }

    // MARK: Getting the song ready

    /// How close a song is to ready to sing.
    private enum Readiness {
        /// Downloaded. It plays with or without the singer, as you usually choose.
        case ready(SavedSong)
        /// You chose to sing it from YouTube, with the singer, since it couldn't be downloaded.
        case youtube
        /// Still downloading, or stuck on a failed download to ask you about.
        case waiting(StageProblem?)
    }

    /// The saved copy of a song, if there is one yet.
    private func savedCopy(_ pending: PendingSong) -> SavedSong? {
        pending.local ?? pending.entry.flatMap { library.song(for: $0) }
    }

    private func readiness(of pending: PendingSong) -> Readiness {
        if let song = savedCopy(pending) { return .ready(song) }
        guard let video = pending.entry?.video else { return .waiting(nil) }
        if options.playAsIs.contains(pending.key) { return .youtube }
        if case .failed(let message) = downloader.download(for: video)?.state {
            return .waiting(StageProblem(pending: pending, message: message))
        }
        return .waiting(nil)
    }

    private func failure(of pending: PendingSong) -> StageProblem? {
        if case .waiting(let problem) = readiness(of: pending) { return problem }
        return nil
    }

    /// Plays a song once it's downloaded. Until then the stage shows how the download is going, and it goes
    /// ahead of other songs. If it fails, Roomtone asks what to do.
    private func prepare(_ pending: PendingSong, force: Bool = false) {
        if let entry = pending.entry, room.songs.current?.id != entry.id { return }
        switch readiness(of: pending) {
        case .ready(let song):
            if !force, case .saved(let shown) = options.nowPlaying, shown.id == song.id { return }
            if let entry = pending.entry, room.autoplaySong == entry.id { options.autoplay = song.id }
            options.problem = nil
            options.dismissedProblem = nil
            open(song)
        case .youtube:
            guard let entry = pending.entry else { return }
            if !force, case .youtube(let shown) = options.nowPlaying, shown.id == entry.id { return }
            deck.pause()
            options.opening = nil
            options.problem = nil
            VocalRemover.shared.playing = nil
            options.nowPlaying = .youtube(entry)
        case .waiting(let problem):
            if force || options.nowPlaying != .preparing(pending) {
                deck.pause()
                options.opening = nil
                options.importError = nil
                options.nowPlaying = .preparing(pending)
            }
            if let problem {
                if options.problem != problem, options.dismissedProblem != problem { options.problem = problem }
            } else {
                options.problem = nil
                options.dismissedProblem = nil
            }
            VocalRemover.shared.playing = nil
            if let video = pending.entry?.video, downloader.download(for: video) == nil { downloader.save(video) }
        }
    }

    private func checkStage() {
        if case .preparing(let pending) = options.nowPlaying { prepare(pending) }
    }

    /// How the download is going, for the getting-ready card.
    private func preparingStep(_ pending: PendingSong) -> (text: String, progress: Double?) {
        guard let video = pending.entry?.video, let item = downloader.download(for: video) else {
            return (tr("即將開始下載…", "Starting the download…"), nil)
        }
        switch item.state {
        case .waiting: return (tr("等待下載", "Waiting to download"), nil)
        case .starting: return (tr("即將開始下載…", "Starting the download…"), nil)
        case .saving: return (tr("下載中 · \(Int(item.progress * 100))%", "Downloading · \(Int(item.progress * 100))%"), item.progress)
        case .finishing: return (tr("即將下載完成…", "Finishing the download…"), 1)
        case .failed: return (tr("無法下載", "Couldn’t download"), nil)
        }
    }

    private func preparingPanel(_ pending: PendingSong) -> some View {
        let problem = failure(of: pending)
        let step = preparingStep(pending)
        return VStack(spacing: 14) {
            Image(systemName: problem == nil ? "music.mic" : "exclamationmark.triangle")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Palette.accent)
                .accessibilityHidden(true)
            Text(pending.title)
                .font(.system(size: 24, weight: .medium, design: .serif))
                .multilineTextAlignment(.center)
                .lineLimit(2)
            if let problem {
                Text(problem.message)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .textSelection(.enabled)
                HStack(spacing: 8) { problemButtons(problem) }
                    .buttonStyle(RoomButton())
            } else {
                Text(step.text).font(.system(size: 14, weight: .medium))
                Group {
                    if let progress = step.progress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView(value: 0).opacity(0.4)
                    }
                }
                .tint(Palette.accent)
                .frame(width: 260)
                Text(tr("準備好後會自動播放。", "It starts by itself when it’s ready."))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.panel)
    }

    /// The choices when a song can't be got ready: try again, sing it as it is, sing a backing track, or move on.
    @ViewBuilder
    private func problemButtons(_ problem: StageProblem) -> some View {
        Button(tr("重試", "Try again")) { retry(problem) }
        Button(tr("從 YouTube 播放", "Play from YouTube")) { playAsIs(problem.pending) }
            .help(tr("播放原唱版本。", "Plays the song with its singer still in."))
        Button(tr("尋找伴奏版", "Find backing track")) {
            options.problem = nil
            options.dismissedProblem = problem
            // Let the alert close before the sheet opens.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                options.backingFor = BackingSwap(entry: problem.pending.entry, title: problem.pending.title)
            }
        }
        if let next = room.songs.upcoming.first, problem.pending.entry != nil {
            Button(tr("跳過這首", "Skip song")) {
                options.problem = nil
                room.advanceSong(expected: next.id)
            }
        }
    }

    private func retry(_ problem: StageProblem) {
        options.problem = nil
        options.dismissedProblem = nil
        if let video = problem.pending.entry?.video { downloader.save(video) }
        checkStage()
    }

    private func playAsIs(_ pending: PendingSong) {
        options.problem = nil
        options.dismissedProblem = nil
        options.playAsIs.insert(pending.key)
        prepare(pending, force: true)
    }

    /// Plays the backing track in the song's place: in Up next if it's waiting, or now if it's on stage.
    private func useBacking(_ video: YouTubeVideo, for swap: BackingSwap) {
        options.backingFor = nil
        BackingTracks.mark(video)
        let track = KaraokeTrack(video: video)
        if let entry = swap.entry, room.songs.upcoming.contains(where: { $0.id == entry.id }) {
            room.replaceSong(entry.id, with: track)
        } else if swap.entry == nil || swap.entry?.id == room.songs.current?.id {
            room.loadSong(track, autoplay: true)
        } else {
            room.addSong(track)
        }
    }

    /// Opens a saved song in the player. A video's picture plays along with its sound.
    /// The sound plays from an M4A copy, which the vocal remover also uses,
    /// because AVAudioFile reads only part of the sound in many MP4s.
    private func open(_ song: SavedSong) {
        let url = song.file
        deck.pause()
        options.importError = nil
        options.opening = url
        options.nowPlaying = .saved(song)
        Task {
            let hasVideo = await LocalVideoView.hasVideo(url)
            var audio = url
            if hasVideo {
                do {
                    audio = try await VideoAudio.audioFile(for: url)
                } catch {
                    if options.opening == url {
                        // Don't leave the last song's picture and sound behind this one's title.
                        options.opening = nil
                        options.localVideo = nil
                        deck.close()
                        options.importError = tr("無法讀取影片中的聲音。", "Couldn’t read the sound in that video.")
                    }
                    return
                }
            }
            guard options.opening == url else { return }  // Something else was chosen meanwhile.
            options.opening = nil
            options.localVideo = hasVideo ? url : nil
            guard deck.open(audio, title: song.title,
                            asIs: BackingTracks.isBacking(song)) else { return }
            library.notePlayed(song)
            lyrics.load(for: url)
            alignLyrics(audio)
            fetchLyrics(for: song)
            if options.autoplay == song.id {
                options.autoplay = nil
                deck.start()
            }
        }
    }

    // MARK: Lyrics

    /// Lines up online lyrics with the singing once the song's separated voice is ready.
    private func alignLyrics(_ audio: URL) {
        for version in [VocalVersion.demucs, .roformer] {
            guard let vocals = VocalRemover.instrumentalURL(for: audio, version: version)?
                .deletingLastPathComponent().appending(path: "vocals.wav"),
                  FileManager.default.fileExists(atPath: vocals.path(percentEncoded: false)) else { continue }
            lyrics.align(vocals: vocals)
            return
        }
    }

    /// Looks up timed lyrics online, once, for a downloaded YouTube song, and shows them if it's on stage.
    private func fetchLyrics(for song: SavedSong) {
        guard song.video != nil, OnlineLyrics.shouldLook(for: song.file),
              options.lyricsLookups.insert(song.id).inserted else { return }
        Task {
            guard await OnlineLyrics.fetch(for: song.file, title: song.title),
                  case .saved(let shown) = options.nowPlaying, shown.id == song.id, options.opening == nil else { return }
            lyrics.load(for: song.file)
            if let audio = deck.sourceURL { alignLyrics(audio) }
        }
    }

    /// A song finished saving: it's in My songs now, and its fast karaoke version gets made.
    /// If it's the song on stage, it plays once the singer is removed.
    private func songSaved(_ video: YouTubeVideo, _ file: URL) {
        library.reload()
        library.markFresh(video)
        if let song = library.song(for: video) { fetchLyrics(for: song) }
        Task {
            if let audio = try? await VideoAudio.audioFile(for: file) {
                updateUpNext()
                if !BackingTracks.isBacking(video, title: file.deletingPathExtension().lastPathComponent) {
                    VocalRemover.shared.make(.demucs, for: audio, asked: false)
                }
            }
            checkStage()
        }
    }

    private func mixerBinding(_ control: MixerControl) -> Binding<Double> {
        Binding(get: { room.mixer.level(control) }, set: { room.setLevel(control, $0) })
    }

    private func resetPlayerStatus() {
        options.playerError = nil
        options.playback = nil
    }
}

/// A song waiting to be ready to sing: one from the queue, or one from My songs that isn't in the queue.
private struct PendingSong: Equatable {
    let entry: KaraokeQueue.Entry?
    let local: SavedSong?

    var key: String { entry?.id.uuidString ?? local?.id ?? "" }
    var title: String { local?.title ?? entry?.track?.name ?? "" }
}

/// Why the song on stage can't play yet: its download failed. Roomtone asks what to do.
private struct StageProblem: Equatable {
    let pending: PendingSong
    let message: String

    var title: String { tr("無法下載「\(pending.title)」", "Couldn’t download “\(pending.title)”") }
}

/// A song that "Find a 伴奏 version" is looking for a backing track for.
private struct BackingSwap: Identifiable {
    let id = UUID()
    /// Its place in the queue. Nil for a song from My songs that isn't in the queue; the backing track then plays now.
    let entry: KaraokeQueue.Entry?
    let title: String
}

/// Searches YouTube for a backing track of a song whose singer isn't removed yet, and plays the one you pick in its place.
private struct BackingTrackSheet: View {
    @ObservedObject var search: YouTubeSearch
    let room: RoomHost
    let swap: BackingSwap
    let use: (YouTubeVideo) -> Void
    let cancel: () -> Void
    @State private var query = ""

    var body: some View {
        let pasted = YouTubeVideo(link: query)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(tr("搜尋伴奏", "Find a backing track")).font(KTVType.heading(19))
                Text(tr("選一首伴奏來取代「\(swap.title)」。會直接播放，不另行去除人聲。", "Pick a backing track to play in place of “\(swap.title)”. It plays as it is, without removing anything."))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    TextField(tr("搜尋 YouTube 或貼上連結", "Search YouTube, or paste a link"), text: $query)
                        .textFieldStyle(.plain)
                        .padding(9)
                        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 8))
                        .onSubmit { if let pasted { use(pasted) } else { run() } }
                    if let pasted {
                        Button(tr("使用這個連結", "Use this link")) { use(pasted) }
                            .buttonStyle(RoomButton(filled: true))
                    } else {
                        Button {
                            run()
                        } label: {
                            Label(tr("搜尋", "Search"), systemImage: "magnifyingglass")
                        }
                        .buttonStyle(RoomButton(filled: true))
                        .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .padding(.trailing, 128)
            .frame(minHeight: 144)
            .overlay(alignment: .topTrailing) { PairingBadge(room: room, side: 90) }
            .padding(16)
            Divider().overlay(Palette.ink.opacity(0.10))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) { results }
                    .padding(8)
            }
            Divider().overlay(Palette.ink.opacity(0.10))
            HStack {
                if let url = KaraokeTrack.searchURL(query) {
                    Link(destination: url) {
                        Label(tr("在瀏覽器開啟", "Open in browser"), systemImage: "arrow.up.right")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                }
                Spacer()
                Button(tr("取消", "Cancel"), action: cancel)
                    .buttonStyle(RoomButton())
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 680, height: 560)
        .background(Palette.canvas)
        .foregroundStyle(Palette.ink)
        .onAppear {
            query = KaraokeTrack.backingQuery(forTitle: swap.title)
            run()
        }
    }

    private func run() {
        search.search(query)
    }

    @ViewBuilder
    private var results: some View {
        if !search.hasKey {
            note(tr("YouTube 搜尋需要 API 金鑰。請在瀏覽器搜尋並貼上影片連結。", "Searching inside Roomtone needs a YouTube API key. Open the search in your browser, then paste a video link above."))
        } else if !search.shows(query) {
            note(tr("按 Return 搜尋。", "Press Return to search."))
        } else if search.searching {
            ProgressView().frame(maxWidth: .infinity).padding(30)
        } else if let failure = search.failure {
            switch failure {
            case .quota: note(tr("今天的搜尋額度已用完，請在瀏覽器搜尋後貼上連結。", "Today’s 100 YouTube searches are used up. Open the search in your browser, then paste a link above."), error: true)
            case .offline: note(tr("連不上 YouTube，請檢查網路。", "YouTube couldn’t be reached. Check your connection."), error: true)
            case .rejected(let reason): note(tr("YouTube 拒絕了這次搜尋：\(reason)", "YouTube refused the search: \(reason)"), error: true)
            }
        } else if search.results.isEmpty {
            note(tr("找不到可播放的伴奏。請換個關鍵字或在瀏覽器搜尋。", "No backing tracks that play in Roomtone. Try other words, or open the search in your browser."))
        } else {
            ForEach(search.results) { result in
                HStack(spacing: 8) {
                    YouTubeResultLabel(result: result)
                    Button(tr("選這首", "Use this")) { use(result.video) }
                        .buttonStyle(RoomButton(filled: true))
                        .accessibilityLabel(tr("使用 \(result.title)", "Use \(result.title)"))
                }
                .padding(6)
            }
        }
    }

    private func note(_ text: String, error: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(error ? Palette.accent : Palette.muted)
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity)
    }
}

/// Search results: matching songs in My songs first, then YouTube.
private struct SongResultsPanel: View {
    @ObservedObject var search: YouTubeSearch
    @ObservedObject var downloader: VideoDownloader
    @ObservedObject var library: SongLibrary
    let input: String
    let queue: KaraokeQueue
    let browserSearch: URL?
    let playSaved: (SavedSong) -> Void
    let add: (YouTubeSearchResult) -> Void
    let play: (YouTubeSearchResult) -> Void

    var body: some View {
        let saved = library.matches(input)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Results").font(.system(size: 15, weight: .semibold))
                Spacer()
                if let browserSearch {
                    Link(destination: browserSearch) {
                        Label(tr("在瀏覽器開啟", "Open in browser"), systemImage: "arrow.up.right")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                }
            }
            .padding(14)
            Divider().overlay(Palette.ink.opacity(0.10))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if !saved.isEmpty {
                        sectionLabel("In My songs")
                        ForEach(saved) { savedRow($0) }
                        sectionLabel("On YouTube")
                    }
                    youtube
                }
                .padding(8)
            }
        }
        .frame(width: 580, height: 460)
        .background(Palette.canvas)
        .foregroundStyle(Palette.ink)
    }

    @ViewBuilder
    private var youtube: some View {
        if !search.hasKey {
            note("Searching YouTube inside Roomtone needs a YouTube API key. Open the search in your browser, then paste a video link above.")
        } else if !search.shows(input) {
            note("Press Return to search YouTube for “\(input.trimmingCharacters(in: .whitespacesAndNewlines))”.")
        } else if search.searching {
            ProgressView().frame(maxWidth: .infinity).padding(30)
        } else if let failure = search.failure {
            note(Self.message(failure), error: true)
        } else if search.results.isEmpty {
            note("No videos that play in Roomtone. Try other words or open the search in your browser.")
        } else {
            ForEach(search.results) { result in row(result) }
        }
    }

    private func savedRow(_ song: SavedSong) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.green)
            Text(song.title).font(.system(size: 13)).lineLimit(2)
            Spacer()
            Button {
                playSaved(song)
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            .buttonStyle(RoomButton(filled: true))
        }
        .padding(6)
    }

    private func row(_ result: YouTubeSearchResult) -> some View {
        let queued = queue.current?.video == result.video || queue.upcoming.contains { $0.video == result.video }
        return HStack(spacing: 8) {
            YouTubeResultLabel(result: result)
            Button {
                play(result)
            } label: {
                Image(systemName: "play.fill")
            }
            .buttonStyle(RoomButton())
            .help("Play now")
            .accessibilityLabel("Play \(result.title) now")
            Button {
                add(result)
            } label: {
                Label(queued ? "Added" : "Up next", systemImage: queued ? "checkmark" : "plus")
            }
            .buttonStyle(RoomButton(filled: !queued))
            .accessibilityLabel("Add \(result.title) to Up next")
        }
        .padding(6)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, 6)
            .padding(.top, 6)
    }

    private func note(_ text: String, error: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(error ? Palette.accent : Palette.muted)
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity)
    }

    private static func message(_ failure: YouTubeSearch.Failure) -> String {
        switch failure {
        case .quota: "Today’s 100 YouTube searches are used up. Open the search in your browser, or try again after midnight Pacific Time."
        case .offline: tr("連不上 YouTube，請檢查網路。", "YouTube couldn’t be reached. Check your connection.")
        case .rejected(let reason): tr("YouTube 拒絕了這次搜尋：\(reason)", "YouTube refused the search: \(reason)")
        }
    }
}

// Roomtone › Settings: the fine-tuning most singers never need.
private struct SoundSettingsView: View {
    @ObservedObject var room: RoomHost

    var body: some View {
        let sound = room.voicePreset
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 12) {
                Text(tr("迴音與殘響", "Echo and reverb")).font(.system(size: 15, weight: .semibold))
                Text(tr("調整「\(sound.title)」的迴音與殘響比例，用效果強度調整整體音效。重新選擇音場會還原預設值。", "These set \(sound.title)’s mix of echo and reverb. Effect amount turns the mix up or down. Choosing a sound resets them."))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                MixerSlider(control: .echo, value: binding(.echo))
                MixerSlider(control: .reverb, value: binding(.reverb))
                Button(tr("還原「\(sound.title)」預設值", "Reset to \(sound.title)")) { room.setVoicePreset(sound) }
                    .buttonStyle(RoomButton())
                    .disabled(room.mixer[.echo] == sound.echo && room.mixer[.reverb] == sound.reverb)
            }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Text(tr("麥克風降噪", "Mic cleanup")).font(.system(size: 15, weight: .semibold))
                MixerSlider(control: .noiseReduction, value: binding(.noiseReduction))
                Text(tr("在套用音效前減少呼吸和口水音。設成 0% 即可關閉。", "Softens breaths and isolated mouth clicks before echo and reverb. Set it to 0% to turn cleanup off."))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            AVSyncSettingsSection()
        }
        .padding(24)
        .frame(width: 380)
        .padding(.trailing, 150)
        .overlay(alignment: .topTrailing) { PairingBadge(room: room).padding([.top, .trailing], 24) }
        .background(Palette.canvas)
        .foregroundStyle(Palette.ink)
    }

    private func binding(_ control: MixerControl) -> Binding<Double> {
        Binding(get: { room.mixer.level(control) }, set: { room.setLevel(control, $0) })
    }
}
