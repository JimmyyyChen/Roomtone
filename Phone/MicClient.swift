import AVFAudio
import Foundation
import Network
import Security
import SwiftUI

/// The last room this phone joined, kept in the Keychain, so it finds the room again after a lock or a relaunch.
enum RoomMemory {
    private static let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                              kSecAttrService as String: "app.roomtone.karaoke.mic.room",
                                              kSecAttrAccount as String: "last-room"]

    static var code: String? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ code: String) {
        guard code != self.code else { return }
        forget()
        var add = item
        add[kSecValueData as String] = Data(code.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func forget() { SecItemDelete(item as CFDictionary) }
}

@MainActor
final class MicClient: ObservableObject {
    enum State: Equatable {
        case idle, searching, connecting, ready, live, issue(String)
    }

    @Published private(set) var state = State.idle
    @Published private(set) var meter: Double = 0
    @Published private(set) var permissionPending = false
    /// Finding the last room again by itself, after a lock, a relaunch or a dropped connection.
    @Published private(set) var reconnecting = false
    /// Which mic this device is in the room (1 to 4), and how many are in, as the Mac last said.
    @Published private(set) var micNumber: Int?
    @Published private(set) var micsInRoom = 0
    private var busyRetries = 0
    @Published private(set) var mixer: MixerLevels?
    @Published private(set) var songs: KaraokeQueue?
    @Published private(set) var songEditPending = false
    @Published private(set) var toast: CheersSnapshot?
    /// The songs saved on the Mac (我的歌曲), once they've come in.
    @Published private(set) var library: [LibrarySong]?
    /// The Mac's Apple Music and Spotify favorites, once they've come in.
    @Published private(set) var favorites: [FavoriteSong]?
    /// The room's Spotify app, so a friend can sign in to their own Spotify here.
    @Published private(set) var spotifyClientID: String?
    /// The song on the Mac's stage, once the Mac has said, and when that was.
    @Published private(set) var player: PlayerState?
    private(set) var playerAt = Date()
    /// The lyrics on stage, once every part has come in.
    @Published private(set) var lyrics: LyricsSheet?
    private var lyricsReceiver = LyricsReceiver()
    private var ticket: RoomTicket?
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var heartbeat: Timer?
    private var timeout: DispatchWorkItem?
    private var microphone: MicCapture?
    private var packetTimer: DispatchSourceProtocol?
    private var attempt = UUID()
    private var session: UInt64 = 0
    private var sequence = VoiceSequence()
    private var lastWelcome = 0.0
    private var remoteMixer = RemoteMixer()
    private var songReceiver = SongQueueReceiver()
    private var libraryReceiver = SongLibraryReceiver()
    private var favoritesReceiver = FavoritesReceiver()
    private var songEdit: UInt32 = 0
    private var pendingSong: Data?
    private var interruption: NSObjectProtocol?

    init() {
        interruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] notification in
            if notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                Task { @MainActor in self?.mute() }
            }
        }
    }

    deinit {
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        heartbeat?.invalidate()
        packetTimer?.cancel()
        timeout?.cancel()
        browser?.cancel()
        connection?.cancel()
    }

    func join(_ code: String) {
        busyRetries = 0
        join(code, again: false)
    }

    /// Picks the last room up again: when the app opens and when it comes back to the front.
    func resume() {
        switch state {
        case .idle, .issue:
            if let code = RoomMemory.code {
                busyRetries = 0
                join(code, again: true)
            }
        default: break
        }
    }

    /// Going to the background: let the room go now, so the Mac frees the mic; `resume` finds it again.
    func suspend() {
        switch state {
        case .idle, .issue: break
        default: leave(forget: false)
        }
    }

    private func join(_ code: String, again: Bool) {
        reset()
        reconnecting = again
        guard let ticket = RoomTicket(code: code) else {
            state = .issue(tr("配對碼無效，請重新掃描 Mac 上的 QR Code。", "That pairing code is invalid. Scan the QR code on the Mac."))
            return
        }
        self.ticket = ticket
        state = .searching
        let parameters = NWParameters.udp
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjour(type: RoomTicket.serviceType, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            DispatchQueue.main.async {
                guard let self, let browser, self.browser === browser,
                      let endpoint = results.map({ $0.endpoint }).first(where: { endpoint in
                    if case .service(let name, _, _, _) = endpoint { return name == ticket.serviceName }
                    return false
                }) else { return }
                browser.cancel()
                self.browser = nil
                self.connect(endpoint, ticket: ticket)
            }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] browserState in
            DispatchQueue.main.async {
                guard let self, let browser, self.browser === browser else { return }
                if case .failed(let error) = browserState { self.fail(error.localizedDescription) }
                // kDNSServiceErr_PolicyDenied. Bonjour reports this when Local Network access is off.
                if case .waiting(.dns(-65570)) = browserState {
                    self.fail(tr("請在「設定」中允許取用區域網路後再試一次。", "Allow Local Network access in Settings, then try again."))
                }
            }
        }
        self.browser = browser
        browser.start(queue: .main)
        let attempt = self.attempt
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.attempt == attempt else { return }
            self.fail(again
                ? tr("找不到上次的包廂。請確認 Mac 上的 Roomtone 已開啟、兩台裝置在同一個 Wi-Fi，或重新掃描。",
                     "Couldn’t find your last room. Check that Roomtone is open on the Mac and both are on the same Wi‑Fi, or scan again.")
                : tr("找不到 Mac。請確認 Roomtone 已開啟，且兩台裝置在同一個 Wi-Fi。", "Mac room unavailable. Open Roomtone on the Mac and check that both devices use the same Wi‑Fi."))
        }
        self.timeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: timeout)
    }

    func editSongs(_ command: SongCommand) {
        guard songs != nil, !songEditPending, let payload = try? JSONEncoder().encode(command) else { return }
        songEdit &+= 1
        pendingSong = payload
        songEditPending = true
        sendPendingSong()
    }

    /// A remote key that works the song on stage.
    func control(_ control: PlayerControl) {
        editSongs(.control(control))
    }

    /// Lines the lyrics up with the singing. Only the newest timing is sent, once the Mac has taken the last one.
    func setLyricsTiming(_ offset: Double) {
        wantedLyricsOffset = offset
        sendLyricsTiming()
    }

    private var wantedLyricsOffset: Double?

    private func sendLyricsTiming() {
        guard let offset = wantedLyricsOffset else { return }
        guard !songEditPending else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.sendLyricsTiming() }
            return
        }
        wantedLyricsOffset = nil
        editSongs(.lyricsTiming(offset))
    }

    /// Retries use the same sequence until the Mac acknowledges this glass.
    @discardableResult
    func cheers() -> Bool {
        guard let ticket, let connection else { return false }
        toast = nil
        cheersCount &+= 1
        if cheersCount == 0 { cheersCount = 1 }
        let sequence = cheersCount
        guard let data = RoomPacket(.cheers, session: session, sequence: sequence).seal(with: ticket.key) else { return false }
        connection.send(content: data, completion: .idempotent)
        for delay in [0.09, 0.24, 0.48] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.connection === connection, self.cheersCount == sequence, self.toast == nil else { return }
                connection.send(content: data, completion: .idempotent)
            }
        }
        return true
    }
    private var cheersCount: UInt32 = 0

    func toggleMic() {
        if state == .live {
            mute()
            return
        }
        guard state == .ready, !permissionPending else { return }
        permissionPending = true
        let attempt = self.attempt
        Task { @MainActor in
            let granted = await AVAudioApplication.requestRecordPermission()
            guard self.attempt == attempt else { return }
            permissionPending = false
            guard state == .ready else { return }
            guard granted else {
                fail(tr("請在「設定」中允許取用麥克風，然後重新連線。", "Allow microphone access in Settings, then join the room again."))
                return
            }
            do {
                try startCapture()
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    func mute() {
        let wasLive = state == .live
        packetTimer?.cancel()
        packetTimer = nil
        microphone?.stop()
        microphone = nil
        meter = 0
        if wasLive { state = .ready }
    }

    /// Leaves the room. Unless the phone is only going to the background, it also forgets the room.
    func leave(forget: Bool = true) {
        if forget { RoomMemory.forget() }
        if let connection, let ticket,
           let data = RoomPacket(.leave, session: session).seal(with: ticket.key) {
            connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
            reset(cancelConnection: false)
        } else {
            reset()
        }
        state = .idle
    }

    func setMixerLevel(_ control: MixerControl, _ level: Double) {
        guard state == .ready || state == .live, remoteMixer.edit(control, level: level) else { return }
        mixer = remoteMixer.levels
        sendPendingMixerEdit()
    }

    func selectSound(_ sound: VoicePreset) {
        guard state == .ready || state == .live, remoteMixer.select(sound) else { return }
        mixer = remoteMixer.levels
        sendPendingMixerEdit()
    }

    #if ROOMTONE_DEMO
    /// For screenshots in the simulator: build with `SWIFT_ACTIVE_COMPILATION_CONDITIONS=ROOMTONE_DEMO`
    /// and launch with `-RoomtoneDemo YES`. It looks joined, with a few songs.
    /// Nothing is sent anywhere.
    func showDemo() {
        state = .ready
        mixer = remoteMixer.levels
        let tracks = KaraokeTrack.catalog
        songs = KaraokeQueue(current: KaraokeQueue.Entry(track: tracks[0]),
                             upcoming: tracks.dropFirst().map { KaraokeQueue.Entry(track: $0) })
        library = tracks.enumerated().map { index, track in
            LibrarySong(id: track.video.id, title: track.name, video: track.video, backing: index.isMultiple(of: 2))
        } + [LibrarySong(id: "fdemo", title: "我的錄音 Home recording.m4a", video: nil, backing: false)]
        favorites = [("小幸運", "田馥甄"), ("告白氣球", "周杰倫"), ("修煉愛情", "林俊傑")].map {
            FavoriteSong(title: $0.0, artist: $0.1, source: .appleMusic)
        } + [("浪子回頭", "茄子蛋"), ("Slow (Remastered)", "落日飛車")].map {
            FavoriteSong(title: $0.0, artist: $0.1, source: .spotify)
        }
        player = PlayerState(title: tracks[0].name, saved: true, playing: true, position: 83, duration: 269,
                             semitones: 1, karaoke: true, karaokePending: true, lyricsAvailable: true, lyricsShown: true,
                             lyricsSize: 1.2, vocals: .making, karaokePercent: 45, karaokeMinutes: 2,
                             lyricsID: "demo", lyricsOffset: 0, exactPosition: 83)
        playerAt = Date()
        // Made-up lines, timed like a real song.
        let words = ["夜裡的燈還亮著", "街口的風吹過來", "我們說好不回頭", "把今天唱成歌", "副歌開始了", "大聲一點沒關係",
                     "所有的話都在這裡", "唱給你聽", "第二段慢慢來", "窗外下著小雨", "杯子碰在一起", "這一句最高音",
                     "再唱一次副歌", "大聲一點沒關係", "所有的話都在這裡", "唱給你聽", "謝謝你在這裡"]
        lyrics = LyricsSheet(id: "demo", lines: words.enumerated().map { index, text in
            LyricsLine(start: 60 + Double(index) * 4.5, text: text)
        })
    }
    #endif

    private func connect(_ endpoint: NWEndpoint, ticket: RoomTicket) {
        state = .connecting
        let connection = NWConnection(to: endpoint, using: .udp)
        self.connection = connection
        session = UInt64.random(in: 1...UInt64.max)
        sequence = VoiceSequence()
        lastWelcome = ProcessInfo.processInfo.systemUptime
        connection.stateUpdateHandler = { [weak self, weak connection] connectionState in
            DispatchQueue.main.async {
                guard let self, let connection, self.connection === connection else { return }
                switch connectionState {
                case .ready:
                    self.receive(connection, ticket: ticket)
                    self.sendHeartbeat()
                    self.heartbeat = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                        Task { @MainActor in self?.sendHeartbeat() }
                    }
                case .failed(let error):
                    self.fail(error.localizedDescription)
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    private func receive(_ connection: NWConnection, ticket: RoomTicket) {
        connection.receiveMessage { [weak self, weak connection] bytes, _, _, error in
            DispatchQueue.main.async {
                guard let self, let connection, self.connection === connection else { return }
                if let error {
                    self.fail(error.localizedDescription)
                    return
                }
                if let bytes, let packet = RoomPacket.open(bytes, with: ticket.key), packet.session == self.session {
                    switch packet.kind {
                    case .welcome:
                        self.lastWelcome = ProcessInfo.processInfo.systemUptime
                        if let payload = packet.songPayload,
                           let welcome = try? JSONDecoder().decode(RoomWelcome.self, from: payload) {
                            if self.micNumber != welcome.mic { self.micNumber = welcome.mic }
                            if self.micsInRoom != welcome.mics { self.micsInRoom = welcome.mics }
                        }
                        self.timeout?.cancel()
                        self.timeout = nil
                        if self.state == .connecting {
                            self.state = .ready
                            self.reconnecting = false
                            self.busyRetries = 0
                            RoomMemory.save(ticket.code)
                        }
                    case .busy:
                        // Just back from the background, the Mac may still hold this phone's last visit for a moment.
                        if self.reconnecting, self.busyRetries < 4, let code = RoomMemory.code {
                            self.busyRetries += 1
                            self.reset()
                            self.reconnecting = true
                            self.state = .searching
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                                guard let self, self.state == .searching, self.connection == nil, self.browser == nil else { return }
                                self.join(code, again: true)
                            }
                            return
                        }
                        self.fail(tr("包廂的 \(RoomWelcome.maxMics) 支麥克風都有人在用。請先在 Mac 上中斷一支再試。",
                                     "All \(RoomWelcome.maxMics) mics in the room are in use. Disconnect one on the Mac and try again."))
                        return
                    case .mixerSnapshot:
                        if let snapshot = packet.snapshot {
                            self.remoteMixer.receive(snapshot, revision: packet.sequence)
                            if self.mixer != self.remoteMixer.levels { self.mixer = self.remoteMixer.levels }
                        }
                    case .songQueuePage:
                        if let payload = packet.songPayload,
                           let page = try? JSONDecoder().decode(SongQueuePage.self, from: payload),
                           let queue = self.songReceiver.receive(page, revision: packet.sequence) {
                            if self.songs != queue { self.songs = queue }
                            if self.pendingSong != nil, page.acknowledgedEdit == self.songEdit {
                                self.pendingSong = nil
                                self.songEditPending = false
                            }
                        }
                    case .playerState:
                        if let payload = packet.songPayload,
                           let state = try? JSONDecoder().decode(PlayerState.self, from: payload),
                           self.player != state {
                            self.playerAt = Date()
                            self.player = state
                        }
                    case .lyricsPage:
                        if let payload = packet.songPayload,
                           let page = try? JSONDecoder().decode(LyricsPage.self, from: payload),
                           let sheet = self.lyricsReceiver.receive(page), self.lyrics != sheet {
                            self.lyrics = sheet
                        }
                    case .songLibraryPage:
                        if let payload = packet.songPayload,
                           let page = try? JSONDecoder().decode(SongLibraryPage.self, from: payload),
                           let songs = self.libraryReceiver.receive(page, revision: packet.sequence),
                           self.library != songs {
                            self.library = songs
                        }
                    case .favoritesPage:
                        if let payload = packet.songPayload,
                           let page = try? JSONDecoder().decode(FavoritesPage.self, from: payload) {
                            if self.spotifyClientID != page.spotifyClientID { self.spotifyClientID = page.spotifyClientID }
                            if let songs = self.favoritesReceiver.receive(page, revision: packet.sequence),
                               self.favorites != songs {
                                self.favorites = songs
                            }
                        }
                    case .cheersState:
                        if packet.sequence == self.cheersCount, let payload = packet.songPayload,
                           let state = try? JSONDecoder().decode(CheersSnapshot.self, from: payload),
                           self.toast?.phase != .clinking, state.count >= (self.toast?.count ?? 0) {
                            self.toast = state
                        }
                    default: break
                    }
                }
                self.receive(connection, ticket: ticket)
            }
        }
    }

    private func sendHeartbeat() {
        guard let ticket, let connection else { return }
        if state != .connecting, ProcessInfo.processInfo.systemUptime - lastWelcome > 3 {
            // Try the same room again before asking for the code.
            if !reconnecting, let code = RoomMemory.code {
                join(code, again: true)
            } else {
                fail(tr("與 Mac 的連線已中斷，請重新掃描配對碼。", "The Mac lost its connection. Scan the room code to reconnect."))
            }
            return
        }
        let packet: RoomPacket? = if state == .connecting {
            (try? JSONEncoder().encode(Self.hello)).map { RoomPacket(.hello, session: session, sequence: 0, songPayload: $0) }
        } else {
            RoomPacket(.heartbeat, session: session)
        }
        if let data = packet?.seal(with: ticket.key) {
            connection.send(content: data, completion: .idempotent)
        }
        sendPendingMixerEdit()
        sendPendingSong()
    }

    /// Who this device is to the Mac: the same id every time, so it gets its mic number back.
    private static let hello: RoomHello = {
        let key = "RoomtoneDeviceID"
        let id = UserDefaults.standard.string(forKey: key) ?? {
            let fresh = UUID().uuidString
            UserDefaults.standard.set(fresh, forKey: key)
            return fresh
        }()
        return RoomHello(device: id, name: UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")
    }()

    private func sendPendingMixerEdit() {
        guard let patch = remoteMixer.pending, let ticket, let connection else { return }
        let packet = RoomPacket(patch: patch, session: session, sequence: remoteMixer.editSequence)
        if let data = packet.seal(with: ticket.key) {
            connection.send(content: data, completion: .idempotent)
        }
    }

    private func sendPendingSong() {
        guard let pendingSong, let ticket, let connection,
              let bytes = RoomPacket(.songCommand, session: session, sequence: songEdit,
                                     songPayload: pendingSong).seal(with: ticket.key) else { return }
        connection.send(content: bytes, completion: .idempotent)
    }

    private func startCapture() throws {
        guard let ticket, let connection else { return }
        let sendQueue = DispatchQueue(label: "roomtone.mic.send", qos: .userInteractive)
        let capture = try MicCapture(sendQueue: sendQueue)
        microphone = capture
        let ring = capture.ring
        let inputCount = capture.framesPerPacket
        let session = session
        let attempt = attempt
        let sender = VoiceSender(connection: connection, key: ticket.key, session: session, inputCount: inputCount, sequence: sequence)
        // Sends as soon as the mic hands over sound, instead of checking on a clock.
        let timer = capture.arrived
        timer.setEventHandler { [weak self] in
            if let level = sender.drain(ring) {
                Task { @MainActor in
                    guard let self, self.attempt == attempt, self.microphone?.ring === ring else { return }
                    self.meter = level
                }
            }
        }
        packetTimer = timer
        state = .live
        timer.resume()
    }

    private func fail(_ message: String) {
        reset()
        reconnecting = false
        state = .issue(message)
    }

    private func reset(cancelConnection: Bool = true) {
        mute()
        attempt = UUID()
        permissionPending = false
        timeout?.cancel()
        timeout = nil
        heartbeat?.invalidate()
        heartbeat = nil
        browser?.cancel()
        browser = nil
        if cancelConnection { connection?.cancel() }
        connection = nil
        ticket = nil
        remoteMixer = RemoteMixer()
        mixer = nil
        micNumber = nil
        micsInRoom = 0
        songReceiver = SongQueueReceiver()
        libraryReceiver = SongLibraryReceiver()
        library = nil
        favoritesReceiver = FavoritesReceiver()
        favorites = nil
        player = nil
        lyricsReceiver = LyricsReceiver()
        lyrics = nil
        songEdit = 0
        pendingSong = nil
        songEditPending = false
        toast = nil
        cheersCount = 0
        songs = nil
    }
}
