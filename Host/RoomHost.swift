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
            case .waiting: tr("等待麥克風", "Waiting for a mic")
            case .connected: tr("麥克風已連線", "Mic connected")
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
    /// The loudest mic right now.
    @Published private(set) var peak: Double = 0
    /// Every phone or iPad in the room, by mic number.
    @Published private(set) var mics: [Mic] = []

    struct Mic: Equatable, Identifiable {
        /// 1 to `RoomWelcome.maxMics`.
        let number: Int
        let name: String
        var live: Bool
        var peak: Double
        var id: Int { number }
    }
    @Published private(set) var audioIssue: String?
    @Published private(set) var mixer = MixerLevels()
    @Published private(set) var songs = KaraokeQueue()
    private(set) var autoplaySong: KaraokeQueue.Entry.ID?

    var muted: Bool { mixer.muted }
    var voicePreset: VoicePreset { mixer.sound }

    private let audio = HostAudio()
    private var listener: NWListener?
    private var peers: [ObjectIdentifier: NWConnection] = [:]
    /// The phones and iPads singing in the room, each on its own mic number and its own lane in the mix.
    private var singers: [Singer] = []
    /// The mic number each device had last, so it gets the same one back after a lock or a dropped connection.
    private var rememberedMics: [String: Int] = [:]
    private var mixerRevision: UInt32 = 0
    private var songRevision: UInt32 = 0
    private var toastObserver: AnyCancellable?
    /// My songs on this Mac, for the phone's song book.
    private var library: [LibrarySong] = []
    private var libraryRevision: UInt32 = 0
    /// Apple Music and Spotify favorites on this Mac, for the song books on the phone and the web remote.
    private(set) var favorites: [FavoriteSong] = []
    private var favoritesRevision: UInt32 = 0
    /// The room's Spotify app, for friends signing in on the phone or the web remote.
    private(set) var spotifyClientID: String?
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

    /// Lets every mic go, or only the one with this number.
    func dropPhone(_ number: Int? = nil) {
        for singer in singers where number == nil || singer.slot + 1 == number { close(singer.connection) }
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
            guard let self, let connection, self.singer(for: connection) == nil else { return }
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

    private func singer(for connection: NWConnection) -> Singer? {
        singers.first { $0.connection === connection }
    }

    /// The device's last mic number if it's free, else the lowest free one.
    private func freeSlot(preferring wanted: Int?) -> Int? {
        let taken = Set(singers.map(\.slot))
        if let wanted, !taken.contains(wanted) { return wanted }
        return (0..<RoomWelcome.maxMics).first { !taken.contains($0) }
    }

    private func handle(_ packet: RoomPacket, from connection: NWConnection) {
        if packet.kind == .hello {
            if let singer = singer(for: connection) {
                guard singer.session == packet.session else { return }
                singer.lastSeen = uptime
                sendWelcome(to: singer)
                return
            }
            let hello = packet.songPayload.flatMap { try? JSONDecoder().decode(RoomHello.self, from: $0) }
            let device = hello?.device ?? String(packet.session)
            // The same phone back on a new connection: its old one is only a leftover.
            for old in singers where old.device == device { close(old.connection) }
            guard let slot = freeSlot(preferring: rememberedMics[device]) else {
                send(.busy, to: connection, session: packet.session, closeAfterSend: true)
                return
            }
            let singer = Singer(connection: connection, session: packet.session, device: device,
                                name: hello?.name ?? "iPhone", slot: slot)
            singer.lastSeen = uptime
            singers.append(singer)
            singers.sort { $0.slot < $1.slot }
            rememberedMics[device] = slot
            micsChanged()
            announce(tr("麥克風 \(slot + 1) 已連線", "MIC \(slot + 1) CONNECTED"), singer.name)
            // Everyone hears the new count.
            for other in singers { sendWelcome(to: other) }
            sendMixerSnapshot(to: singer)
            sendSongs(to: singer)
            sendLibrary(to: singer)
            sendFavorites(to: singer)
            sendPlayerState(to: singer)
            sendLyrics(to: singer)
            return
        }

        guard let singer = singer(for: connection), packet.session == singer.session else { return }
        singer.lastSeen = uptime
        switch packet.kind {
        case .voice:
            if let last = singer.lastSequence, Int32(bitPattern: packet.sequence &- last) <= 0 { return }
            singer.lastSequence = packet.sequence
            singer.lastVoice = uptime
            let ring = audio.lanes[singer.slot].ring
            ring.enabled.store(true, ordering: .releasing)
            ring.write(packet.samples)
            var changed = false
            if !singer.live {
                singer.live = true
                changed = true
            }
            if uptime - singer.lastMeter > 0.08 {
                singer.lastMeter = uptime
                let input = Float(packet.samples.map { abs(Int($0)) }.max() ?? 0) / 32768
                singer.peak = Double(HostAudio.amplify(input))
                changed = true
            }
            if changed { micsChanged() }
        case .heartbeat:
            sendWelcome(to: singer)
            sendMixerSnapshot(to: singer)
            sendSongs(to: singer)
            sendPlayerState(to: singer)
            sendCheersState(to: singer)
            // My songs change rarely: send them again now and then, in case a page was lost.
            singer.heartbeats += 1
            if singer.heartbeats % 4 == 0 { sendLibrary(to: singer) }
            if singer.heartbeats % 8 == 4 { sendLyrics(to: singer) }
            if singer.heartbeats % 16 == 2 { sendFavorites(to: singer) }
        case .mixerPatch:
            guard let patch = packet.patch else { return }
            if Int32(bitPattern: packet.sequence &- singer.lastMixerEdit) > 0 {
                singer.lastMixerEdit = packet.sequence
                let before = mixer
                applyMixer(patch.applying(to: mixer))
                announceMixer(from: before)
            }
            // Everyone's remote shows the new levels; this one also learns its edit arrived.
            sendMixerSnapshot()
        case .songCommand:
            guard let data = packet.songPayload,
                  let command = try? JSONDecoder().decode(SongCommand.self, from: data) else { return }
            if Int32(bitPattern: packet.sequence &- singer.lastSongEdit) > 0 {
                let revision = songRevision
                singer.lastSongEdit = packet.sequence
                perform(command)
                if revision == songRevision { sendSongs(to: singer) }
            } else {
                sendSongs(to: singer)
            }
        case .cheers:
            // Duplicate datagrams get another receipt and never add another guest.
            if Int32(bitPattern: packet.sequence &- singer.lastCheers) > 0 {
                singer.lastCheers = packet.sequence
                singer.toast = nil
                singer.toast = CheersCenter.shared.join(as: .phone(packet.session))
            }
            sendCheersState(to: singer)
        case .leave: close(connection)
        default: break
        }
    }

    private var uptime: Double { ProcessInfo.processInfo.systemUptime }

    /// One singer, or everyone when nil.
    private func targets(_ singer: Singer?) -> [Singer] {
        singer.map { [$0] } ?? singers
    }

    private func micsChanged() {
        let next = singers.map { Mic(number: $0.slot + 1, name: $0.name, live: $0.live, peak: $0.live ? $0.peak : 0) }
        if next != mics { mics = next }
        let loudest = next.map(\.peak).max() ?? 0
        if loudest != peak { peak = loudest }
        if case .failed = status { return }
        let state: Status = singers.contains { $0.live } ? .live : singers.isEmpty ? .waiting : .connected
        if state != status { status = state }
    }

    private func sendWelcome(to singer: Singer) {
        let welcome = RoomWelcome(mic: singer.slot + 1, mics: singers.count)
        guard let payload = try? JSONEncoder().encode(welcome),
              let data = RoomPacket(.welcome, session: singer.session, sequence: 0, songPayload: payload).seal(with: ticket.key)
        else { return }
        singer.connection.send(content: data, completion: .idempotent)
    }

    private func sendCheersState(to only: Singer? = nil) {
        for singer in targets(only) {
            guard let toast = singer.toast,
                  let state = CheersCenter.shared.snapshot(for: toast),
                  state.phase == .gathering || state.startsIn > -CheersCenter.duration,
                  let payload = try? JSONEncoder().encode(state),
                  let data = RoomPacket(.cheersState, session: singer.session, sequence: singer.lastCheers,
                                        songPayload: payload).seal(with: ticket.key) else { continue }
            singer.connection.send(content: data, completion: .idempotent)
        }
    }

    private func checkActivity() {
        var changed = false
        for singer in singers {
            if uptime - singer.lastSeen > 3 {
                close(singer.connection)
                continue
            }
            if singer.live, uptime - singer.lastVoice > 0.25 {
                singer.live = false
                singer.peak = 0
                audio.lanes[singer.slot].ring.enabled.store(false, ordering: .releasing)
                changed = true
            }
        }
        if changed { micsChanged() }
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

    private func sendMixerSnapshot(to only: Singer? = nil) {
        for singer in targets(only) {
            let snapshot = MixerSnapshot(levels: mixer, acknowledgedEdit: singer.lastMixerEdit)
            let packet = RoomPacket(snapshot: snapshot, session: singer.session, revision: mixerRevision)
            guard let data = packet.seal(with: ticket.key) else { continue }
            singer.connection.send(content: data, completion: .idempotent)
        }
    }

    private func sendSongs(to only: Singer? = nil) {
        let encoder = JSONEncoder()
        for singer in targets(only) {
            for page in SongQueuePage.pages(for: songs, acknowledging: singer.lastSongEdit) {
                guard let payload = try? encoder.encode(page),
                      let data = RoomPacket(.songQueuePage, session: singer.session, sequence: songRevision,
                                            songPayload: payload).seal(with: ticket.key) else { continue }
                singer.connection.send(content: data, completion: .idempotent)
            }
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

    private func sendPlayerState(to only: Singer? = nil) {
        guard let payload = try? JSONEncoder().encode(player) else { return }
        for singer in targets(only) {
            guard let data = RoomPacket(.playerState, session: singer.session, sequence: 0,
                                        songPayload: payload).seal(with: ticket.key) else { continue }
            singer.connection.send(content: data, completion: .idempotent)
        }
    }

    private func sendLyrics(to only: Singer? = nil) {
        guard let lyrics else { return }
        let encoder = JSONEncoder()
        let payloads = LyricsPage.pages(for: lyrics).compactMap { try? encoder.encode($0) }
        for singer in targets(only) {
            for payload in payloads {
                guard let data = RoomPacket(.lyricsPage, session: singer.session, sequence: 0,
                                            songPayload: payload).seal(with: ticket.key) else { continue }
                singer.connection.send(content: data, completion: .idempotent)
            }
        }
    }

    private func sendLibrary(to only: Singer? = nil) {
        let encoder = JSONEncoder()
        let payloads = SongLibraryPage.pages(for: library).compactMap { try? encoder.encode($0) }
        for singer in targets(only) {
            for payload in payloads {
                guard let data = RoomPacket(.songLibraryPage, session: singer.session, sequence: libraryRevision,
                                            songPayload: payload).seal(with: ticket.key) else { continue }
                singer.connection.send(content: data, completion: .idempotent)
            }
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

    private func sendFavorites(to only: Singer? = nil) {
        // The phone gets the first ones from each service, to keep the network quiet for the mic.
        let limit = FavoritesPage.limitPerSource
        let phone = Array(favorites.filter { $0.source == .appleMusic }.prefix(limit))
            + Array(favorites.filter { $0.source == .spotify }.prefix(limit))
        let encoder = JSONEncoder()
        let payloads = FavoritesPage.pages(for: phone, spotifyClientID: spotifyClientID).compactMap { try? encoder.encode($0) }
        for singer in targets(only) {
            for payload in payloads {
                guard let data = RoomPacket(.favoritesPage, session: singer.session, sequence: favoritesRevision,
                                            songPayload: payload).seal(with: ticket.key) else { continue }
                singer.connection.send(content: data, completion: .idempotent)
            }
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
        guard let index = singers.firstIndex(where: { $0.connection === connection }) else { return }
        let singer = singers.remove(at: index)
        audio.lanes[singer.slot].ring.enabled.store(false, ordering: .releasing)
        if singers.isEmpty { audioIssue = nil }
        micsChanged()
        for other in singers { sendWelcome(to: other) }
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

/// One phone or iPad in the room: what the Mac keeps for it, apart from the others.
private final class Singer {
    let connection: NWConnection
    let session: UInt64
    let device: String
    let name: String
    /// 0-based; the mic number is one more. Also its lane in `HostAudio`.
    let slot: Int
    var lastSequence: UInt32?
    var lastMixerEdit: UInt32 = 0
    var lastSongEdit: UInt32 = 0
    var lastCheers: UInt32 = 0
    var toast: UUID?
    var lastSeen = 0.0
    var lastVoice = 0.0
    var lastMeter = 0.0
    var live = false
    var peak: Double = 0
    var heartbeats = 0

    init(connection: NWConnection, session: UInt64, device: String, name: String, slot: Int) {
        self.connection = connection
        self.session = session
        self.device = device
        self.name = name
        self.slot = slot
    }
}
