import AVFoundation
import AVKit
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
                let late = player.rate == 0 || drift > 0.12
                if late, Date().timeIntervalSince(lastResync) > 0.75 {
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
