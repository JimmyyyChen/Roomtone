import SwiftUI
import WebKit

struct YouTubePlayer: NSViewRepresentable {
    enum PlaybackState: Int {
        case ended = 0, playing = 1, paused = 2

        var label: String {
            switch self {
            case .ended: tr("已結束", "Finished")
            case .playing: tr("播放中", "Playing")
            case .paused: tr("已暫停", "Paused")
            }
        }
    }

    let entry: KaraokeQueue.Entry
    let playOnLoad: Bool
    @Binding var volume: Double
    let failed: (String) -> Void
    let stateChanged: (PlaybackState) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(failed: failed, stateChanged: stateChanged) { volume = $0 }
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Only requests from the queue's Play and Next buttons start on load.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.add(context.coordinator, name: "roomtonePlayer")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        return view
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let percent = Int((min(max(volume, 0), 1) * 100).rounded())
        let coordinator = context.coordinator
        coordinator.failed = failed
        coordinator.stateChanged = stateChanged
        if coordinator.loaded == entry.id {
            coordinator.setVolume(percent, in: webView)
            return
        }
        guard let bundleID = Bundle.main.bundleIdentifier?.lowercased(),
              let baseURL = URL(string: "https://\(bundleID)/") else { return }
        coordinator.loaded = entry.id
        coordinator.volume = percent
        coordinator.navigation = webView.loadHTMLString(
            Self.playerHTML(entry: entry, origin: "https://\(bundleID)", volume: percent, play: playOnLoad),
            baseURL: baseURL)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "roomtonePlayer")
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    private static func playerHTML(entry: KaraokeQueue.Entry, origin: String, volume: Int, play: Bool) -> String {
        """
        <!doctype html>
        <html>
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>
          html, body, iframe { width: 100%; height: 100%; margin: 0; border: 0; background: black; }
          body { overflow: hidden; }
          iframe { display: block; }
        </style>
        <iframe id="player" title="YouTube video player"
          src="\(entry.track.video.embedURL.absoluteString)?enablejsapi=1&amp;origin=\(origin)&amp;playsinline=1"
          allow="autoplay; encrypted-media; picture-in-picture; fullscreen" allowfullscreen></iframe>
        <script>
          let player;
          let ready = false;
          let music = \(volume);
          let updateAt = 0;
          const notify = (event) => {
            window.webkit.messageHandlers.roomtonePlayer.postMessage({id: "\(entry.id.uuidString)", ...event});
          };

          window.roomtoneSetMusicVolume = (value) => {
            music = value;
            if (ready) {
              updateAt = Date.now();
              player.setVolume(music);
            }
          };

          window.onYouTubeIframeAPIReady = () => {
            player = new YT.Player('player', {
              events: {
                onReady(event) {
                  player = event.target;
                  ready = true;
                  window.roomtoneSetMusicVolume(music);
                  if (\(play)) player.playVideo();
                  setInterval(() => {
                    if (Date.now() - updateAt < 600) return;
                    const value = player.getVolume();
                    if (Number.isInteger(value) && value !== music) {
                      music = value;
                      notify({volume: value});
                    }
                  }, 500);
                },
                onStateChange(event) {
                  notify({state: event.data});
                },
                onAutoplayBlocked() {
                  notify({blocked: true});
                },
                onError(event) {
                  notify({error: event.data});
                }
              }
            });
          };
        </script>
        <script async src="https://www.youtube.com/iframe_api"></script>
        </html>
        """
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var loaded: UUID?
        var navigation: WKNavigation?
        var volume = 60
        var failed: (String) -> Void
        var stateChanged: (PlaybackState) -> Void
        private let volumeChanged: (Double) -> Void

        init(failed: @escaping (String) -> Void, stateChanged: @escaping (PlaybackState) -> Void,
             volumeChanged: @escaping (Double) -> Void) {
            self.failed = failed
            self.stateChanged = stateChanged
            self.volumeChanged = volumeChanged
        }

        func setVolume(_ newValue: Int, in webView: WKWebView) {
            guard volume != newValue else { return }
            volume = newValue
            applyVolume(in: webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard self.navigation === navigation else { return }
            applyVolume(in: webView)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame,
                  let body = message.body as? [String: Any],
                  let id = body["id"] as? String, id == loaded?.uuidString else { return }
            if let percent = body["volume"] as? Int, (0...100).contains(percent), percent != volume {
                volume = percent
                volumeChanged(Double(percent) / 100)
            } else if let value = body["state"] as? Int, let state = PlaybackState(rawValue: value) {
                stateChanged(state)
            } else if body["blocked"] as? Bool == true {
                failed(tr("按 YouTube 的播放鍵開始。", "Press Play in YouTube to start this backing track."))
            } else if let error = body["error"] as? Int, [2, 5, 100, 101, 150, 153].contains(error) {
                failed(tr("此影片無法嵌入播放。請換一部或到 YouTube 開啟。", "This video is unavailable in the embedded player. Try another karaoke upload or open it in YouTube."))
            }
        }

        private func applyVolume(in webView: WKWebView) {
            webView.evaluateJavaScript("window.roomtoneSetMusicVolume?.(\(volume));", completionHandler: nil)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if self.navigation === navigation, (error as NSError).code != NSURLErrorCancelled {
                failed(tr("無法載入 YouTube，請檢查網路或到 YouTube 開啟。", "YouTube could not load. Check your connection or open the video in YouTube."))
            }
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.navigationType == .linkActivated, let url = action.request.url, url.scheme == "https" {
                NSWorkspace.shared.open(url)
            }
            return nil
        }
    }
}
