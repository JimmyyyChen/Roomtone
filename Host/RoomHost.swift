import AVFoundation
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

    let ticket = RoomTicket()
    lazy var pairingCode: NSImage? = {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(ticket.code.utf8)
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 5, y: 5)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }()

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
    /// My songs on this Mac, for the phone's song book.
    private var library: [LibrarySong] = []
    private var libraryRevision: UInt32 = 0
    private var heartbeats = 0
    /// Sings a song from My songs that the phone picked (插播), by its `LibrarySong` id.
    var onPlaySaved: ((String) -> Void)?
    private var lastSeen = 0.0
    private var lastVoice = 0.0
    private var lastMeter = 0.0
    private var lastOutputRetry = 0.0
    private var watchdog: DispatchSourceTimer?

    func start() {
        guard listener == nil else { return }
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
                activePeer = connection
                status = .connected
            }
            lastSeen = uptime
            send(.welcome, to: connection, session: packet.session)
            sendMixerSnapshot()
            sendSongs()
            sendLibrary()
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
            // My songs change rarely: send them again now and then, in case a page was lost.
            heartbeats += 1
            if heartbeats % 4 == 0 { sendLibrary() }
        case .mixerPatch:
            guard let patch = packet.patch else { return }
            if Int32(bitPattern: packet.sequence &- lastMixerEdit) > 0 {
                lastMixerEdit = packet.sequence
                applyMixer(patch.applying(to: mixer))
            }
            lastSeen = uptime
            sendMixerSnapshot()
        case .songCommand:
            guard let data = packet.songPayload,
                  let command = try? JSONDecoder().decode(SongCommand.self, from: data) else { return }
            if Int32(bitPattern: packet.sequence &- lastSongEdit) > 0 {
                let revision = songRevision
                lastSongEdit = packet.sequence
                switch command {
                case .add(let video): addSong(KaraokeTrack(video: video))
                case .next(let expected): advanceSong(expected: expected)
                case .play(let video): loadSong(KaraokeTrack(video: video), autoplay: true)
                case .playSaved(let id): onPlaySaved?(id)
                }
                if revision == songRevision { sendSongs() }
            } else {
                sendSongs()
            }
            lastSeen = uptime
        case .leave: close(connection)
        default: break
        }
    }

    private var uptime: Double { ProcessInfo.processInfo.systemUptime }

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
