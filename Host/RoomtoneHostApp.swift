import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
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
        .defaultSize(width: 1110, height: 720)
        .windowResizability(.contentMinSize)
    }
}

private struct StageView: View {
    enum Source: String, CaseIterable, Identifiable {
        case youtube = "YouTube"
        case local = "Local audio"
        var id: String { rawValue }
    }

    @ObservedObject var room: RoomHost
    @ObservedObject var deck: LocalTrackDeck
    private final class StageOptions: ObservableObject {
        @Published var source = Source.youtube
        @Published var showTrackPicker = false
        @Published var importError: String?
        @Published var showMixer = true
        @Published var songInput = ""
        @Published var showResults = false
        @Published var showQueue = false
        @Published var suspendedSong: KaraokeQueue.Entry.ID?
        @Published var playback: YouTubePlayer.PlaybackState?
        @Published var playerError: String?
        @Published var copied = false
        @Published var roomCodeImage: NSImage?
        @Published var localFile: URL?
        @Published var localVideo: URL?
        @Published var opening: URL?
        @Published var showDownloadForm = false
    }

    @StateObject private var options = StageOptions()
    @StateObject private var search = YouTubeSearch()
    @StateObject private var downloader = VideoDownloader()
    @StateObject private var lyrics = LyricsStore()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Palette.ink.opacity(0.10))
            HStack(alignment: .top, spacing: 0) {
                Group {
                    switch options.source {
                    case .local: localStage
                    case .youtube: youtubeStage
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if options.showMixer {
                    Divider().overlay(Palette.ink.opacity(0.10))
                    roomPanel
                        .frame(width: 278)
                        .frame(maxHeight: .infinity)
                        .background(Palette.panel.opacity(0.55))
                }
            }
        }
        .frame(minWidth: 900, minHeight: 610)
        .background(Palette.canvas)
        .foregroundStyle(Palette.ink)
        .onReceive(Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()) { _ in deck.tick() }
        .task { options.roomCodeImage = Self.qrImage(for: room.ticket.code) }
        .onChange(of: options.source) { _, newValue in
            if newValue == .youtube {
                deck.pause()
            } else {
                options.suspendedSong = room.songs.current?.id
                resetPlayerStatus()
            }
        }
        .onChange(of: room.songs.current?.id) { _, _ in
            resetPlayerStatus()
            options.source = .youtube
        }
        .onChange(of: room.mixer[.music], initial: true) { _, percent in
            deck.volume = Double(percent) / 100
        }
        .fileImporter(isPresented: $options.showTrackPicker, allowedContentTypes: [.audio, .movie]) { result in
            switch result {
            case .success(let url):
                openLocal(url)
            case .failure(let error):
                options.importError = error.localizedDescription
            }
        }
    }

    private var header: some View {
        HStack(spacing: 20) {
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                Text("Roomtone")
                    .font(.system(size: 25, weight: .semibold, design: .serif))
            }
            Spacer()
            Picker("Song source", selection: $options.source) {
                ForEach(Source.allCases) { item in Text(item.rawValue).tag(item) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 222)

            Spacer()
            if !options.showMixer {
                connectionStatus
            }
            Button {
                options.showMixer.toggle()
            } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(RoomButton())
            .help(options.showMixer ? "Hide mic controls" : "Show mic controls")
            .accessibilityLabel(options.showMixer ? "Hide mic controls" : "Show mic controls")
            Button {
                NSApp.keyWindow?.toggleFullScreen(nil)
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(RoomButton())
            .help("Toggle full screen")
            .accessibilityLabel("Toggle full screen")
        }
        .padding(.horizontal, 27)
        .frame(height: 75)
    }

    private var localStage: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Local audio")
                    .font(.system(size: 31, weight: .medium, design: .serif))
                Spacer()
                LyricsMenu(store: lyrics)
                Button {
                    options.showDownloadForm = true
                } label: {
                    Label("Download from YouTube", systemImage: "arrow.down.circle")
                }
                .buttonStyle(RoomButton())
                .popover(isPresented: $options.showDownloadForm, arrowEdge: .bottom) {
                    YouTubeDownloadForm(downloader: downloader) { video in
                        options.showDownloadForm = false
                        download(video)
                    }
                }
                Button {
                    options.showTrackPicker = true
                } label: {
                    Label("Open backing track", systemImage: "folder")
                }
                .buttonStyle(RoomButton(filled: true))
            }
            DownloadStatus(downloader: downloader, open: openDownloaded)
            exampleVideos

            Group {
                if let video = options.localVideo {
                    LocalVideoView(url: video, position: deck.position, isPlaying: deck.isPlaying)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 17))
                        .accessibilityLabel(deck.title ?? "Video")
                } else {
                    VStack(spacing: 15) {
                        Image(systemName: "waveform")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(Palette.accent)
                            .accessibilityHidden(true)
                        Text(deck.title ?? "Choose a backing track")
                            .font(.system(size: 38, weight: .medium, design: .serif))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                        if deck.title == nil {
                            Text("Open a WAV, MP3, M4A, or AAC file or an MP4 video to play it and change its key.")
                                .font(.system(size: 13))
                                .foregroundStyle(Palette.muted)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                    .background(
                        RadialGradient(colors: [Color(red: 0.26, green: 0.13, blue: 0.21), Palette.panel],
                                       center: .topLeading, startRadius: 0, endRadius: 700),
                        in: RoundedRectangle(cornerRadius: 17)
                    )
                    .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(Palette.ink.opacity(0.12)) }
                }
            }
            .overlay(alignment: .bottom) {
                LyricsOverlay(store: lyrics, position: deck.position)
                    .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 17, bottomTrailingRadius: 17))
            }

            if let error = options.importError ?? deck.error {
                Text(error).foregroundStyle(Palette.accent).font(.system(size: 13))
            }

            keyControls
            VocalVersionPicker(deck: deck)
            HStack(spacing: 14) {
                Button {
                    deck.toggle()
                } label: {
                    Image(systemName: deck.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 17)
                }
                .buttonStyle(RoomButton(filled: true))
                .disabled(deck.duration <= 0)
                .accessibilityLabel(deck.isPlaying ? "Pause backing track" : "Play backing track")
                .keyboardShortcut(.space, modifiers: [])

                Text(deck.timeLabel(deck.position))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                Slider(value: Binding(get: { deck.position }, set: { deck.seek(to: $0) }), in: 0...max(deck.duration, 1))
                    .accessibilityLabel("Track position")
                    .tint(Palette.accent)
                    .disabled(deck.duration <= 0)
                Text(deck.timeLabel(deck.duration))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Palette.muted)
                Button {
                    deck.seek(to: 0)
                } label: {
                    Image(systemName: "backward.end.fill")
                }
                .buttonStyle(RoomButton())
                .disabled(deck.duration <= 0)
                .accessibilityLabel("Restart backing track")
            }
        }
        .padding(27)
    }

    private var keyControls: some View {
        HStack(spacing: 10) {
            Text("Song key").font(.system(size: 13, weight: .semibold))
            Button {
                deck.setKey(deck.semitones - 1)
            } label: {
                Label("Key down", systemImage: "minus")
            }
            .buttonStyle(RoomButton())
            .disabled(deck.semitones == LocalTrackDeck.keyRange.lowerBound)

            Text(keyLabel)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .frame(minWidth: 105)
                .accessibilityLabel("Song key \(keyLabel)")

            Button {
                deck.setKey(deck.semitones + 1)
            } label: {
                Label("Key up", systemImage: "plus")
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

    private var youtubeStage: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("YouTube karaoke").font(.system(size: 31, weight: .medium, design: .serif))
            songSearch
            DownloadStatus(downloader: downloader, open: openDownloaded)
            queueControls
            if let current = room.songs.current {
                YouTubePlayer(entry: current,
                              playOnLoad: room.autoplaySong == current.id && options.suspendedSong != current.id,
                              volume: mixerBinding(.music),
                              failed: { message in
                                  if room.songs.current?.id == current.id { options.playerError = message }
                              },
                              stateChanged: { state in
                                  guard room.songs.current?.id == current.id else { return }
                                  options.playback = state
                                  if state == .playing { options.playerError = nil }
                              })
                    .frame(minHeight: 245, maxHeight: .infinity)
                    .background(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                HStack {
                    Text(options.playerError ?? "Download a song to change its key or remove the vocals in Local audio.")
                        .font(.system(size: 12))
                        .foregroundStyle(options.playerError == nil ? Palette.muted : Palette.accent)
                    Spacer()
                    Button {
                        download(current.track.video)
                    } label: {
                        Label("Download", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.accent)
                    .disabled(downloader.isBusy)
                    .help("Save this video to the Mac with yt-dlp.")
                    Link(destination: current.track.video.watchURL) {
                        Label("Open in YouTube", systemImage: "arrow.up.right")
                    }
                    .foregroundStyle(Palette.accent)
                }
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "play.rectangle")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(Palette.accent)
                    Text("Find a backing track")
                        .font(.system(size: 24, design: .serif))
                    Text("Add songs to the queue, then choose Play first song.")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.panel, in: RoundedRectangle(cornerRadius: 17))
            }
        }
        .padding(27)
    }

    private var songSearch: some View {
        let track = YouTubeVideo(link: options.songInput).map(KaraokeTrack.init(video:))
        let matches = track == nil ? KaraokeTrack.search(options.songInput) : []
        let browserSearch = KaraokeTrack.searchURL(options.songInput)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TextField("Search song or artist, or paste a YouTube link", text: $options.songInput)
                    .textFieldStyle(.plain)
                    .padding(11)
                    .background(Palette.panel, in: RoundedRectangle(cornerRadius: 9))
                    .onSubmit {
                        if let track {
                            room.loadSong(track)
                        } else if search.hasKey, browserSearch != nil {
                            searchYouTube()
                        } else if matches.isEmpty, let browserSearch {
                            NSWorkspace.shared.open(browserSearch)
                        }
                    }
                    .popover(isPresented: $options.showResults, arrowEdge: .bottom) {
                        YouTubeResultsPanel(search: search, input: options.songInput, queue: room.songs,
                                            browserSearch: browserSearch,
                                            add: { room.addSong(KaraokeTrack(video: $0.video)) },
                                            play: { room.loadSong(KaraokeTrack(video: $0.video)) })
                    }
                if let track {
                    Button("Load video") { room.loadSong(track) }.buttonStyle(RoomButton())
                    Button {
                        download(track.video)
                    } label: {
                        Label("Download", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(RoomButton())
                    .disabled(downloader.isBusy)
                    .help("Save this video to the Mac, then play it in Local audio to change its key or remove the vocals.")
                    Button("Add to queue") { room.addSong(track) }.buttonStyle(RoomButton(filled: true))
                } else if search.hasKey, browserSearch != nil {
                    Button {
                        searchYouTube()
                    } label: {
                        Label("Search", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(RoomButton(filled: true))
                    .help("Find karaoke videos on YouTube that play in Roomtone.")
                } else if let browserSearch {
                    Button {
                        NSWorkspace.shared.open(browserSearch)
                    } label: {
                        Label("Search YouTube", systemImage: "arrow.up.right")
                    }
                    .buttonStyle(RoomButton())
                    .help("Open backing track results in your browser, then paste a video link here.")
                }
            }

            if !matches.isEmpty {
                HStack(spacing: 8) {
                    ForEach(matches) { song in
                        Button {
                            room.addSong(song)
                        } label: {
                            Label(song.name + " · 伴奏", systemImage: "plus")
                        }
                        .buttonStyle(RoomButton())
                        .accessibilityLabel("Add \(song.name) to queue")
                        .help("\(song.artist ?? "") · Add instrumental karaoke to queue")
                    }
                }
            } else if track == nil {
                Text(search.hasKey
                     ? "Press Return to find karaoke videos on YouTube."
                     : "Search YouTube for more backing tracks, then paste the video link.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
            }
        }
    }

    private func searchYouTube() {
        search.search(options.songInput)
        options.showResults = true
    }

    /// Two music videos bundled with the app, for trying video playback, key changes and vocal removal.
    private static let examples = ["我是機車少女 - Last Summer (月亮惹的禍)", "海豚刑警 - 安平之光"]
        .compactMap { Bundle.main.url(forResource: $0, withExtension: "mp4") }

    @ViewBuilder private var exampleVideos: some View {
        if !Self.examples.isEmpty {
            HStack(spacing: 8) {
                Text("Examples")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                ForEach(Self.examples, id: \.self) { url in
                    Button {
                        openLocal(url)
                    } label: {
                        Label(url.deletingPathExtension().lastPathComponent, systemImage: "film")
                            .lineLimit(1)
                    }
                    .buttonStyle(RoomButton(filled: options.localFile == url))
                }
            }
        }
    }

    /// Opens an audio file or a video in Local audio. A video's picture plays along with its sound.
    /// The deck plays a video's sound from an M4A copy, which the vocal remover also uses,
    /// because AVAudioFile reads only part of the sound in many MP4s.
    private func openLocal(_ url: URL) {
        options.importError = nil
        options.opening = url
        Task {
            let hasVideo = await LocalVideoView.hasVideo(url)
            var audio = url
            if hasVideo {
                do {
                    audio = try await VideoAudio.audioFile(for: url)
                } catch {
                    if options.opening == url {
                        options.opening = nil
                        options.importError = "Couldn’t read the sound in that video."
                    }
                    return
                }
            }
            guard options.opening == url else { return }  // Something else was chosen meanwhile.
            options.opening = nil
            guard deck.open(audio) else { return }
            lyrics.load(for: url)
            options.source = .local
            options.localFile = url
            options.localVideo = hasVideo ? url : nil
        }
    }

    private func download(_ video: YouTubeVideo) {
        downloader.download(video) { file in
            // Don't cut off a song that's playing; the status line offers the file instead.
            let youtubePlaying = options.source == .youtube && options.playback == .playing
            guard !deck.isPlaying, !youtubePlaying else { return }
            openDownloaded(file)
        }
    }

    private func openDownloaded(_ file: URL) {
        downloader.clear()
        openLocal(file)
    }

    private var queueControls: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if let song = room.songs.current?.track {
                    Text(options.playback.map { $0.label + " · " + song.name } ?? song.name)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                }
                Text(room.songs.upcoming.first.map { "Up next · " + $0.track.name } ?? "Queue is empty")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 10)
            Button {
                options.showQueue.toggle()
            } label: {
                Label("Queue (\(room.songs.upcoming.count))", systemImage: "list.bullet")
            }
            .buttonStyle(RoomButton())
            .popover(isPresented: $options.showQueue) { queueList }

            Button {
                if let next = room.songs.upcoming.first { room.advanceSong(expected: next.id) }
            } label: {
                Label(room.songs.current == nil ? "Play first song" : "Next song",
                      systemImage: room.songs.current == nil ? "play.fill" : "forward.end.fill")
            }
            .buttonStyle(RoomButton(filled: true))
            .disabled(room.songs.upcoming.isEmpty)
        }
    }

    private var queueList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if room.songs.upcoming.isEmpty {
                    Text("Queue is empty").foregroundStyle(Palette.muted)
                }
                ForEach(room.songs.upcoming) { entry in
                    HStack {
                        Text(entry.track.name).lineLimit(1)
                        Spacer()
                        Button {
                            room.removeSong(entry.id)
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(RoomButton())
                        .accessibilityLabel("Remove \(entry.track.name) from queue")
                    }
                }
            }
            .padding(14)
        }
        .frame(idealHeight: 155, maxHeight: 255)
        .frame(width: 275)
    }

    private var roomPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 21) {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Microphone").font(.system(size: 23, weight: .semibold, design: .serif))
                    connectionStatus
                    if let issue = room.audioIssue {
                        Text(issue).font(.system(size: 12)).foregroundStyle(Palette.accent)
                    }
                }

                if case .failed(let message) = room.status {
                    Text(message).font(.system(size: 13)).foregroundStyle(Palette.accent)
                    Button("Try again") { room.start() }.buttonStyle(RoomButton())
                } else if room.status == .waiting || room.status == .starting {
                    VStack(spacing: 12) {
                        if let qr = options.roomCodeImage {
                            Image(nsImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 126, height: 126)
                                .padding(10)
                                .background(.white, in: RoundedRectangle(cornerRadius: 11))
                                .accessibilityLabel("Room pairing QR code")
                        }
                        Text("Scan in Roomtone Mic on your iPhone.")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.muted)
                            .multilineTextAlignment(.center)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(room.ticket.code, forType: .string)
                            options.copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { options.copied = false }
                        } label: {
                            Label(options.copied ? "Copied" : "Copy pairing code", systemImage: options.copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(RoomButton())
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    Button("Disconnect iPhone") { room.dropPhone() }
                        .buttonStyle(RoomButton())
                }

                Divider()
                VStack(alignment: .leading, spacing: 11) {
                    HStack {
                        Text("Mic level").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Button {
                            room.setLevel(.muteOutput, room.muted ? 0 : 1)
                        } label: {
                            Image(systemName: room.muted ? "mic.slash.fill" : "mic.fill")
                        }
                        .buttonStyle(RoomButton(filled: room.muted))
                        .help(room.muted ? "Unmute mic output" : "Mute mic output")
                        .accessibilityLabel(room.muted ? "Unmute mic output" : "Mute mic output")
                    }
                    LevelMeter(level: room.peak, live: room.status == .live && !room.muted)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Microphone signal")
                        .accessibilityValue("\(Int(room.peak * 100)) percent")
                    Slider(value: mixerBinding(.mic), in: 0...1, step: 0.01)
                        .accessibilityLabel("Mic volume")
                        .tint(Palette.accent)

                    MixerSlider(control: .noiseReduction, value: mixerBinding(.noiseReduction))
                        .help("Softens breaths and isolated mouth clicks before echo and reverb.")
                }

                MixerSlider(control: .music, value: mixerBinding(.music))

                VStack(alignment: .leading, spacing: 12) {
                    Text("KTV effects").font(.system(size: 15, weight: .semibold))
                    voicePresets
                    MixerSlider(control: .echo, value: mixerBinding(.echo))
                    MixerSlider(control: .reverb, value: mixerBinding(.reverb))
                }
            }
            .padding(23)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func mixerBinding(_ control: MixerControl) -> Binding<Double> {
        Binding(get: { room.mixer.level(control) }, set: { room.setLevel(control, $0) })
    }

    private var voicePresets: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
            ForEach(VoicePreset.allCases) { preset in
                let selected = room.voicePreset == preset
                Button(preset.title) { room.setVoicePreset(preset) }
                    .buttonStyle(PresetChip(selected: selected))
                    .help(preset.summary)
                    .accessibilityHint(preset.summary)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sound")
    }

    private var connectionStatus: some View {
        let live = room.status == .live && !room.muted
        return HStack(spacing: 7) {
            Circle().fill(live ? Palette.green : Palette.accent.opacity(0.65)).frame(width: 6, height: 6)
            Text(room.status == .live && room.muted ? "Mic muted on Mac" : room.status.label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(live ? Palette.green : Palette.muted)
        }
    }

    private func resetPlayerStatus() {
        options.playerError = nil
        options.playback = nil
    }

    private static func qrImage(for code: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 5, y: 5)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }
}

private struct YouTubeResultsPanel: View {
    @ObservedObject var search: YouTubeSearch
    let input: String
    let queue: KaraokeQueue
    let browserSearch: URL?
    let add: (YouTubeSearchResult) -> Void
    let play: (YouTubeSearchResult) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("YouTube karaoke").font(.system(size: 15, weight: .semibold))
                Spacer()
                if let browserSearch {
                    Link(destination: browserSearch) {
                        Label("Open in browser", systemImage: "arrow.up.right")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                }
            }
            .padding(14)
            Divider().overlay(Palette.ink.opacity(0.10))
            Group {
                if !search.shows(input) {
                    note("Press Return to search for “\(input.trimmingCharacters(in: .whitespacesAndNewlines))”.")
                } else if search.searching {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let failure = search.failure {
                    note(Self.message(failure), error: true)
                } else if search.results.isEmpty {
                    note("No karaoke videos that play in Roomtone. Try other words or open the search in your browser.")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(search.results) { result in row(result) }
                        }
                        .padding(8)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 540, height: 430)
        .background(Palette.canvas)
        .foregroundStyle(Palette.ink)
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
                Label(queued ? "Queued" : "Add", systemImage: queued ? "checkmark" : "plus")
            }
            .buttonStyle(RoomButton(filled: !queued))
            .accessibilityLabel("Add \(result.title) to queue")
        }
        .padding(6)
    }

    private func note(_ text: String, error: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(error ? Palette.accent : Palette.muted)
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static func message(_ failure: YouTubeSearch.Failure) -> String {
        switch failure {
        case .quota: "Today’s 100 YouTube searches are used up. Open the search in your browser, or try again after midnight Pacific Time."
        case .offline: "YouTube couldn’t be reached. Check your connection."
        case .rejected(let reason): "YouTube refused the search: \(reason)"
        }
    }
}

private struct PresetChip: ButtonStyle {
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
