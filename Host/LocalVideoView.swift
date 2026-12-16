import AVFoundation
import AVKit
import CoreAudio
import CryptoKit
import SwiftUI

/// Shows the picture of a local video track. The sound plays through LocalTrackDeck, so key changes
/// and vocal removal still work; this muted player follows the deck's position.
struct LocalVideoView: NSViewRepresentable {
    let url: URL
    let position: Double
    let isPlaying: Bool

    static func hasVideo(_ url: URL) async -> Bool {
        let tracks = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        return !(tracks ?? []).isEmpty
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = context.coordinator.player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        context.coordinator.show(url)
        context.coordinator.follow(position: position, playing: isPlaying)
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        coordinator.player.pause()
        view.player = nil
    }

    @MainActor
    final class Coordinator {
        let player = AVPlayer()
        private var url: URL?
        private var seeking = false
        private var pendingSeek: Double?
        private var lastResync = Date.distantPast
        private var nudging = false

        init() {
            player.isMuted = true
            player.automaticallyWaitsToMinimizeStalling = false
            player.actionAtItemEnd = .pause
        }

        func show(_ next: URL) {
            guard next != url else { return }
            url = next
            player.replaceCurrentItem(with: AVPlayerItem(url: next))
        }

        func follow(position: Double, playing: Bool) {
            guard let item = player.currentItem, item.status == .readyToPlay else { return }
            // The picture runs ahead of (or behind) the sound by this room's A/V offset, so a TV that
            // shows frames late, or a speaker that plays late, still lines up.
            let target = max(0, position + AVSync.shared.lead)
            let current = player.currentTime().seconds
            let drift = current.isFinite ? current - target : .infinity
            if playing {
                if player.rate == 0 || abs(drift) > 0.35 {
                    // Pin the video's timeline to the deck's audible position, now. After a jump on the
                    // time slider, catch up at once; otherwise give the last jump a moment to land.
                    guard abs(drift) > 1 || Date().timeIntervalSince(lastResync) > 0.5 else { return }
                    lastResync = Date()
                    pendingSeek = nil
                    nudging = false
                    player.setRate(1, time: time(target), atHostTime: CMClockGetTime(CMClockGetHostTimeClock()))
                } else {
                    // Small drift: run the picture a little slower or faster until it is back on the
                    // sound, which is smoother than jumping. Start past 30 ms, stop inside 8 ms.
                    if abs(drift) > 0.03 { nudging = true } else if abs(drift) < 0.008 { nudging = false }
                    let rate: Float = nudging ? (drift > 0 ? 0.96 : 1.04) : 1
                    if player.rate != rate { player.rate = rate }
                }
            } else {
                nudging = false
                if player.rate != 0 { player.pause() }
                if abs(drift) > 0.04 { seek(to: target) }
            }
        }

        /// Exact seeks while paused, one at a time, keeping only the newest request.
        private func seek(to seconds: Double) {
            guard !seeking else { pendingSeek = seconds; return }
            seeking = true
            player.seek(to: time(seconds), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.seeking = false
                    if let next = self.pendingSeek, self.player.rate == 0 {
                        self.pendingSeek = nil
                        self.seek(to: next)
                    }
                }
            }
        }

        private func time(_ seconds: Double) -> CMTime {
            CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        }
    }
}

/// AVAudioFile reads only part of the sound in many MP4s that also carry video (39 s of a 325 s song).
/// The same sound in an M4A of its own reads in full, so Local audio plays a video's sound from one.
enum VideoAudio {
    static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "Roomtone/VideoAudio", directoryHint: .isDirectory)
    }

    enum Failure: Error { case noAudio, exportFailed }

    /// Where the video's sound goes. It changes when the video file does.
    static func audioURL(for video: URL) -> URL {
        let values = try? video.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let identity = [video.standardizedFileURL.path(percentEncoded: false),
                        String(values?.fileSize ?? 0),
                        String(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)].joined(separator: "|")
        let digest = SHA256.hash(data: Data(identity.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: digest, directoryHint: .isDirectory)
            .appending(path: video.deletingPathExtension().lastPathComponent + ".m4a")
    }

    /// The video's sound if it has been made already, without making it.
    static func existingAudioFile(for video: URL) -> URL? {
        let output = audioURL(for: video)
        return FileManager.default.fileExists(atPath: output.path(percentEncoded: false)) ? output : nil
    }

    /// The video's sound as an M4A with the same name, made once per version of the video and reused after.
    /// Several callers can ask at once, such as saving and playing a song that just downloaded: they share one copy.
    static func audioFile(for video: URL) async throws -> URL {
        try await exports.run(audioURL(for: video)) { try await makeAudioFile(for: video) }
    }

    private static let exports = Exports()

    /// The copies being made now, so a second request waits for the first instead of racing it.
    private actor Exports {
        private var running: [URL: Task<URL, Error>] = [:]

        func run(_ output: URL, _ work: @escaping @Sendable () async throws -> URL) async throws -> URL {
            if let task = running[output] { return try await task.value }
            let task = Task { try await work() }
            running[output] = task
            defer { running[output] = nil }
            return try await task.value
        }
    }

    private static func makeAudioFile(for video: URL) async throws -> URL {
        let manager = FileManager.default
        let modified = (try? video.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let output = audioURL(for: video)
        if manager.fileExists(atPath: output.path(percentEncoded: false)) { return output }

        let asset = AVURLAsset(url: video)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw Failure.noAudio }
        let composition = AVMutableComposition()
        for track in tracks {
            let range = try await track.load(.timeRange)
            let copy = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            try copy?.insertTimeRange(range, of: track, at: range.start)
        }

        try manager.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = output.deletingLastPathComponent().appending(path: ".partial-\(UUID().uuidString).m4a")
        defer { try? manager.removeItem(at: partial) }
        // Copying the AAC as it is takes a moment; other codecs are re-encoded.
        var exported = false
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetAppleM4A] {
            guard let session = AVAssetExportSession(asset: composition, presetName: preset) else { continue }
            do {
                try await session.export(to: partial, as: .m4a)
                exported = true
                break
            } catch {
                try? manager.removeItem(at: partial)
            }
        }
        guard exported else { throw Failure.exportFailed }
        // Same date as the video, so the vocal remover's saved versions still match if this file is remade.
        if let modified { try? manager.setAttributes([.modificationDate: modified], ofItemAtPath: partial.path(percentEncoded: false)) }
        do {
            try manager.moveItem(at: partial, to: output)
        } catch where manager.fileExists(atPath: output.path(percentEncoded: false)) {
            // Another copy of the same sound finished first. Use that one.
        }
        return output
    }
}

// MARK: - Picture and sound sync

/// How far the picture of a saved song is shown ahead of its sound. A TV shows frames late (often 50–150 ms),
/// and a speaker, Bluetooth above all, can play later than macOS reports. Saved per speaker and screen pair.
@MainActor
final class AVSync: ObservableObject {
    static let shared = AVSync()
    static let range = -0.4...0.4

    /// Seconds the picture leads the sound: positive when the TV is slow, negative when the speaker is.
    @Published var lead = 0.0 { didSet { if lead != oldValue { save() } } }
    @Published private(set) var outputName = ""
    @Published private(set) var screenName = ""

    private static let storeKey = "AVSyncLeads"
    private var key = ""
    private var loading = false
    private var observers: [Any] = []

    private init() {
        refresh()
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
            Task { @MainActor in AVSync.shared.refresh() }
        }
        for name in [NSWindow.didChangeScreenNotification, NSApplication.didChangeScreenParametersNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in AVSync.shared.refresh() }
            })
        }
    }

    /// Load the offset saved for the speaker and screen in use now.
    func refresh() {
        let output = Self.defaultOutput()
        let screen = Self.stageWindow()?.screen ?? NSScreen.main
        outputName = output.name
        screenName = screen?.localizedName ?? ""
        let next = output.uid + "|" + screenName
        guard next != key else { return }
        key = next
        loading = true
        lead = (UserDefaults.standard.dictionary(forKey: Self.storeKey)?[next] as? Double) ?? 0
        loading = false
    }

    private func save() {
        guard !loading, !key.isEmpty else { return }
        var all = UserDefaults.standard.dictionary(forKey: Self.storeKey) ?? [:]
        all[key] = lead
        UserDefaults.standard.set(all, forKey: Self.storeKey)
    }

    static func label(_ lead: Double) -> String {
        let ms = Int((lead * 1000).rounded())
        if ms == 0 { return tr("不調整", "No offset") }
        return ms > 0 ? tr("畫面提前 \(ms) ms", "Picture \(ms) ms earlier")
                      : tr("畫面延後 \(-ms) ms", "Picture \(-ms) ms later")
    }

    /// The main Roomtone window (the TV).
    static func stageWindow() -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("stage") == true }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func defaultOutput() -> (uid: String, name: String) {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = address(kAudioHardwarePropertyDefaultOutputDevice)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr
        else { return ("", "") }
        return (string(device, kAudioDevicePropertyDeviceUID), string(device, kAudioObjectPropertyName))
    }

    private static func string(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr, let value else { return "" }
        return value.takeRetainedValue() as String
    }
}

/// A beep once a second through the same kind of player as LocalTrackDeck, timed the same way,
/// so the flash it drives lines up exactly as a saved song's picture would.
@MainActor
final class SyncMetronome: ObservableObject {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()

    func start() {
        guard !engine.isRunning else { return }
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate)) else { return }
        buffer.frameLength = buffer.frameCapacity
        let samples = buffer.floatChannelData![0]
        for i in 0..<Int(buffer.frameLength) {
            let t = Double(i) / rate
            let envelope = min(1, t / 0.001) * exp(-t * 70)   // sharp start, so "when" is clear
            samples[i] = t < 0.08 ? Float(sin(2 * .pi * 1200 * t) * 0.45 * envelope) : 0
        }
        if player.engine == nil { engine.attach(player) }
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do { try engine.start() } catch { return }
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
    }

    func stop() {
        player.stop()
        engine.stop()
    }

    /// Whether the flash shows now: the picture's clock is the audible time plus the lead.
    func flashOn(lead: Double) -> Bool {
        guard let render = player.lastRenderTime, let time = player.playerTime(forNodeTime: render),
              time.sampleRate > 0 else { return false }
        let audible = Double(time.sampleTime) / time.sampleRate - player.outputPresentationLatency
        var phase = (audible + lead).truncatingRemainder(dividingBy: 1)
        if phase < 0 { phase += 1 }
        return phase < 0.1
    }
}

/// Full screen on the TV: a flash and a beep once a second. Move the slider until they happen together.
struct AVSyncCalibrationView: View {
    @ObservedObject private var sync = AVSync.shared
    @StateObject private var metronome = SyncMetronome()
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(spacing: 30) {
            Spacer()
            TimelineView(.animation) { _ in
                Circle()
                    .fill(metronome.flashOn(lead: sync.lead) ? Color.white : Color.white.opacity(0.05))
                    .frame(width: 240, height: 240)
            }
            Text(tr("看閃光、聽嗶聲，調到兩者同時發生。", "Watch the flash and listen for the beep. Adjust until they happen together."))
                .font(.system(size: 22, weight: .semibold))
            Text(tr("嗶聲比閃光早 → 往右　　閃光比嗶聲早 → 往左", "Beep before flash → right      Flash before beep → left"))
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.6))
            HStack(spacing: 16) {
                Button("−5 ms") { step(-0.005) }.keyboardShortcut(.leftArrow, modifiers: [])
                Slider(value: $sync.lead, in: AVSync.range, step: 0.005).frame(width: 460)
                Button("+5 ms") { step(0.005) }.keyboardShortcut(.rightArrow, modifiers: [])
            }
            Text(AVSync.label(sync.lead))
                .font(.system(size: 28, weight: .medium).monospacedDigit())
            Text(tr("喇叭：\(sync.outputName)　螢幕：\(sync.screenName)。換喇叭或螢幕時各自記住。",
                    "Speaker: \(sync.outputName)   Screen: \(sync.screenName). Remembered for each pair."))
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.45))
            HStack(spacing: 14) {
                Button(tr("歸零", "Reset")) { sync.lead = 0 }
                Button(tr("完成", "Done")) { dismissWindow(id: "avsync") }.keyboardShortcut(.cancelAction)
            }
            .controlSize(.large)
            Spacer()
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .background(StageScreenPlacer())
        .onAppear { metronome.start() }
        .onDisappear { metronome.stop() }
    }

    private func step(_ seconds: Double) {
        let next = ((sync.lead + seconds) * 1000).rounded() / 1000
        sync.lead = min(AVSync.range.upperBound, max(AVSync.range.lowerBound, next))
    }
}

/// Puts the calibration window over the whole screen the Roomtone window is on (the TV), even in full screen.
private struct StageScreenPlacer: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window, let screen = AVSync.stageWindow()?.screen ?? NSScreen.main else { return }
            window.collectionBehavior.insert(.fullScreenAuxiliary)
            window.level = .floating
            window.setFrame(screen.frame, display: true)
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// The A/V offset in Settings, with a way into the calibration screen.
struct AVSyncSettingsSection: View {
    @ObservedObject private var sync = AVSync.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("音畫同步", "Picture and sound")).font(.system(size: 15, weight: .semibold))
            HStack {
                Slider(value: $sync.lead, in: AVSync.range, step: 0.005)
                Text(AVSync.label(sync.lead)).monospacedDigit().frame(width: 120, alignment: .trailing)
            }
            Text(tr("影響已下載的歌。每組喇叭和螢幕各自記住。", "For saved songs. Remembered for each speaker and screen pair."))
                .font(.system(size: 12))
                .foregroundStyle(Palette.muted)
            Button(tr("用閃光和嗶聲校正…", "Calibrate with Flash and Beep…")) { openWindow(id: "avsync") }
                .buttonStyle(RoomButton())
        }
    }
}

/// View ▸ Picture and Sound Sync…
struct AVSyncCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button(tr("音畫同步校正…", "Picture and Sound Sync…")) { openWindow(id: "avsync") }
                .keyboardShortcut("y", modifiers: [.command, .shift])
        }
    }
}
