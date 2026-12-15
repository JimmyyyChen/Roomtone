import AppKit
import SwiftUI

/// Saves a YouTube video to this Mac with yt-dlp, so Roomtone can play it as a local track
/// and change its key or remove its vocals.
@MainActor
final class VideoDownloader: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading
        case ready(URL)
        case failed(String)
    }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var video: YouTubeVideo?
    @Published private(set) var title: String?
    @Published private(set) var percent: Int?

    /// Videos go to Movies › Roomtone, one folder per video, so a video downloaded before opens right away.
    static var folder: URL { URL.moviesDirectory.appending(path: "Roomtone", directoryHint: .isDirectory) }
    static let outputTemplate = "%(id)s/%(title)s.%(ext)s"
    static let installCommand = "brew install yt-dlp ffmpeg"
    /// Apps opened from Finder get a bare PATH, so look where Homebrew and pipx put tools.
    private static let toolFolders = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin"]

    private var process: Process?
    private var generation = 0
    private var file: URL?
    private var errors: [String] = []
    private var whenReady: ((URL) -> Void)?

    var isBusy: Bool { process != nil }

    /// The same download as a Terminal command. Files it saves open here like any other download.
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

    /// Downloads the video as an MP4, then hands the file to `whenReady`.
    func download(_ video: YouTubeVideo, whenReady: @escaping (URL) -> Void) {
        guard process == nil else { return }
        self.video = video
        title = YouTubeTitles.shared.info(for: video)?.title
        percent = nil
        errors = []
        file = nil

        if let existing = Self.existingFile(for: video) {
            finish(existing, whenReady)
            return
        }
        guard let ytdlp = Self.tool("yt-dlp"), Self.tool("ffmpeg") != nil else {
            phase = .failed("Downloading uses yt-dlp and ffmpeg. Install them in Terminal with: \(Self.installCommand)")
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
            "--print", "after_move:ROOMTONE_FILE %(filepath)s",
            "--progress-template", "download:ROOMTONE_PROGRESS %(progress._percent_str)s",
            "--", video.watchURL.absoluteString
        ]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (Self.toolFolders + [environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"])
            .joined(separator: ":")
        process.environment = environment
        let output = Pipe()
        let errorOutput = Pipe()
        process.standardOutput = output
        process.standardError = errorOutput
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            phase = .failed("yt-dlp could not start. Try the Terminal command instead.")
            return
        }
        generation &+= 1
        let current = generation
        self.process = process
        self.whenReady = whenReady
        phase = .downloading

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

    func cancel() {
        generation &+= 1
        process?.interrupt()
        process = nil
        whenReady = nil
        percent = nil
        phase = .idle
    }

    /// Hides the status line once the result has been seen or used.
    func clear() {
        guard process == nil else { return }
        phase = .idle
    }

    private func read(_ line: String, generation: Int) {
        guard generation == self.generation else { return }
        if line.hasPrefix("ROOMTONE_PROGRESS ") {
            let number = line.dropFirst(18).trimmingCharacters(in: .whitespaces).dropLast()
            if let value = Double(number) { percent = min(Int(value), 100) }
        } else if line.hasPrefix("ROOMTONE_TITLE ") {
            title = String(line.dropFirst(15))
        } else if line.hasPrefix("ROOMTONE_FILE ") {
            file = URL(filePath: String(line.dropFirst(14)))
        } else if line.hasPrefix("ERROR: ") {
            errors.append(String(line.dropFirst(7)))
        }
    }

    private func exited(status: Int32, generation: Int) {
        guard generation == self.generation else { return }
        let handler = whenReady
        process = nil
        whenReady = nil
        percent = nil
        if let file, FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            finish(file, handler)
        } else {
            let reason = errors.last.map { " " + $0 } ?? ""
            phase = .failed("The download didn’t finish." + reason)
        }
    }

    private func finish(_ file: URL, _ handler: ((URL) -> Void)?) {
        title = file.deletingPathExtension().lastPathComponent
        phase = .ready(file)
        handler?(file)
    }
}

/// One line that follows a download: progress, the finished file, or what went wrong.
struct DownloadStatus: View {
    @ObservedObject var downloader: VideoDownloader
    let open: (URL) -> Void

    var body: some View {
        if downloader.phase != .idle {
            line.font(.system(size: 12))
        }
    }

    private var line: some View {
        HStack(spacing: 10) {
            switch downloader.phase {
            case .idle:
                EmptyView()
            case .downloading:
                ProgressView().controlSize(.small)
                Text("Downloading \(downloader.title ?? "video")" + (downloader.percent.map { " · \($0)%" } ?? "…"))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button("Cancel") { downloader.cancel() }.buttonStyle(RoomButton())
            case .ready(let file):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.green)
                Text("Downloaded \(downloader.title ?? "video").")
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button("Play in Local audio") { open(file) }.buttonStyle(RoomButton(filled: true))
                dismiss
            case .failed(let message):
                Text(message)
                    .foregroundStyle(Palette.accent)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let video = downloader.video {
                    let download = VideoDownloader.terminalCommand(for: video)
                    CopyCommandButton(command: message.contains(VideoDownloader.installCommand)
                                      ? VideoDownloader.installCommand + " && " + download
                                      : download)
                }
                dismiss
            }
        }
    }

    private var dismiss: some View {
        Button {
            downloader.clear()
        } label: {
            Image(systemName: "xmark")
        }
        .buttonStyle(RoomButton())
        .accessibilityLabel("Dismiss")
    }
}

/// Paste a YouTube link to save the video to this Mac.
struct YouTubeDownloadForm: View {
    @ObservedObject var downloader: VideoDownloader
    let start: (YouTubeVideo) -> Void
    @State private var link = ""

    var body: some View {
        let video = YouTubeVideo(link: link)
        VStack(alignment: .leading, spacing: 11) {
            Text("Download from YouTube").font(.system(size: 15, weight: .semibold))
            Text("Roomtone saves the video as an MP4 in Movies › Roomtone with yt-dlp, along with any subtitles the uploader added, then opens it here so you can change its key, remove the vocals or show the lyrics.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Paste a YouTube link", text: $link)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let video, !downloader.isBusy { start(video) } }
            HStack {
                if let video {
                    CopyCommandButton(command: VideoDownloader.terminalCommand(for: video))
                }
                Spacer()
                Button {
                    if let video { start(video) }
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .buttonStyle(RoomButton(filled: true))
                .disabled(video == nil || downloader.isBusy)
            }
        }
        .padding(16)
        .frame(width: 420)
        .background(Palette.canvas)
        .foregroundStyle(Palette.ink)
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
