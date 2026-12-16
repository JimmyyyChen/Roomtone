import AVFoundation
import Combine
import CoreImage.CIFilterBuiltins
import Foundation
import Network
import SwiftUI

final class RoomHost: ObservableObject {
    enum Status: Equatable {
        case starting, waiting, connected, live, failed(String)

        var label: String {
            switch self {
            case .starting: tr("正在開啟包廂", "Opening room")
            case .waiting: tr("等待 iPhone", "Waiting for iPhone")
            case .connected: tr("iPhone 已連線", "iPhone connected")
            case .live: tr("收音中", "Mic live")
            case .failed: tr("無法開啟包廂", "Room unavailable")
            }
        }
    }

    /// The same room code every time the Mac app opens, so a paired phone finds the room again by itself.
    let ticket = RoomHost.rememberedTicket()

    private static func rememberedTicket() -> RoomTicket {
        let key = "RoomTicket"
        if let code = UserDefaults.standard.string(forKey: key), let ticket = RoomTicket(code: code) { return ticket }
        let ticket = RoomTicket()
        UserDefaults.standard.set(ticket.code, forKey: key)
        return ticket
    }
    @Published var webRemoteURL: URL? {
        didSet { pairingCode = makePairingCode() }
    }
    private(set) lazy var pairingCode = makePairingCode()

    private func makePairingCode() -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(ticket.qrPayload(webRemoteURL: webRemoteURL).utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 5, y: 5)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }

    @Published private(set) var status = Status.starting
    @Published private(set) var peak: Double = 0
    @Published private(set) var audioIssue: String?
    @Published private(set) var mixer = MixerLevels()
    @Published private(set) var songs = KaraokeQueue()
    private(set) var autoplaySong: KaraokeQueue.Entry.ID?

    var muted: Bool { mixer.muted }
    var voicePreset: VoicePreset { mixer.sound }

    private let audio = HostAudio()
    private var listener: NWListener?
    private var peers: [ObjectIdentifier: NWConnection] = [:]
    private var activePeer: NWConnection?
    private var session: UInt64?
    private var lastSequence: UInt32?
    private var mixerRevision: UInt32 = 0
    private var lastMixerEdit: UInt32 = 0
    private var songRevision: UInt32 = 0
    private var lastSongEdit: UInt32 = 0
    private var lastCheers: UInt32 = 0
    private var phoneToast: UUID?
    private var toastObserver: AnyCancellable?
    /// My songs on this Mac, for the phone's song book.
    private var library: [LibrarySong] = []
    private var libraryRevision: UInt32 = 0
    /// Apple Music and Spotify favorites on this Mac, for the song books on the phone and the web remote.
    private(set) var favorites: [FavoriteSong] = []
    private var favoritesRevision: UInt32 = 0
    /// The room's Spotify app, for friends signing in on the phone or the web remote.
    private(set) var spotifyClientID: String?
    private var heartbeats = 0
    /// Sings a song from My songs that the phone picked, by its `LibrarySong` id.
    var onPlaySaved: ((String) -> Void)?
    /// A remote key that works the song on stage: pause, key, vocals, lyrics and so on.
    var onControl: ((PlayerControl) -> Void)?
    /// A remote lined the lyrics up: the new shift, in seconds.
    var onLyricsTiming: ((Double) -> Void)?
    /// The song on stage, for the phone's remote.
    private var player = PlayerState()
    /// What the phone's remote just did, shown on the TV for a moment like a KTV machine's on-screen text.
    @Published private(set) var remoteNotice: RemoteNotice?
    private var clearNotice: DispatchWorkItem?

    struct RemoteNotice: Equatable {
        let id = UUID()
        let text: String
        var detail: String?
    }

    /// Shows what the remote did on the TV for a couple of seconds.
    func announce(_ text: String, _ detail: String? = nil) {
        remoteNotice = RemoteNotice(text: text, detail: detail)
        clearNotice?.cancel()
        let clear = DispatchWorkItem { [weak self] in self?.remoteNotice = nil }
        clearNotice = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: clear)
    }
    private var lastSeen = 0.0
    private var lastVoice = 0.0
    private var lastMeter = 0.0
    private var lastOutputRetry = 0.0
    private var watchdog: DispatchSourceTimer?

    func start() {
        guard listener == nil else { return }
        toastObserver = CheersCenter.shared.$revision.dropFirst().sink { [weak self] _ in self?.sendCheersState() }
        status = .starting
        do {
            try audio.start()
            let listener = try NWListener(using: .udp)
            listener.service = .init(name: ticket.serviceName, type: RoomTicket.serviceType)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, self.listener === listener else { return }
                switch state {
                case .ready: self.status = .waiting
                case .failed(let error): self.fail(error.localizedDescription)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            self.listener = listener
            listener.start(queue: .main)
            let watchdog = DispatchSource.makeTimerSource(queue: .main)
            watchdog.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
            watchdog.setEventHandler { [weak self] in self?.checkActivity() }
            self.watchdog = watchdog
            watchdog.resume()
        } catch {
            fail(error.localizedDescription)
        }
    }

    func dropPhone() {
        if let activePeer { close(activePeer) }
    }

    func setLevel(_ control: MixerControl, _ level: Double) {
        guard let percent = control.percent(level), mixer[control] != percent else { return }
        var levels = mixer
        levels[control] = percent
        applyMixer(levels)
        sendMixerSnapshot()
    }

    // Choosing the current sound again resets Echo and Reverb to its mix.
    func setVoicePreset(_ preset: VoicePreset) {
        var levels = mixer
        levels.select(preset)
        guard levels != mixer else { return }
        applyMixer(levels)
        sendMixerSnapshot()
    }

    func addSong(_ track: KaraokeTrack) {
        songs.add(track)
        songsChanged()
    }

    func removeSong(_ id: KaraokeQueue.Entry.ID) {
        songs.remove(id)
        songsChanged()
    }

    /// 插播: the song plays next, ahead of the others in line.
    func addSongNext(_ track: KaraokeTrack) {
        songs.addNext(track)
        songsChanged()
    }

    /// 插播 for a waiting song: it moves to the front of the line.
    func moveSongToFront(_ id: KaraokeQueue.Entry.ID) {
        guard songs.moveToFront(id) else { return }
        songsChanged()
    }

    /// Does what a remote asked, the phone app's or the web page's, and says so on the TV.
    func perform(_ command: SongCommand) {
        switch command {
        case .add(let video):
            guard !isQueued(video) else { return }
            let track = KaraokeTrack(video: video)
            addSong(track)
            announce(tr("已加入待播", "ADDED TO QUEUE"), songTitle(songs.upcoming.last))
        case .addSaved(let id):
            addSavedSong(id, next: false)
        case .next(let expected):
            guard songs.upcoming.first?.id == expected else { return }
            let name = songTitle(songs.upcoming.first)
            advanceSong(expected: expected)
            announce(tr("切歌 ▶▶", "SKIP ▶▶"), name)
        case .play(let video):
            let track = KaraokeTrack(video: video)
            loadSong(track, autoplay: true)
            announce(tr("立即播放", "PLAY NOW"), track.name)
        case .playSaved(let id):
            onPlaySaved?(id)
            announce(tr("立即播放", "PLAY NOW"), library.first { $0.id == id }?.title)
        case .addNext(let video):
            guard !isQueued(video) else { return }
            let track = KaraokeTrack(video: video)
            addSongNext(track)
            announce(tr("插播", "PLAYS NEXT"), track.name)
        case .addSavedNext(let id):
            addSavedSong(id, next: true)
        case .moveToFront(let id):
            let name = songTitle(songs.upcoming.first { $0.id == id })
            moveSongToFront(id)
            announce(tr("插播", "PLAYS NEXT"), name)
        case .remove(let id):
            let name = songTitle(songs.upcoming.first { $0.id == id })
            removeSong(id)
            announce(tr("刪除", "REMOVED"), name)
        case .control(let control): onControl?(control)
        case .lyricsTiming(let offset):
            onLyricsTiming?(offset)
            announce(tr("歌詞對時", "LYRICS TIMING"), LyricsLines.label(offset))
        }
    }

    private func isQueued(_ video: YouTubeVideo) -> Bool {
        songs.current?.video == video || songs.upcoming.contains { $0.video == video }
    }

    func addSavedSong(_ id: String, next: Bool) {
        guard let song = library.first(where: { $0.id == id }) else { return }
        if let video = song.video {
            perform(next ? .addNext(video) : .add(video))
            return
        }
        guard songs.current?.savedID != id, !songs.upcoming.contains(where: { $0.savedID == id }) else { return }
        songs.addSaved(id, next: next)
        songsChanged()
        announce(next ? tr("插播", "PLAYS NEXT") : tr("已加入待播", "ADDED TO QUEUE"), song.title)
    }

    func songTitle(_ entry: KaraokeQueue.Entry?) -> String? { entry?.title(in: library) }

    /// A level or voice sound set from a remote, said on the TV.
    func remoteLevel(_ control: MixerControl, _ level: Double) {
        let before = mixer
        setLevel(control, level)
        announceMixer(from: before)
    }

    func remoteSound(_ preset: VoicePreset) {
        let before = mixer
        setVoicePreset(preset)
        announceMixer(from: before)
    }

    /// The song on stage and My songs, for the web remote.
    var playerState: PlayerState { player }
    var librarySongs: [LibrarySong] { library }

    /// The lyrics on stage, which the phone gets once per song.
    private var lyrics: LyricsSheet?
    var lyricsID: String? { lyrics?.id }

    func setLyrics(_ sheet: LyricsSheet?) {
        guard sheet?.id != lyrics?.id else { return }
        lyrics = sheet
        sendLyrics()
    }

    /// Tells the phone what's on stage. Only changes are sent; heartbeats repeat the latest.
    func setPlayerState(_ state: PlayerState) {
        guard state != player else { return }
        player = state
        sendPlayerState()
    }

    /// Puts a different video in a waiting song's place, such as a backing track found for it.
    func replaceSong(_ id: KaraokeQueue.Entry.ID, with track: KaraokeTrack) {
        guard songs.replace(id, with: track) else { return }
        songsChanged()
    }

    /// Makes the song the current one. With autoplay it starts as soon as it loads.
    func loadSong(_ track: KaraokeTrack, autoplay: Bool = false) {
        songs.load(track)
        autoplaySong = autoplay ? songs.current?.id : nil
        songsChanged()
    }

    func loadSavedSong(_ id: String) {
        songs.loadSaved(id)
        autoplaySong = songs.current?.id
        songsChanged()
    }

    func advanceSong(expected: KaraokeQueue.Entry.ID) {
        guard songs.upcoming.first?.id == expected else { return }
        var next = songs
        guard next.advance() else { return }
        autoplaySong = next.current?.id
        songs = next
        songsChanged()
    }

    private func songsChanged() {
        songRevision &+= 1
        sendSongs()
    }

    /// Shares My songs with the phone.
    func setLibrary(_ songs: [LibrarySong]) {
        guard songs != library else { return }
        library = songs
        var updated = self.songs
        updated.removeUnavailableFiles(Set(songs.map(\.id)))
        if updated != self.songs {
            self.songs = updated
            songsChanged()
        }
        libraryRevision &+= 1
        sendLibrary()
    }

    private func accept(_ connection: NWConnection) {
        guard peers.count < 12 else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        peers[id] = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .failed, .cancelled: self.close(connection)
            default: break
            }
        }
        connection.start(queue: .main)
        read(connection)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak connection] in
            guard let self, let connection, self.activePeer !== connection else { return }
            self.close(connection)
        }
    }

    private func read(_ connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] bytes, _, _, error in
            guard let self, let connection, self.peers[ObjectIdentifier(connection)] != nil else { return }
            if error != nil {
                self.close(connection)
                return
            }
            if let bytes, let packet = RoomPacket.open(bytes, with: self.ticket.key) {
                self.handle(packet, from: connection)
            }
            if self.peers[ObjectIdentifier(connection)] != nil { self.read(connection) }
        }
    }

    private func handle(_ packet: RoomPacket, from connection: NWConnection) {
        if packet.kind == .hello {
            if let activePeer, activePeer !== connection {
                send(.busy, to: connection, session: packet.session, closeAfterSend: true)
                return
            }
            if session != packet.session {
                session = packet.session
                lastSequence = nil
                lastMixerEdit = 0
                lastSongEdit = 0
                lastCheers = 0
                phoneToast = nil
                activePeer = connection
                status = .connected
            }
            lastSeen = uptime
            send(.welcome, to: connection, session: packet.session)
            sendMixerSnapshot()
            sendSongs()
            sendLibrary()
            sendFavorites()
            sendPlayerState()
            sendLyrics()
            return
        }

        guard activePeer === connection, packet.session == session else { return }
        switch packet.kind {
        case .voice:
            if let lastSequence, Int32(bitPattern: packet.sequence &- lastSequence) <= 0 { return }
            lastSequence = packet.sequence
            lastSeen = uptime
            lastVoice = lastSeen
            if status != .live { status = .live }
            audio.ring.enabled.store(true, ordering: .releasing)
            audio.ring.write(packet.samples)
            if lastSeen - lastMeter > 0.08 {
                lastMeter = lastSeen
                let input = Float(packet.samples.map { abs(Int($0)) }.max() ?? 0) / 32768
                peak = Double(HostAudio.amplify(input))
            }
        case .heartbeat:
            lastSeen = uptime
            send(.welcome, to: connection, session: packet.session)
            sendMixerSnapshot()
            sendSongs()
            sendPlayerState()
            sendCheersState()
            // My songs change rarely: send them again now and then, in case a page was lost.
            heartbeats += 1
            if heartbeats % 4 == 0 { sendLibrary() }
            if heartbeats % 8 == 4 { sendLyrics() }
            if heartbeats % 16 == 2 { sendFavorites() }
        case .mixerPatch:
            guard let patch = packet.patch else { return }
            if Int32(bitPattern: packet.sequence &- lastMixerEdit) > 0 {
                lastMixerEdit = packet.sequence
                let before = mixer
                applyMixer(patch.applying(to: mixer))
                announceMixer(from: before)
            }
            lastSeen = uptime
            sendMixerSnapshot()
        case .songCommand:
            guard let data = packet.songPayload,
                  let command = try? JSONDecoder().decode(SongCommand.self, from: data) else { return }
            if Int32(bitPattern: packet.sequence &- lastSongEdit) > 0 {
                let revision = songRevision
                lastSongEdit = packet.sequence
                perform(command)
                if revision == songRevision { sendSongs() }
            } else {
                sendSongs()
            }
            lastSeen = uptime
        case .cheers:
            // Duplicate datagrams get another receipt and never add another guest.
            if Int32(bitPattern: packet.sequence &- lastCheers) > 0 {
                lastCheers = packet.sequence
                phoneToast = nil
                phoneToast = CheersCenter.shared.join(as: .phone(packet.session))
            }
            sendCheersState()
            lastSeen = uptime
        case .leave: close(connection)
        default: break
        }
    }

    private var uptime: Double { ProcessInfo.processInfo.systemUptime }

    private func sendCheersState() {
        guard let activePeer, let session, let phoneToast,
              let state = CheersCenter.shared.snapshot(for: phoneToast),
              state.phase == .gathering || state.startsIn > -CheersCenter.duration,
              let payload = try? JSONEncoder().encode(state),
              let data = RoomPacket(.cheersState, session: session, sequence: lastCheers,
                                    songPayload: payload).seal(with: ticket.key) else { return }
        activePeer.send(content: data, completion: .idempotent)
    }

    private func checkActivity() {
        guard let activePeer else { return }
        if uptime - lastSeen > 3 {
            close(activePeer)
            return
        }
        if status == .live, uptime - lastVoice > 0.25 {
            status = .connected
            audio.ring.enabled.store(false, ordering: .releasing)
            peak = 0
        }
        if !audio.isRunning, uptime - lastOutputRetry > 1 {
            lastOutputRetry = uptime
            do {
                try audio.start()
                audioIssue = nil
            } catch {
                audioIssue = "Mic output is unavailable. Check the Mac’s Sound output settings."
            }
        }
    }

    private func send(_ kind: RoomPacket.Kind, to connection: NWConnection, session: UInt64, closeAfterSend: Bool = false) {
        guard let data = RoomPacket(kind, session: session).seal(with: ticket.key) else { return }
        connection.send(content: data, completion: .contentProcessed { [weak self, weak connection] _ in
            if closeAfterSend, let connection { self?.close(connection) }
        })
    }

    private func sendMixerSnapshot() {
        guard let activePeer, let session else { return }
        let snapshot = MixerSnapshot(levels: mixer, acknowledgedEdit: lastMixerEdit)
        let packet = RoomPacket(snapshot: snapshot, session: session, revision: mixerRevision)
        guard let data = packet.seal(with: ticket.key) else { return }
        activePeer.send(content: data, completion: .idempotent)
    }

    private func sendSongs() {
        guard let activePeer, let session else { return }
        let encoder = JSONEncoder()
        for page in SongQueuePage.pages(for: songs, acknowledging: lastSongEdit) {
            guard let payload = try? encoder.encode(page),
                  let data = RoomPacket(.songQueuePage, session: session, sequence: songRevision,
                                        songPayload: payload).seal(with: ticket.key) else { continue }
            activePeer.send(content: data, completion: .idempotent)
        }
    }

    /// Says on the TV which level the remote changed, as a bar like an old TV's volume.
    private func announceMixer(from before: MixerLevels) {
        if before.sound != mixer.sound { return announce(tr("音效", "SOUND"), mixer.sound.title) }
        if before.muted != mixer.muted {
            return announce(mixer.muted ? tr("麥克風靜音", "MIC MUTED") : tr("麥克風開啟", "MIC ON"))
        }
        for control in [MixerControl.music, .mic, .echo, .reverb, .effect, .noiseReduction] where before[control] != mixer[control] {
            let value = mixer.level(control)
            let bars = Int((value * 10).rounded())
            let name: String = switch control {
            case .music: tr("音樂", "MUSIC")
            case .mic: tr("麥克風", "MIC")
            case .echo: tr("迴音", "ECHO")
            case .reverb: tr("殘響", "REVERB")
            case .effect: tr("效果", "EFFECT")
            default: tr("降噪", "CLEANUP")
            }
            return announce(name, String(repeating: "█", count: bars) + String(repeating: "░", count: 10 - bars)
                            + " \(Int((value * 100).rounded()))")
        }
    }

    private func sendPlayerState() {
        guard let activePeer, let session, let payload = try? JSONEncoder().encode(player),
              let data = RoomPacket(.playerState, session: session, sequence: 0,
                                    songPayload: payload).seal(with: ticket.key) else { return }
        activePeer.send(content: data, completion: .idempotent)
    }

    private func sendLyrics() {
        guard let activePeer, let session, let lyrics else { return }
        let encoder = JSONEncoder()
        for page in LyricsPage.pages(for: lyrics) {
            guard let payload = try? encoder.encode(page),
                  let data = RoomPacket(.lyricsPage, session: session, sequence: 0,
                                        songPayload: payload).seal(with: ticket.key) else { continue }
            activePeer.send(content: data, completion: .idempotent)
        }
    }

    private func sendLibrary() {
        guard let activePeer, let session else { return }
        let encoder = JSONEncoder()
        for page in SongLibraryPage.pages(for: library) {
            guard let payload = try? encoder.encode(page),
                  let data = RoomPacket(.songLibraryPage, session: session, sequence: libraryRevision,
                                        songPayload: payload).seal(with: ticket.key) else { continue }
            activePeer.send(content: data, completion: .idempotent)
        }
    }

    /// Shares Apple Music and Spotify favorites with the phone.
    func setFavorites(_ songs: [FavoriteSong], spotifyClientID: String?) {
        guard songs != favorites || spotifyClientID != self.spotifyClientID else { return }
        favorites = songs
        self.spotifyClientID = spotifyClientID
        favoritesRevision &+= 1
        sendFavorites()
    }

    private func sendFavorites() {
        guard let activePeer, let session else { return }
        // The phone gets the first ones from each service, to keep the network quiet for the mic.
        let limit = FavoritesPage.limitPerSource
        let phone = Array(favorites.filter { $0.source == .appleMusic }.prefix(limit))
            + Array(favorites.filter { $0.source == .spotify }.prefix(limit))
        let encoder = JSONEncoder()
        for page in FavoritesPage.pages(for: phone, spotifyClientID: spotifyClientID) {
            guard let payload = try? encoder.encode(page),
                  let data = RoomPacket(.favoritesPage, session: session, sequence: favoritesRevision,
                                        songPayload: payload).seal(with: ticket.key) else { continue }
            activePeer.send(content: data, completion: .idempotent)
        }
    }

    private func applyMixer(_ levels: MixerLevels) {
        let previous = mixer
        guard previous != levels else { return }
        mixer = levels
        mixerRevision &+= 1
        if previous[.mic] != levels[.mic] || previous.muted != levels.muted {
            audio.setVolume(levels.muted ? 0 : levels.level(.mic))
        }
        if previous[.noiseReduction] != levels[.noiseReduction] {
            audio.setVocalNoiseReduction(levels.level(.noiseReduction))
        }
        if previous[.sound] != levels[.sound] { audio.setPreset(levels.sound) }
        if previous[.effect] != levels[.effect] { audio.setEffectAmount(levels.level(.effect)) }
        if previous[.echo] != levels[.echo] { audio.setEchoMix(levels.level(.echo)) }
        if previous[.reverb] != levels[.reverb] { audio.setReverbMix(levels.level(.reverb)) }
    }

    private func close(_ connection: NWConnection) {
        guard peers.removeValue(forKey: ObjectIdentifier(connection)) != nil else { return }
        connection.cancel()
        if activePeer === connection {
            activePeer = nil
            session = nil
            lastSequence = nil
            audio.ring.enabled.store(false, ordering: .releasing)
            peak = 0
            audioIssue = nil
            status = .waiting
        }
    }

    private func fail(_ message: String) {
        listener?.cancel()
        listener = nil
        watchdog?.cancel()
        watchdog = nil
        for peer in Array(peers.values) { close(peer) }
        status = .failed(message)
    }

}
