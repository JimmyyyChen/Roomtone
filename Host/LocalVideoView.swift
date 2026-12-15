import AVFoundation
import AVKit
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
            let current = player.currentTime().seconds
            let drift = current.isFinite ? abs(current - position) : .infinity
            if playing {
                // Pin the video's timeline to the deck's audible position, now.
                // After a jump on the time slider, catch up at once; small drift waits a moment.
                let late = player.rate == 0 || drift > 0.12
                if late, drift > 1 || Date().timeIntervalSince(lastResync) > 0.75 {
                    lastResync = Date()
                    pendingSeek = nil
                    player.setRate(1, time: time(position), atHostTime: CMClockGetTime(CMClockGetHostTimeClock()))
                }
            } else {
                if player.rate != 0 { player.pause() }
                if drift > 0.04 { seek(to: position) }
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
