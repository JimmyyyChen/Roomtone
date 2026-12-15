import AVFAudio
import CryptoKit
import SwiftUI

@MainActor
final class LocalTrackDeck: ObservableObject {
    static let keyRange = -6...6

    enum RemovalPhase { case loading, separating, saving }

    @Published private(set) var title: String?
    @Published private(set) var duration = 0.0
    @Published private(set) var position = 0.0
    @Published private(set) var isPlaying = false
    @Published private(set) var semitones = 0
    @Published private(set) var error: String?
    @Published var volume = MixerControl.music.defaultLevel { didSet { player.volume = Float(volume) } }

    @Published private(set) var version = VocalVersion.original
    @Published private(set) var readyVersions: Set<VocalVersion> = [.original]
    @Published private(set) var removingVersion: VocalVersion?
    @Published private(set) var queuedVersions: [VocalVersion] = []
    @Published private(set) var removalPhase = RemovalPhase.loading
    @Published private(set) var removalPercent: Int?
    @Published private(set) var removalError: String?

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private var file: AVAudioFile?
    private var accessURL: URL?
    private var scheduledStart = 0.0
    private var hasSchedule = false
    private var generation = 0

    private var sourceURL: URL?
    private var wantedVersion: VocalVersion?
    private var removalProcess: Process?
    private var removalGeneration = 0
    private var removalLog = ""

    init() {
        engine.attach(player)
        engine.attach(pitch)
        player.volume = Float(volume)
        pitch.rate = 1
    }

    deinit {
        accessURL?.stopAccessingSecurityScopedResource()
    }

    @discardableResult
    func open(_ url: URL) -> Bool {
        let hasAccess = url.startAccessingSecurityScopedResource()
        do {
            let newFile = try AVAudioFile(forReading: url)
            let format = newFile.processingFormat
            guard (1...2).contains(format.channelCount), format.sampleRate > 0,
                  newFile.length > 0, newFile.length <= AVAudioFramePosition(AVAudioFrameCount.max) else {
                if hasAccess { url.stopAccessingSecurityScopedResource() }
                error = "Choose a nonempty mono or stereo audio track."
                return false
            }

            let previousAccess = accessURL
            cancelRemoval()
            install(newFile)
            accessURL = hasAccess ? url : nil
            previousAccess?.stopAccessingSecurityScopedResource()
            title = url.deletingPathExtension().lastPathComponent
            position = 0
            setKey(0)
            error = nil
            sourceURL = url
            version = .original
            readyVersions = VocalRemover.readyVersions(for: url)
            removalError = nil
            return true
        } catch {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
            self.error = "Couldn’t open that audio file. Try a WAV, MP3, M4A, or AAC backing track."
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

    // MARK: Vocal removal

    /// Plays the chosen version. A version that isn't made yet is made first, then played.
    func chooseVersion(_ next: VocalVersion) {
        guard sourceURL != nil else { return }
        removalError = nil
        if readyVersions.contains(next) {
            wantedVersion = nil
            switchTo(next)
            return
        }
        guard VocalRemover.isInstalled else {
            removalError = "The vocal remover isn’t set up on this Mac. Run Tools/setup_vocal_remover.sh, then try again."
            return
        }
        wantedVersion = next
        if removingVersion != next && !queuedVersions.contains(next) {
            queuedVersions.append(next)
        }
        startNextRemoval()
    }

    var removalStatus: String? {
        guard let removing = removingVersion else { return nil }
        var text: String
        switch removalPhase {
        case .loading: text = "Getting the \(removing.label) model ready"
        case .separating: text = "Removing vocals with \(removing.label)"
        case .saving: text = "Saving the \(removing.label) version"
        }
        if let removalPercent { text += " · \(removalPercent)%" }
        if !queuedVersions.isEmpty {
            text += ". Next: " + queuedVersions.map(\.label).joined(separator: ", ")
        }
        return text + "."
    }

    private func switchTo(_ next: VocalVersion) {
        guard let sourceURL, next != version else { return }
        let url = next == .original ? sourceURL : VocalRemover.instrumentalURL(for: sourceURL, version: next)
        guard let url, let newFile = try? AVAudioFile(forReading: url) else {
            readyVersions.remove(next)
            removalError = "The \(next.label) version is missing. Choose it again to remake it."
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

    private func startNextRemoval() {
        guard removalProcess == nil, let sourceURL, !queuedVersions.isEmpty else { return }
        let next = queuedVersions.removeFirst()
        guard let model = next.model, let output = VocalRemover.folder(for: sourceURL, version: next) else {
            startNextRemoval()
            return
        }
        VocalRemover.removeLeftovers()

        let process = Process()
        process.executableURL = VocalRemover.python
        process.arguments = ["-I", "-u", VocalRemover.script.path(percentEncoded: false),
                             sourceURL.path(percentEncoded: false),
                             "--model", model,
                             "--models-dir", VocalRemover.models.path(percentEncoded: false),
                             "--out", output.path(percentEncoded: false)]
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        removalGeneration &+= 1
        let current = removalGeneration
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.removalOutput(text, generation: current) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.removalProgress(text, generation: current) }
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { @MainActor in self?.removalFinished(status: status, generation: current) }
        }

        do {
            try process.run()
        } catch {
            removalError = "The vocal remover could not start. Run Tools/setup_vocal_remover.sh again."
            queuedVersions.removeAll()
            wantedVersion = nil
            return
        }
        removalProcess = process
        removingVersion = next
        removalPhase = .loading
        removalPercent = nil
        removalLog = ""
    }

    private func removalOutput(_ text: String, generation: Int) {
        guard generation == removalGeneration else { return }
        if text.contains("PHASE saving") {
            removalPhase = .saving
            removalPercent = nil
        } else if text.contains("PHASE separating") {
            removalPhase = .separating
            removalPercent = nil
        }
    }

    private func removalProgress(_ text: String, generation: Int) {
        guard generation == removalGeneration else { return }
        removalLog = String((removalLog + text).suffix(4000))
        if let match = text.matches(of: /(\d{1,3})%\|/).last, let percent = Int(match.1) {
            removalPercent = min(percent, 100)
        }
    }

    private func removalFinished(status: Int32, generation: Int) {
        guard generation == removalGeneration else { return }
        let finished = removingVersion
        removalProcess = nil
        removingVersion = nil
        removalPercent = nil
        if let finished {
            if status == 0, let sourceURL, VocalRemover.instrumentalURL(for: sourceURL, version: finished) != nil {
                readyVersions.insert(finished)
                if wantedVersion == finished {
                    wantedVersion = nil
                    switchTo(finished)
                }
            } else {
                let reason = removalLog.split(whereSeparator: \.isNewline)
                    .last { $0.hasPrefix("ERROR ") }
                    .map { String($0.dropFirst(6)) }
                removalError = "The \(finished.label) version could not be made." + (reason.map { " \($0)" } ?? "")
                queuedVersions.removeAll()
                wantedVersion = nil
            }
        }
        removalLog = ""
        startNextRemoval()
    }

    private func cancelRemoval() {
        removalGeneration &+= 1
        removalProcess?.terminate()
        removalProcess = nil
        removingVersion = nil
        queuedVersions.removeAll()
        wantedVersion = nil
        removalPercent = nil
        removalLog = ""
    }

    func setKey(_ value: Int) {
        let key = min(max(value, Self.keyRange.lowerBound), Self.keyRange.upperBound)
        pitch.pitch = Float(key) * 100
        semitones = key
    }

    func toggle() {
        if isPlaying {
            pause()
        } else {
            if position == duration {
                seek(to: 0)
            }
            play()
        }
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
            self.error = "The track could not start. Check the Mac’s sound output."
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

/// The versions of a local track Roomtone can play: the file as it is, or a karaoke
/// version made on this Mac by one of two vocal removal models.
enum VocalVersion: String, CaseIterable, Identifiable {
    case original, demucs, roformer

    var id: String { rawValue }

    var label: String {
        switch self {
        case .original: "Original"
        case .demucs: "Demucs"
        case .roformer: "RoFormer"
        }
    }

    /// The audio-separator model file. The cache folder uses the same name, so a model change makes a new version.
    var model: String? {
        switch self {
        case .original: nil
        case .demucs: "htdemucs_ft.yaml"
        case .roformer: "model_bs_roformer_ep_317_sdr_12.9755.ckpt"
        }
    }
}

/// Finds the vocal remover that Tools/setup_vocal_remover.sh installs, and the karaoke versions it has made.
enum VocalRemover {
    static var home: URL { URL.applicationSupportDirectory.appending(path: "Roomtone/VocalRemover", directoryHint: .isDirectory) }
    static var python: URL { home.appending(path: "venv/bin/python") }
    static var script: URL { home.appending(path: "roomtone_separate.py") }
    static var models: URL { home.appending(path: "models", directoryHint: .isDirectory) }
    static var stems: URL { URL.applicationSupportDirectory.appending(path: "Roomtone/Stems", directoryHint: .isDirectory) }

    static var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: python.path(percentEncoded: false))
            && FileManager.default.fileExists(atPath: script.path(percentEncoded: false))
    }

    /// One folder per song file. Editing or replacing the file gives it a new folder.
    static func songFolder(for source: URL) -> URL? {
        guard let values = try? source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
        let identity = [source.standardizedFileURL.path(percentEncoded: false),
                        String(values.fileSize ?? 0),
                        String(values.contentModificationDate?.timeIntervalSince1970 ?? 0)].joined(separator: "|")
        let digest = SHA256.hash(data: Data(identity.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return stems.appending(path: digest, directoryHint: .isDirectory)
    }

    static func folder(for source: URL, version: VocalVersion) -> URL? {
        guard let model = version.model else { return nil }
        return songFolder(for: source)?.appending(path: model, directoryHint: .isDirectory)
    }

    static func instrumentalURL(for source: URL, version: VocalVersion) -> URL? {
        guard let url = folder(for: source, version: version)?.appending(path: "instrumental.wav"),
              FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        return url
    }

    static func readyVersions(for source: URL) -> Set<VocalVersion> {
        Set(VocalVersion.allCases.filter { $0 == .original || instrumentalURL(for: source, version: $0) != nil })
    }

    /// Removes half-made versions left by a run that was stopped. Only one run happens at a time.
    static func removeLeftovers() {
        let manager = FileManager.default
        guard let songs = try? manager.contentsOfDirectory(at: stems, includingPropertiesForKeys: nil) else { return }
        for song in songs {
            let items = (try? manager.contentsOfDirectory(at: song, includingPropertiesForKeys: nil)) ?? []
            for item in items where item.lastPathComponent.hasPrefix(".partial-") {
                try? manager.removeItem(at: item)
            }
        }
    }
}

/// Switches a local track between the original and its two karaoke versions.
struct VocalVersionPicker: View {
    @ObservedObject var deck: LocalTrackDeck

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("Vocals").font(.system(size: 13, weight: .semibold))
                ForEach(VocalVersion.allCases) { item in
                    Button {
                        deck.chooseVersion(item)
                    } label: {
                        buttonLabel(item)
                    }
                    .buttonStyle(RoomButton(filled: deck.version == item))
                    .accessibilityLabel(accessibilityLabel(item))
                    .accessibilityAddTraits(deck.version == item ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            if let error = deck.removalError {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.accent)
                    .lineLimit(3)
            } else {
                Text(deck.removalStatus ?? hint)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(2)
            }
        }
        .disabled(deck.title == nil)
    }

    private var hint: String {
        if deck.readyVersions.count == VocalVersion.allCases.count {
            return "Switch versions while the song plays to compare them."
        }
        return "Demucs or RoFormer removes the vocals on this Mac. The first time takes a minute or more; after that, switching is instant."
    }

    @ViewBuilder
    private func buttonLabel(_ item: VocalVersion) -> some View {
        if deck.removingVersion == item {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(deck.removalPercent.map { "\(item.label) \($0)%" } ?? item.label)
            }
        } else if deck.readyVersions.contains(item) {
            Text(item.label)
        } else {
            Label(item.label, systemImage: deck.queuedVersions.contains(item) ? "clock" : "wand.and.stars")
        }
    }

    private func accessibilityLabel(_ item: VocalVersion) -> String {
        if item == .original { return "Original with vocals" }
        if deck.readyVersions.contains(item) { return "\(item.label) karaoke version" }
        return "Make \(item.label) karaoke version"
    }
}
