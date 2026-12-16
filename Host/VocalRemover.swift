import AppKit
import AVFAudio
import CryptoKit
import Foundation

/// The versions of a song Roomtone can play: the file as it is, or a karaoke version
/// made on this Mac by one of two vocal removal models.
enum VocalVersion: String, CaseIterable, Identifiable, Hashable {
    case original, demucs, roformer

    var id: String { rawValue }

    var label: String {
        switch self {
        case .original: "Original"
        case .demucs: "Demucs"
        case .roformer: "RoFormer"
        }
    }

    /// The audio-separator model for new versions first, then older models whose saved versions still count.
    /// Each model saves into a folder of its own name.
    var models: [String] {
        switch self {
        case .original: []
        case .demucs: ["htdemucs.yaml", "htdemucs_ft.yaml"]
        case .roformer: ["model_bs_roformer_ep_317_sdr_12.9755.ckpt"]
        }
    }

    /// Seconds of work per second of song, measured on an M1 Pro. Used until this Mac has timed a run of its own.
    fileprivate var defaultSpeed: Double {
        switch self {
        case .original: 0
        case .demucs: 0.3
        case .roformer: 2.6
        }
    }
}

/// Makes karaoke versions with the vocal remover that Tools/setup_vocal_remover.sh installs.
/// Versions are saved, so each one is made once, and changing songs never stops one.
///
/// One version is made at a time, in this order:
/// 1. the song on stage, the version you picked first;
/// 2. songs in Up next, in the order they'll play;
/// 3. other songs you asked for, oldest request first;
/// 4. versions made on their own, like the Fast version of a song you just saved.
/// A version you pick for the song on stage pauses whatever else is being made (unless that's
/// about to finish), and the paused one carries on from where it was afterwards.
@MainActor
final class VocalRemover: ObservableObject {
    static let shared = VocalRemover()

    struct Job: Hashable {
        let source: URL
        let version: VocalVersion
    }

    enum Phase { case loading, separating, saving }

    @Published private(set) var running: Job?
    /// Versions stopped partway for the song on stage, with how far they got. They carry on later.
    @Published private(set) var paused: [Job: Double] = [:]
    /// Versions not started yet, in the order they'll be made.
    @Published private(set) var waiting: [Job] = []
    @Published private(set) var phase = Phase.loading
    /// Steady progress of the running job, 0 to 1, from the time this Mac usually takes.
    @Published private(set) var progress = 0.0
    @Published private(set) var secondsLeft: Double?
    @Published private(set) var failures: [Job: String] = [:]
    /// Goes up each time a version is finished.
    @Published private(set) var revision = 0

    /// The song on stage. Its versions come first.
    var playing: URL? {
        didSet { if playing != oldValue { reprioritize() } }
    }

    /// The songs in Up next, in the order they'll play. Their versions come next.
    var upNext: [URL] = [] {
        didSet { if upNext != oldValue { reprioritize() } }
    }

    private struct Request {
        var asked: Bool
        let order: Int
    }

    /// One run of the vocal remover. A paused run is a stopped process that continues when resumed.
    private final class Run {
        let job: Job
        let process: Process
        let generation: Int
        let songSeconds: Double
        var phase = Phase.loading
        /// Seconds spent separating before the latest pause.
        var separated = 0.0
        /// When the current stretch of separating began. Nil while loading, saving or paused.
        var since: Date?
        var log = ""

        init(job: Job, process: Process, generation: Int, songSeconds: Double) {
            self.job = job
            self.process = process
            self.generation = generation
            self.songSeconds = songSeconds
        }

        var separatingSeconds: Double {
            separated + (since.map { Date().timeIntervalSince($0) } ?? 0)
        }

        func pauseClock() {
            if let since { separated += Date().timeIntervalSince(since) }
            since = nil
        }
    }

    /// At most this many runs wait paused at once, since each keeps its model in memory.
    private static let pauseLimit = 2
    /// A run this close to done finishes instead of pausing.
    private static let finishWithin = 30.0

    private var requests: [Job: Request] = [:]
    private var requestCount = 0
    private var runs: [Job: Run] = [:]
    private var generation = 0
    private var clock: Task<Void, Never>?

    init() {
        // A paused run would wait forever once Roomtone is gone, so every run stops when it quits.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopAll() }
        }
    }

    // MARK: Files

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

    static func instrumentalURL(for source: URL, version: VocalVersion) -> URL? {
        guard let song = songFolder(for: source) else { return nil }
        for model in version.models {
            let url = song.appending(path: model, directoryHint: .isDirectory).appending(path: "instrumental.wav")
            if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { return url }
        }
        return nil
    }

    func isReady(_ version: VocalVersion, for source: URL) -> Bool {
        version == .original || Self.instrumentalURL(for: source, version: version) != nil
    }

    func isMaking(_ version: VocalVersion, for source: URL) -> Bool {
        let job = Job(source: source, version: version)
        return running == job || waiting.contains(job) || paused[job] != nil
    }

    func failure(_ version: VocalVersion, for source: URL) -> String? {
        failures[Job(source: source, version: version)]
    }

    // MARK: Making versions

    /// Adds a version to the line, unless it's made or already in the line.
    /// `asked` is false for versions Roomtone makes on its own; those wait behind ones you picked.
    func make(_ version: VocalVersion, for source: URL, asked: Bool = true) {
        guard version != .original, !isReady(version, for: source) else { return }
        let job = Job(source: source, version: version)
        if isMaking(version, for: source) {
            if asked, requests[job]?.asked == false {
                requests[job]?.asked = true
                reprioritize()
            }
            return
        }
        failures[job] = nil
        requestCount += 1
        requests[job] = Request(asked: asked, order: requestCount)
        waiting.append(job)
        reprioritize()
    }

    /// Lower comes first: the song on stage, then Up next in order, then versions you asked for, then the rest.
    private func priority(_ job: Job) -> (Int, Int, Int, Int) {
        let request = requests[job] ?? Request(asked: false, order: .max)
        if job.source == playing { return (0, 0, request.asked ? 0 : 1, request.order) }
        if let place = upNext.firstIndex(of: job.source) { return (1, place, request.asked ? 0 : 1, request.order) }
        return (request.asked ? 2 : 3, 0, 0, request.order)
    }

    /// Which run goes next: the song on stage, then paused runs (they hold memory and are partly done), then the line.
    private func turn(_ job: Job) -> (Int, Int, Int, Int, Int) {
        let rank = priority(job)
        let group = rank.0 == 0 ? 0 : paused[job] != nil ? 1 : 2
        return (group, rank.0, rank.1, rank.2, rank.3)
    }

    private func reprioritize() {
        waiting.sort { priority($0) < priority($1) }
        let candidates = waiting + Array(paused.keys)
        guard let next = candidates.min(by: { turn($0) < turn($1) }) else { return }
        if let current = running {
            // Only the song on stage cuts in, and not when the other run is nearly done.
            guard priority(next).0 == 0, priority(current).0 > 0,
                  (secondsLeft ?? .infinity) > Self.finishWithin,
                  paused.count < Self.pauseLimit,
                  pause(current) else { return }
        }
        if paused[next] != nil {
            resume(next)
        } else {
            start(next)
        }
    }

    /// Stops and drops every version of a song that's being taken away, so nothing is made from it.
    func forget(_ source: URL) {
        let jobs = Set(waiting.filter { $0.source == source } + paused.keys.filter { $0.source == source }
                       + runs.keys.filter { $0.source == source })
        guard !jobs.isEmpty else { return }
        for job in jobs {
            waiting.removeAll { $0 == job }
            requests[job] = nil
            failures[job] = nil
            paused[job] = nil
            // Taken off the list first, so its end isn't counted as a failure.
            if let run = runs.removeValue(forKey: job) {
                run.process.resume()
                run.process.terminate()
            }
            if running == job {
                running = nil
                clock?.cancel()
                clock = nil
            }
        }
        reprioritize()
    }

    private func pause(_ job: Job) -> Bool {
        guard let run = runs[job], run.process.suspend() else { return false }
        run.pauseClock()
        paused[job] = progress
        running = nil
        clock?.cancel()
        clock = nil
        return true
    }

    private func resume(_ job: Job) {
        paused[job] = nil
        guard let run = runs[job], run.process.resume() else {
            runs[job]?.process.terminate()
            return
        }
        if run.phase == .separating { run.since = Date() }
        running = job
        phase = run.phase
        secondsLeft = nil
        startClock()
        advanceClock()
    }

    private func start(_ job: Job) {
        waiting.removeAll { $0 == job }
        guard let model = job.version.models.first,
              let output = Self.songFolder(for: job.source)?.appending(path: model, directoryHint: .isDirectory) else {
            fail(job, tr("無法讀取這個檔案。", "Roomtone couldn’t read that file."))
            return
        }
        guard Self.isInstalled else {
            fail(job, tr("尚未設定去人聲功能，請執行 Tools/setup_vocal_remover.sh 後再試一次。", "The vocal remover isn’t set up on this Mac. Run Tools/setup_vocal_remover.sh, then try again."))
            return
        }
        Self.removeLeftovers()

        let process = Process()
        process.executableURL = Self.python
        process.arguments = ["-I", "-u", Self.script.path(percentEncoded: false),
                             job.source.path(percentEncoded: false),
                             "--model", model,
                             "--models-dir", Self.models.path(percentEncoded: false),
                             "--out", output.path(percentEncoded: false)]
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        generation &+= 1
        let current = generation
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.output(text, generation: current) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.remember(text, generation: current) }
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { @MainActor in self?.ended(status: status, generation: current) }
        }

        do {
            try process.run()
        } catch {
            fail(job, tr("無法啟動去人聲功能，請再執行一次 Tools/setup_vocal_remover.sh。", "The vocal remover could not start. Run Tools/setup_vocal_remover.sh again."))
            return
        }
        let songSeconds = (try? AVAudioFile(forReading: job.source))
            .map { Double($0.length) / max($0.processingFormat.sampleRate, 1) } ?? 240
        runs[job] = Run(job: job, process: process, generation: current, songSeconds: songSeconds)
        running = job
        phase = .loading
        progress = 0
        secondsLeft = nil
        startClock()
    }

    private func fail(_ job: Job, _ message: String) {
        failures[job] = message
        requests[job] = nil
        reprioritize()
    }

    private func startClock() {
        clock?.cancel()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                self?.advanceClock()
            }
        }
    }

    /// The model reports progress once per pass, and Demucs makes several passes, so its own
    /// percentages restart. This counts time against how long this Mac usually takes instead.
    private func advanceClock() {
        guard let job = running, let run = runs[job] else { return }
        switch run.phase {
        case .loading:
            progress = 0
            secondsLeft = nil
        case .separating:
            let estimate = max(5, run.songSeconds * Self.speed(for: job.version))
            let elapsed = run.separatingSeconds
            progress = min(0.97, elapsed / estimate)
            secondsLeft = max(0, estimate - elapsed)
        case .saving:
            progress = 0.98
            secondsLeft = 0
        }
    }

    private func run(_ generation: Int) -> Run? {
        runs.values.first { $0.generation == generation }
    }

    private func output(_ text: String, generation: Int) {
        guard let run = run(generation) else { return }
        if text.contains("PHASE saving") {
            run.pauseClock()
            run.phase = .saving
        } else if text.contains("PHASE separating") {
            run.phase = .separating
            run.since = running == run.job ? Date() : nil
        } else {
            return
        }
        if running == run.job {
            phase = run.phase
            advanceClock()
        }
    }

    private func remember(_ text: String, generation: Int) {
        guard let run = run(generation) else { return }
        run.log = String((run.log + text).suffix(4000))
    }

    private func ended(status: Int32, generation: Int) {
        guard let run = run(generation) else { return }
        let job = run.job
        runs[job] = nil
        requests[job] = nil
        paused[job] = nil
        if running == job {
            running = nil
            clock?.cancel()
            clock = nil
        }
        if status == 0, isReady(job.version, for: job.source) {
            run.pauseClock()
            if run.songSeconds > 10, run.separated > 0 {
                Self.recordSpeed(run.separated / run.songSeconds, for: job.version)
            }
            revision += 1
        } else {
            let reason = run.log.split(whereSeparator: \.isNewline)
                .last { $0.hasPrefix("ERROR ") }
                .map { " " + $0.dropFirst(6) } ?? ""
            failures[job] = "The \(job.version.label) version could not be made." + reason
        }
        reprioritize()
    }

    private func stopAll() {
        for run in runs.values {
            run.process.resume()
            run.process.terminate()
        }
    }

    // MARK: Timing

    private static func speedKey(_ version: VocalVersion) -> String {
        "VocalRemoverSpeed." + (version.models.first ?? version.rawValue)
    }

    static func speed(for version: VocalVersion) -> Double {
        let saved = UserDefaults.standard.double(forKey: speedKey(version))
        return saved > 0 ? saved : version.defaultSpeed
    }

    private static func recordSpeed(_ measured: Double, for version: VocalVersion) {
        guard measured.isFinite, measured > 0 else { return }
        let blended = (speed(for: version) + measured) / 2
        UserDefaults.standard.set(blended, forKey: speedKey(version))
    }

    /// Removes half-made versions left by a run that was stopped, such as when the app quit.
    private static func removeLeftovers() {
        let manager = FileManager.default
        guard let songs = try? manager.contentsOfDirectory(at: stems, includingPropertiesForKeys: nil) else { return }
        for song in songs {
            let items = (try? manager.contentsOfDirectory(at: song, includingPropertiesForKeys: nil)) ?? []
            for item in items where item.lastPathComponent.hasPrefix(".partial-") {
                let age = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                // A run from another copy of Roomtone may still be writing; leave anything recent.
                if let age, Date().timeIntervalSince(age) < 3600 { continue }
                try? manager.removeItem(at: item)
            }
        }
    }
}
