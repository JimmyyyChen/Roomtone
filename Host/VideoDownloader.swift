import AppKit
import SwiftUI

/// Saves YouTube videos to this Mac with yt-dlp, so Roomtone can play them as local songs,
/// change their key and remove the singer.
///
/// Several songs save at once: two at a time, or one while a YouTube video is playing, so it doesn't stall.
/// Waiting songs go in this order: the YouTube song on stage, then Up next in play order,
/// then the rest in the order you asked. A song that fails stays in the list to retry and holds nothing up.
@MainActor
final class VideoDownloader: ObservableObject {
    struct Download: Identifiable, Equatable {
        enum State: Equatable {
            case waiting
            /// yt-dlp is reading the video's page. This is most of the wait on a fast connection.
            case starting
            case saving
            /// Joining the picture and sound into one file.
            case finishing
            case failed(String)
        }

        let video: YouTubeVideo
        var title: String
        var state = State.waiting
        /// 0 to 1, by bytes across the picture and the sound.
        var progress = 0.0

        var id: String { video.id }
        var isActive: Bool { state == .starting || state == .saving || state == .finishing }
        var isFailed: Bool {
            if case .failed = state { return true }
            return false
        }
    }

    /// Saving now, then waiting in the order they'll start, then failed.
    @Published private(set) var downloads: [Download] = []

    /// Called for each song that is saved, whether it was just downloaded or already on the Mac.
    var onSaved: ((YouTubeVideo, URL) -> Void)?

    /// The YouTube song on stage. It saves first.
    var stage: YouTubeVideo? {
        didSet { if stage != oldValue { startNext() } }
    }

    /// Up next, in play order. These save next.
    var upNext: [YouTubeVideo] = [] {
        didSet { if upNext != oldValue { startNext() } }
    }

    /// True while a YouTube video plays. Fewer songs save at once then, so the video doesn't stall.
    @Published var streaming = false {
        didSet { if streaming != oldValue { startNext() } }
    }

    /// How many songs save at once.
    var limit: Int { streaming ? 1 : 2 }

    /// Videos go to Movies › Roomtone, one folder per video, so a video downloaded before opens right away.
    static var folder: URL { folderOverride ?? URL.moviesDirectory.appending(path: "Roomtone", directoryHint: .isDirectory) }
    /// Another folder for tests.
    static var folderOverride: URL?
    static let outputTemplate = "%(id)s/%(title)s.%(ext)s"
    static let installCommand = "brew install yt-dlp ffmpeg"
    /// Apps opened from Finder get a bare PATH, so look where Homebrew and pipx put tools.
    private static let toolFolders = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin"]

    /// One run of yt-dlp.
    private final class Run {
        let video: YouTubeVideo
        let process: Process
        let generation: Int
        var file: URL?
        var errors: [String] = []
        /// The whole download's size, from yt-dlp's estimate before it starts.
        var expectedBytes: Double?
        /// How many files make up the video: usually two, the picture and the sound.
        var parts = 1
        var bytes: [String: (done: Double, total: Double)] = [:]

        init(video: YouTubeVideo, process: Process, generation: Int) {
            self.video = video
            self.process = process
            self.generation = generation
        }

        /// yt-dlp reports each file from 0 to 100% in turn, so this adds them up against the whole.
        var fraction: Double {
            let done = bytes.values.reduce(0) { $0 + $1.done }
            if let expectedBytes, expectedBytes > 0 { return done / expectedBytes }
            let each = bytes.values.reduce(0) { $0 + ($1.total > 0 ? $1.done / $1.total : 0) }
            return each / Double(max(parts, bytes.count, 1))
        }
    }

    private var runs: [String: Run] = [:]
    private var generation = 0
    private var requestOrder: [String: Int] = [:]
    private var requestCount = 0

    /// The same download as a Terminal command. Files it saves show up in My songs like any other download.
    static func terminalCommand(for video: YouTubeVideo) -> String {
        "yt-dlp --no-playlist -t mp4 --write-subs --sub-langs 'all,-live_chat' --sub-format 'vtt/srt' -i "
            + "-P ~/Movies/Roomtone -o '\(outputTemplate)' '\(video.watchURL.absoluteString)'"
    }

    /// A finished download of this video, if there is one. Skips pieces of a download that was stopped.
    static func existingFile(for video: YouTubeVideo) -> URL? {
        let manager = FileManager.default
        let items = (try? manager.contentsOfDirectory(at: folder.appending(path: video.id, directoryHint: .isDirectory),
                                                      includingPropertiesForKeys: nil)) ?? []
        guard !items.contains(where: { ["part", "ytdl"].contains($0.pathExtension) }) else { return nil }
        return items.first { item in
            item.pathExtension.lowercased() == "mp4"
                && item.deletingPathExtension().lastPathComponent.wholeMatch(of: /.*\.(f[0-9][\w-]*|temp)/) == nil
        }
    }

    private static func tool(_ name: String) -> URL? {
        let path = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        return (toolFolders + path)
            .map { URL(filePath: $0).appending(path: name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path(percentEncoded: false)) }
    }

    // MARK: The list

    func download(for video: YouTubeVideo) -> Download? {
        downloads.first { $0.video == video }
    }

    /// Saving now or waiting to. A failed song doesn't count.
    func isSaving(_ video: YouTubeVideo) -> Bool {
        download(for: video).map { !$0.isFailed } ?? false
    }

    /// Where a waiting song is in line: 1 starts next.
    func place(of video: YouTubeVideo) -> Int? {
        downloads.filter { $0.state == .waiting }.firstIndex { $0.video == video }.map { $0 + 1 }
    }

    /// Saves a song to My songs. A failed song tries again.
    func save(_ video: YouTubeVideo) {
        save([video])
    }

    /// Saves several songs. They all join the line first, then start in order.
    func save(_ videos: [YouTubeVideo]) {
        for video in videos { add(video) }
        startNext()
    }

    private func add(_ video: YouTubeVideo) {
        if let existing = Self.existingFile(for: video) {
            downloads.removeAll { $0.video == video }
            onSaved?(video, existing)
            return
        }
        if let index = downloads.firstIndex(where: { $0.video == video }) {
            guard downloads[index].isFailed else { return }
            downloads[index].state = .waiting
            downloads[index].progress = 0
        } else {
            requestCount += 1
            requestOrder[video.id] = requestCount
            downloads.append(Download(video: video, title: YouTubeTitles.shared.info(for: video)?.title ?? "YouTube video"))
        }
    }

    /// Stops saving a song, or takes a failed one off the list.
    func cancel(_ video: YouTubeVideo) {
        if let run = runs.removeValue(forKey: video.id) {
            run.process.interrupt()
        }
        downloads.removeAll { $0.video == video }
        startNext()
    }

    /// Lower saves sooner: the song on stage, then Up next in order, then the order you asked.
    private func priority(_ video: YouTubeVideo) -> (Int, Int) {
        if video == stage { return (0, 0) }
        if let place = upNext.firstIndex(of: video) { return (1, place) }
        return (2, requestOrder[video.id] ?? .max)
    }

    private func sortList() {
        func group(_ item: Download) -> Int { item.isActive ? 0 : item.isFailed ? 2 : 1 }
        downloads.sort { a, b in
            let (ga, gb) = (group(a), group(b))
            if ga != gb { return ga < gb }
            return priority(a.video) < priority(b.video)
        }
    }

    private func startNext() {
        sortList()
        while runs.count < limit, let next = downloads.first(where: { $0.state == .waiting }) {
            start(next.video)
            sortList()
        }
    }

    private func update(_ video: YouTubeVideo, _ change: (inout Download) -> Void) {
        guard let index = downloads.firstIndex(where: { $0.video == video }) else { return }
        change(&downloads[index])
    }

    // MARK: Running yt-dlp

    private func start(_ video: YouTubeVideo) {
        if let existing = Self.existingFile(for: video) {
            downloads.removeAll { $0.video == video }
            onSaved?(video, existing)
            return
        }
        guard let ytdlp = Self.tool("yt-dlp"), Self.tool("ffmpeg") != nil else {
            update(video) { $0.state = .failed(tr("儲存影片需要 yt-dlp 和 ffmpeg。請在終端機執行 \(Self.installCommand)", "Saving uses yt-dlp and ffmpeg. Install them in Terminal with: \(Self.installCommand)")) }
            return
        }

        let process = Process()
        process.executableURL = ytdlp
        process.arguments = [
            "--no-playlist", "-t", "mp4",
            // The uploader's subtitles, saved next to the video for LyricsStore. -i keeps a subtitle error from stopping the video.
            "--write-subs", "--sub-langs", "all,-live_chat", "--sub-format", "vtt/srt", "--ignore-errors",
            "-P", Self.folder.path(percentEncoded: false), "-o", Self.outputTemplate,
            "--newline", "--progress", "--color", "no_color",
            "--print", "video:ROOMTONE_TITLE %(title)s",
            "--print", "video:ROOMTONE_FORMAT %(format_id)s",
            "--print", "video:ROOMTONE_SIZE %(filesize,filesize_approx)s",
            "--print", "after_move:ROOMTONE_FILE %(filepath)s",
            "--progress-template",
            "download:ROOMTONE_PROGRESS %(info.format_id)s %(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s",
            "--", video.watchURL.absoluteString
        ]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (Self.toolFolders + [environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"])
            .joined(separator: ":")
        // yt-dlp is a Python script. Without this it holds its progress back until the end when writing to a pipe.
        environment["PYTHONUNBUFFERED"] = "1"
        process.environment = environment
        // Downloads give way to playback and the mic.
        process.qualityOfService = .utility
        let output = Pipe()
        let errorOutput = Pipe()
        process.standardOutput = output
        process.standardError = errorOutput
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            update(video) { $0.state = .failed(tr("無法啟動 yt-dlp，請改用終端機指令。", "yt-dlp could not start. Try the Terminal command instead.")) }
            return
        }
        generation &+= 1
        let current = generation
        runs[video.id] = Run(video: video, process: process, generation: current)
        update(video) { $0.state = .starting; $0.progress = 0 }

        Task.detached { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                for handle in [output.fileHandleForReading, errorOutput.fileHandleForReading] {
                    group.addTask {
                        do {
                            for try await line in handle.bytes.lines {
                                await self?.read(line, generation: current)
                            }
                        } catch {}
                    }
                }
            }
            process.waitUntilExit()
            let status = process.terminationStatus
            await self?.exited(status: status, generation: current)
        }
    }

    private func run(_ generation: Int) -> Run? {
        runs.values.first { $0.generation == generation }
    }

    private func read(_ line: String, generation: Int) {
        guard let run = run(generation) else { return }
        if line.hasPrefix("ROOMTONE_PROGRESS ") {
            let fields = line.dropFirst(18).split(separator: " ").map(String.init)
            guard fields.count >= 4, let done = Double(fields[1]) else { return }
            let total = Double(fields[2]) ?? Double(fields[3]) ?? 0
            run.bytes[fields[0]] = (done, max(total, done))
            let fraction = min(run.fraction, 1)
            update(run.video) { item in
                item.progress = max(item.progress, min(fraction, 0.99))
                if fraction >= 0.995, done >= total {
                    item.state = .finishing
                } else if item.state == .starting {
                    item.state = .saving
                }
            }
        } else if line.hasPrefix("ROOMTONE_TITLE ") {
            let title = String(line.dropFirst(15))
            update(run.video) { $0.title = title }
        } else if line.hasPrefix("ROOMTONE_FORMAT ") {
            run.parts = line.dropFirst(16).split(separator: "+").count
        } else if line.hasPrefix("ROOMTONE_SIZE ") {
            run.expectedBytes = Double(line.dropFirst(14).trimmingCharacters(in: .whitespaces))
        } else if line.hasPrefix("ROOMTONE_FILE ") {
            run.file = URL(filePath: String(line.dropFirst(14)))
        } else if line.hasPrefix("ERROR: ") {
            run.errors.append(String(line.dropFirst(7)))
        }
    }

    private func exited(status: Int32, generation: Int) {
        guard let run = run(generation) else { return }
        runs[run.video.id] = nil
        if let file = run.file, FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            downloads.removeAll { $0.video == run.video }
            requestOrder[run.video.id] = nil
            onSaved?(run.video, file)
        } else {
            let reason = run.errors.last.map { " " + $0 } ?? ""
            update(run.video) { $0.state = .failed(tr("下載未完成。", "The download didn’t finish.") + reason) }
        }
        startNext()
    }
}

struct CopyCommandButton: View {
    let command: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
        } label: {
            Label(copied ? "Copied" : "Copy terminal command", systemImage: copied ? "checkmark" : "terminal")
        }
        .buttonStyle(RoomButton())
        .help(command)
    }
}
