import AVFAudio
import SwiftUI

/// Plays a saved song through the Mac's output, with key changes and its karaoke versions.
@MainActor
final class LocalTrackDeck: ObservableObject {
    static let keyRange = -6...6

    @Published private(set) var title: String?
    @Published private(set) var duration = 0.0
    @Published private(set) var position = 0.0
    @Published private(set) var isPlaying = false
    /// Goes up each time a song plays all the way to its end (not when it's stopped or skipped).
    @Published private(set) var playedToEnd = 0
    @Published private(set) var semitones = 0
    @Published private(set) var error: String?
    @Published var volume = MixerControl.music.defaultLevel { didSet { player.volume = Float(volume) } }

    /// The version playing now, and the one waiting to be made, if any. It plays when it's ready.
    @Published private(set) var version = VocalVersion.original
    @Published private(set) var wantedVersion: VocalVersion?
    @Published private(set) var versionError: String?
    /// True for a few seconds after the instrumental takes over from the singer version, for a short notice.
    @Published private(set) var switchedToInstrumental = false
    /// A backing track already: it plays as it is, and choosing vocals for it doesn't change your usual choice.
    @Published private(set) var playsAsIs = false
    /// The song file as it is. Karaoke versions are made from it.
    @Published private(set) var sourceURL: URL?

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private var file: AVAudioFile?
    private var accessURL: URL?
    private var scheduledStart = 0.0
    private var hasSchedule = false
    private var generation = 0
    private var seenRevision = 0

    private var remover: VocalRemover { .shared }

    init() {
        engine.attach(player)
        engine.attach(pitch)
        player.volume = Float(volume)
        pitch.rate = 1
    }

    deinit {
        accessURL?.stopAccessingSecurityScopedResource()
    }

    /// Opens a song with or without the singer, following the last choice you made for any song.
    /// If its instrumental isn't made yet, it plays with the singer until the instrumental is ready, then switches.
    /// A song opened `asIs`, such as a backing track, plays as it is.
    @discardableResult
    func open(_ url: URL, title: String? = nil, asIs: Bool = false) -> Bool {
        let hasAccess = url.startAccessingSecurityScopedResource()
        do {
            let newFile = try AVAudioFile(forReading: url)
            let format = newFile.processingFormat
            guard (1...2).contains(format.channelCount), format.sampleRate > 0,
                  newFile.length > 0, newFile.length <= AVAudioFramePosition(AVAudioFrameCount.max) else {
                if hasAccess { url.stopAccessingSecurityScopedResource() }
                error = tr("請選擇有聲音的單聲道或立體聲檔案。", "Choose a nonempty mono or stereo audio track.")
                return false
            }

            let previousAccess = accessURL
            install(newFile)
            accessURL = hasAccess ? url : nil
            previousAccess?.stopAccessingSecurityScopedResource()
            self.title = title ?? url.deletingPathExtension().lastPathComponent
            position = 0
            setKey(0)
            error = nil
            sourceURL = url
            version = .original
            wantedVersion = nil
            versionError = nil
            switchedToInstrumental = false
            playsAsIs = asIs
            remover.playing = url
            if !asIs && Self.prefersInstrumental { useInstrumental() }
            return true
        } catch {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
            self.error = tr("無法開啟此檔案。請試試 WAV、MP3、M4A 或 AAC 音檔。", "Couldn’t open that audio file. Try a WAV, MP3, M4A, or AAC backing track.")
            return false
        }
    }

    private func install(_ newFile: AVAudioFile) {
        let format = newFile.processingFormat
        stopSchedule()
        engine.stop()
        if file != nil {
            engine.disconnectNodeOutput(player)
            engine.disconnectNodeOutput(pitch)
        }
        engine.connect(player, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        file = newFile
        duration = Double(newFile.length) / format.sampleRate
    }

    // MARK: Versions

    /// Whether songs play without the singer. It follows the last choice you made, for every song.
    static var prefersInstrumental: Bool {
        get { UserDefaults.standard.object(forKey: "PrefersInstrumental") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "PrefersInstrumental") }
    }

    /// Plays the instrumental. The best one already made plays now; if none is made, the singer version
    /// plays while the Fast one (or the Best one, if you chose it for this song) is made, then it switches.
    private func useInstrumental() {
        guard let sourceURL else { return }
        if remover.isReady(.roformer, for: sourceURL) {
            switchTo(.roformer)
            return
        }
        let best = Self.wantsBest(for: sourceURL)
        if remover.isReady(.demucs, for: sourceURL) {
            switchTo(.demucs)
            if !best { return }
        }
        guard VocalRemover.isInstalled else {
            versionError = tr("請先執行 Tools/setup_vocal_remover.sh 設定伴唱功能。", "The singer stays in until the vocal remover is set up. Run Tools/setup_vocal_remover.sh.")
            return
        }
        let next: VocalVersion = best ? .roformer : .demucs
        wantedVersion = next
        remover.make(next, for: sourceURL)
    }

    /// Plays the chosen version, and new songs follow the choice: with the singer, or the instrumental.
    /// RoFormer (Best) is a hidden choice for one song at a time.
    func chooseVersion(_ next: VocalVersion) {
        guard let sourceURL else { return }
        versionError = nil
        switchedToInstrumental = false
        if next == .original {
            if !playsAsIs { Self.prefersInstrumental = false }
            wantedVersion = nil
            switchTo(.original)
            return
        }
        if !playsAsIs { Self.prefersInstrumental = true }
        Self.setWantsBest(next == .roformer, for: sourceURL)
        if next == .demucs, version == .roformer { wantedVersion = nil }
        useInstrumental()
        if next == .demucs, remover.isReady(.demucs, for: sourceURL) { switchTo(.demucs) }
    }

    /// Called often: switches to a version that has just been made, or reports why it couldn't be.
    private func checkWantedVersion() {
        guard let wanted = wantedVersion, let sourceURL else { return }
        if let failure = remover.failure(wanted, for: sourceURL) {
            wantedVersion = nil
            versionError = tr("無法去除人聲，繼續播放原唱。", "Couldn’t remove the singer, so it stays on. ") + failure
        } else if remover.revision != seenRevision {
            seenRevision = remover.revision
            if remover.isReady(wanted, for: sourceURL) {
                let fromSinger = version == .original
                wantedVersion = nil
                switchTo(wanted)
                if fromSinger { announceSwitch() }
            }
        }
    }

    private func announceSwitch() {
        switchedToInstrumental = true
        let source = sourceURL
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.sourceURL == source { self?.switchedToInstrumental = false }
        }
    }

    private func switchTo(_ next: VocalVersion) {
        guard let sourceURL, next != version else { return }
        let url = next == .original ? sourceURL : VocalRemover.instrumentalURL(for: sourceURL, version: next)
        guard let url, let newFile = try? AVAudioFile(forReading: url) else {
            versionError = tr("找不到 \(next.label) 版本，請重新選擇以製作。", "The \(next.label) version is missing. Choose it again to remake it.")
            return
        }
        let wasPlaying = isPlaying
        if wasPlaying { updatePosition() }
        let resume = position
        install(newFile)
        position = min(resume, duration)
        version = next
        if wasPlaying { play() }
    }

    private static func bestKey(for source: URL) -> String? {
        VocalRemover.songFolder(for: source).map { "WantsBest." + $0.lastPathComponent }
    }

    /// Whether you chose the Best (RoFormer) instrumental for this song.
    static func wantsBest(for source: URL) -> Bool {
        bestKey(for: source).map { UserDefaults.standard.bool(forKey: $0) } ?? false
    }

    private static func setWantsBest(_ best: Bool, for source: URL) {
        guard let key = bestKey(for: source) else { return }
        UserDefaults.standard.set(best, forKey: key)
    }

    // MARK: Playback

    func setKey(_ value: Int) {
        let key = min(max(value, Self.keyRange.lowerBound), Self.keyRange.upperBound)
        pitch.pitch = Float(key) * 100
        semitones = key
    }

    func toggle() {
        if isPlaying {
            pause()
        } else {
            if position >= duration {
                seek(to: 0)
            }
            play()
        }
    }

    func start() {
        if !isPlaying { toggle() }
    }

    /// Stops and forgets the song, so none of it plays or shows when the next one can't open.
    func close() {
        stopSchedule()
        title = nil
        sourceURL = nil
        duration = 0
        position = 0
        version = .original
        wantedVersion = nil
        versionError = nil
        switchedToInstrumental = false
    }

    func pause() {
        guard isPlaying else { return }
        updatePosition()
        player.pause()
        isPlaying = false
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite, file != nil else { return }
        let wasPlaying = isPlaying
        stopSchedule()
        position = min(max(0, seconds), duration)
        if wasPlaying { play() }
    }

    func tick() {
        checkWantedVersion()
        guard isPlaying else { return }
        if engine.isRunning {
            updatePosition()
        } else if position >= duration {
            stopSchedule()
        } else {
            play()
        }
    }

    private func play() {
        guard let file, position < duration else { return }
        do {
            if !engine.isRunning {
                stopSchedule()
                try engine.start()
            }
            if !hasSchedule {
                schedule(file)
            }
            player.play()
            isPlaying = true
            error = nil
        } catch {
            stopSchedule()
            self.error = tr("無法播放歌曲。請檢查 Mac 的音訊輸出。", "The track could not start. Check the Mac’s sound output.")
        }
    }

    private func schedule(_ file: AVAudioFile) {
        let sampleRate = file.processingFormat.sampleRate
        let frame = min(AVAudioFramePosition(position * sampleRate), file.length - 1)
        let count = AVAudioFrameCount(file.length - frame)
        scheduledStart = Double(frame) / sampleRate
        let currentGeneration = generation
        hasSchedule = true
        player.scheduleSegment(file, startingFrame: frame, frameCount: count, at: nil,
                               completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.stopSchedule()
                self.position = self.duration
                self.playedToEnd &+= 1
            }
        }
    }

    private func stopSchedule() {
        generation &+= 1
        player.stop()
        hasSchedule = false
        isPlaying = false
    }

    private func updatePosition() {
        guard let render = player.lastRenderTime, let time = player.playerTime(forNodeTime: render),
              time.sampleRate > 0 else { return }
        let rendered = Double(time.sampleTime) / time.sampleRate
        let audible = max(0, rendered - player.outputPresentationLatency)
        position = min(scheduledStart + audible, duration)
    }

    func timeLabel(_ seconds: Double) -> String {
        let value = Int(max(0, seconds))
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

// MARK: - Views

/// The display previews the drag while the audio, video and lyrics continue together.
/// Commit one seek on release. A cancelled gesture automatically drops the preview.
struct TrackTransport: View {
    @ObservedObject var deck: LocalTrackDeck
    var prominent = false
    /// See-through, for over the full-screen video.
    var glass = false
    @GestureState private var preview: Double?
    @State private var hovering = false

    private var elapsed: Double { preview ?? deck.position }

    static let height: CGFloat = 42

    var body: some View {
        HStack(spacing: 12) {
            Button { deck.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: deck.isPlaying ? "pause.fill" : "play.fill")
                    if prominent { Text(deck.isPlaying ? tr("暫停", "Pause") : tr("播放", "Play")) }
                }
                    .font(KTVType.key(14))
                    .frame(minWidth: prominent ? 82 : 28, minHeight: 32)
                    .contentShape(Rectangle())
                    .foregroundStyle(prominent ? Color.black : Palette.ink)
                    .background(prominent ? KTV.yellow : .clear, in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(deck.isPlaying ? tr("暫停", "Pause") : tr("播放", "Play"))
            VFDText(text: deck.timeLabel(elapsed), size: 14, color: preview == nil ? KTV.vfd : KTV.yellow)
            timeline
            VFDText(text: deck.timeLabel(deck.duration), size: 14, color: Palette.ink)
        }
        .foregroundStyle(Palette.ink)
        .padding(.leading, 8)
        .padding(.trailing, 16)
        .frame(height: Self.height)
        .background(Color(red: 0.025, green: 0.065, blue: 0.065).opacity(glass ? 0.3 : 0.82), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(KTV.gold.opacity(glass ? 0.3 : 0.48)).allowsHitTesting(false))
        .shadow(color: .black.opacity(glass ? 0 : 0.55), radius: 4, y: 2)
    }

    private var timeline: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let fraction = min(1, max(0, elapsed / max(0.001, deck.duration)))
            let active = hovering || preview != nil
            ZStack(alignment: .leading) {
                Capsule().fill(KTV.vfd.opacity(0.23)).frame(height: 6)
                Capsule().fill(KTV.vfd).frame(width: width * fraction, height: 6)
                Circle().fill(KTV.yellow)
                    .frame(width: 14, height: 14)
                    .scaleEffect(active ? 1.18 : 0.9)
                    .shadow(color: KTV.orange.opacity(0.6), radius: 3)
                    .offset(x: width * fraction - 7)
            }
            .frame(width: width, height: proxy.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .gesture(DragGesture(minimumDistance: 0)
                .updating($preview) { drag, preview, _ in
                    preview = Self.target(at: drag.location.x, width: width, duration: deck.duration)
                }
                .onEnded { drag in
                    deck.seek(to: Self.target(at: drag.location.x, width: width, duration: deck.duration))
                })
        }
        .frame(height: 32)
        .help(tr("點按或拖曳調整播放進度", "Click or drag to seek"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("播放進度", "Song position"))
        .accessibilityValue(deck.timeLabel(elapsed) + " / " + deck.timeLabel(deck.duration))
        .accessibilityAdjustableAction { direction in
            deck.seek(to: deck.position + (direction == .increment ? 5 : -5))
        }
    }

    static func target(at x: CGFloat, width: CGFloat, duration: Double) -> Double {
        min(1, max(0, x / max(1, width))) * duration
    }
}

/// Chooses between the song with its singer and the instrumental. New songs follow the last choice.
/// The slower Best (RoFormer) instrumental is hidden in the instrumental button's right-click menu.
struct VocalVersionPicker: View {
    @ObservedObject var deck: LocalTrackDeck
    @ObservedObject private var remover = VocalRemover.shared

    var body: some View {
        let instrumental = deck.version != .original || deck.wantedVersion != nil
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Text("Vocals")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 62, alignment: .leading)
                    .padding(.top, 9)
                choice(.original, title: "With singer", detail: "The song as it is",
                       selected: !instrumental)
                choice(deck.sourceURL.map(LocalTrackDeck.wantsBest(for:)) == true ? .roformer : .demucs,
                       title: deck.version == .roformer ? "Instrumental · Best" : "Instrumental",
                       detail: instrumentalDetail, selected: instrumental)
                    .contextMenu {
                        if let source = deck.sourceURL {
                            Toggle("Best Quality (RoFormer, Slower)", isOn: Binding(
                                get: { LocalTrackDeck.wantsBest(for: source) },
                                set: { deck.chooseVersion($0 ? .roformer : .demucs) }))
                        }
                    }
                    .help("Plays without the singer. Right-click for the slower Best quality.")
                Spacer(minLength: 0)
            }
            if let status {
                Text(status)
                    .font(.system(size: 12))
                    .foregroundStyle(deck.versionError == nil ? Palette.muted : Palette.accent)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 72)
            }
        }
        .disabled(deck.sourceURL == nil)
    }

    private func choice(_ item: VocalVersion, title: String, detail: String, selected: Bool) -> some View {
        Button {
            deck.chooseVersion(item)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: item == .original ? "person.wave.2" : "music.note")
                    Text(title)
                }
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11))
                    .opacity(0.75)
                    .lineLimit(1)
            }
            .frame(minWidth: 120, maxWidth: 200, alignment: .leading)
        }
        .buttonStyle(RoomButton(filled: selected))
        .accessibilityLabel(title + ", " + detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Ready, being made, or how long it takes to make.
    private var instrumentalDetail: String {
        guard let source = deck.sourceURL else { return "Without the singer" }
        if let running = remover.running, running.source == source {
            return remover.phase == .loading ? "Starting…" : "Making · \(Int(remover.progress * 100))%"
        }
        if deck.wantedVersion != nil { return "Waiting its turn" }
        if remover.isReady(.demucs, for: source) || remover.isReady(.roformer, for: source) { return "Ready" }
        return "About " + Self.minutes(deck.duration * VocalRemover.speed(for: .demucs)) + " to make"
    }

    private var status: String? {
        if let error = deck.versionError { return error }
        guard deck.sourceURL != nil, let wanted = deck.wantedVersion else { return nil }
        let left = remover.secondsLeft.map { ", about \(Self.minutes($0)) left" } ?? ""
        if deck.version == .original {
            return "The instrumental isn’t ready yet, so the singer is on. It switches by itself when it’s ready\(left)."
        }
        if wanted == .roformer { return "Making the Best instrumental\(left). This one plays until then." }
        return nil
    }

    static func minutes(_ seconds: Double) -> String {
        if seconds < 60 { return "under a minute" }
        let value = Int((seconds / 60).rounded())
        return value == 1 ? "1 minute" : "\(value) minutes"
    }
}

extension VocalVersion {
    var choiceTitle: String {
        switch self {
        case .original: "With singer"
        case .demucs: "Karaoke · Fast"
        case .roformer: "Karaoke · Best"
        }
    }

    var modelName: String {
        switch self {
        case .original: "Original song"
        case .demucs: "Demucs AI"
        case .roformer: "RoFormer AI"
        }
    }

    var symbol: String {
        switch self {
        case .original: "person.wave.2"
        case .demucs: "bolt"
        case .roformer: "sparkles"
        }
    }

    var explanation: String {
        switch self {
        case .original: "The song as it is, with the singer."
        case .demucs: "Demucs removes the singer quickly. A little of the voice can remain in loud parts."
        case .roformer: "RoFormer takes longer but usually removes more of the voice."
        }
    }
}
