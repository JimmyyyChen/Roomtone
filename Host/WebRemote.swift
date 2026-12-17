import Foundation
import Network

/// A remote in any phone's browser, for friends without the app: songs, the queue, the player and the levels.
/// Everything but the mic. The Mac serves one page on the Wi‑Fi; the link carries a key, so only people
/// who scanned the QR code on the Mac can use it.
@MainActor
final class WebRemote {
    static let shared = WebRemote()

    private weak var room: RoomHost?
    private var listener: NWListener?
    private let search = YouTubeSearch()
    /// Kept between launches, so a friend's saved link keeps working while the Mac's address stays the same.
    private let key: String = {
        if let saved = UserDefaults.standard.string(forKey: "WebRemoteKey"), saved.count >= 16 { return saved }
        let fresh = (0..<20).map { _ in String("abcdefghijkmnpqrstuvwxyz23456789".randomElement()!) }.joined()
        UserDefaults.standard.set(fresh, forKey: "WebRemoteKey")
        return fresh
    }()
    private static let preferredPort: NWEndpoint.Port = 8770

    func start(room: RoomHost) {
        self.room = room
        guard listener == nil else { return }
        listen(on: Self.preferredPort)
    }

    private func listen(on port: NWEndpoint.Port?) {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? port.map({ try NWListener(using: parameters, on: $0) }) ?? NWListener(using: parameters) else {
            if port != nil { listen(on: nil) }
            return
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready: self.ready(port: listener.port)
                case .failed:
                    listener.cancel()
                    self.listener = nil
                    self.room?.webRemoteURL = nil
                    // The usual port is taken: let the Mac pick one.
                    if port != nil { self.listen(on: nil) }
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        self.listener = listener
        listener.start(queue: .main)
    }

    private func ready(port: NWEndpoint.Port?) {
        guard let port, let host = Self.localAddress() else { return }
        room?.webRemoteURL = URL(string: "http://\(host):\(port.rawValue)/?k=\(key)")
    }

    // MARK: HTTP

    private func accept(_ connection: NWConnection) {
        connection.start(queue: .main)
        receive(connection, buffer: Data())
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { connection.cancel() }
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            MainActor.assumeIsolated {
                guard let self else { return connection.cancel() }
                var buffer = buffer
                if let data { buffer.append(data) }
                if let request = Request(buffer) {
                    self.respond(to: request, on: connection)
                } else if error != nil || done || buffer.count > 262_144 {
                    connection.cancel()
                } else {
                    self.receive(connection, buffer: buffer)
                }
            }
        }
    }

    private struct Request {
        let method: String
        let path: String
        let query: [String: String]
        let body: Data

        /// A whole request, or nil while more bytes are on the way.
        init?(_ data: Data) {
            guard let end = data.range(of: Data("\r\n\r\n".utf8)),
                  let head = String(data: data[..<end.lowerBound], encoding: .utf8) else { return nil }
            let lines = head.components(separatedBy: "\r\n")
            let first = lines.first?.split(separator: " ") ?? []
            guard first.count >= 2 else { return nil }
            let length = lines.dropFirst().compactMap { line -> Int? in
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, parts[0].lowercased() == "content-length" else { return nil }
                return Int(parts[1].trimmingCharacters(in: .whitespaces))
            }.first ?? 0
            let body = data[end.upperBound...]
            guard body.count >= length else { return nil }
            method = String(first[0])
            let target = URLComponents(string: String(first[1]))
            path = target?.path ?? "/"
            query = Dictionary((target?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            self.body = Data(body.prefix(length))
        }
    }

    private func respond(to request: Request, on connection: NWConnection) {
        // Spotify's sign-in comes back here through the relay page, without the room key in the address:
        // this page reads the key the web remote saved in the browser and goes back to it.
        if request.method == "GET", request.path == "/spotify-return" {
            return send(connection, type: "text/html; charset=utf-8", body: Data(Self.spotifyReturnPage.utf8))
        }
        guard request.query["k"] == key else {
            return send(connection, status: "403 Forbidden", type: "text/plain; charset=utf-8",
                        body: Data(tr("請用手機相機重新掃描 Mac 上的包廂 QR Code。", "Use your phone camera to rescan the room QR code on the Mac.").utf8))
        }
        switch (request.method, request.path) {
        case ("GET", "/"):
            send(connection, type: "text/html; charset=utf-8", body: Data(Self.page.utf8))
        case ("GET", "/api/state"):
            send(connection, json: state())
        case ("GET", "/api/search"):
            send(connection, json: searchState(request.query["q"] ?? ""))
        case ("GET", "/api/favorites"):
            send(connection, json: favoritesList())
        case ("POST", "/api/cheers"):
            guard let guest = try? JSONDecoder().decode(CheersGuest.self, from: request.body) else {
                return send(connection, status: "400 Bad Request", json: ["ok": false])
            }
            sendCheers(CheersCenter.shared.join(as: .browser(guest.id)), on: connection)
        case ("GET", "/api/cheers"):
            guard let id = request.query["round"].flatMap(UUID.init(uuidString:)) else {
                return send(connection, status: "400 Bad Request", json: ["ok": false])
            }
            sendCheers(id, on: connection)
        case ("POST", "/api/command"):
            guard let command = try? JSONDecoder().decode(SongCommand.self, from: request.body) else {
                return send(connection, status: "400 Bad Request", json: ["ok": false])
            }
            room?.perform(command)
            send(connection, json: state())
        case ("POST", "/api/level"):
            if let edit = try? JSONDecoder().decode(LevelEdit.self, from: request.body),
               let control = Self.controls[edit.control] {
                room?.remoteLevel(control, min(1, max(0, edit.value)))
            }
            send(connection, json: state())
        case ("POST", "/api/sound"):
            if let edit = try? JSONDecoder().decode(SoundEdit.self, from: request.body),
               VoicePreset.allCases.indices.contains(edit.index) {
                room?.remoteSound(VoicePreset.allCases[edit.index])
            }
            send(connection, json: state())
        default:
            send(connection, status: "404 Not Found", type: "text/plain", body: Data("Not found".utf8))
        }
    }

    private struct LevelEdit: Decodable { let control: String; let value: Double }
    private struct SoundEdit: Decodable { let index: Int }
    private struct CheersGuest: Decodable { let id: UUID }

    private func sendCheers(_ id: UUID, on connection: NWConnection) {
        guard let round = CheersCenter.shared.snapshot(for: id), let body = try? JSONEncoder().encode(round) else {
            return send(connection, status: "404 Not Found", json: ["ok": false])
        }
        send(connection, type: "application/json; charset=utf-8", body: body)
    }

    private static let controls: [String: MixerControl] = [
        "music": .music, "mic": .mic, "echo": .echo, "reverb": .reverb, "effect": .effect,
        "noiseReduction": .noiseReduction, "muteOutput": .muteOutput,
    ]

    private func send(_ connection: NWConnection, status: String = "200 OK", json: Any) {
        let body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
        send(connection, status: status, type: "application/json; charset=utf-8", body: body)
    }

    private func send(_ connection: NWConnection, status: String = "200 OK", type: String, body: Data) {
        var reply = Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
        reply.append(body)
        connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: What the page shows

    private func state() -> [String: Any] {
        guard let room else { return [:] }
        let player = room.playerState
        var state: [String: Any] = [
            "chinese": AppLanguage.shared.chinese,
            "player": [
                "title": player.title as Any, "saved": player.saved, "playing": player.playing,
                "position": player.position, "duration": player.duration, "semitones": player.semitones,
                "karaoke": player.karaoke, "karaokePending": player.karaokePending,
                "lyricsAvailable": player.lyricsAvailable, "lyricsShown": player.lyricsShown,
                "lyricsSize": player.lyricsSize, "bigVideo": player.bigVideo,
            ],
            "upcoming": room.songs.upcoming.map { queueEntry($0, room: room) },
            "library": room.librarySongs.map { song -> [String: Any] in
                ["id": song.id, "title": song.title, "number": song.number,
                 "video": song.video?.id as Any, "backing": song.backing]
            },
        ]
        if let current = room.songs.current { state["current"] = queueEntry(current, room: room) }
        let mixer = room.mixer
        state["mics"] = room.mics.map { ["number": $0.number, "live": $0.live] }
        state["mixer"] = [
            "music": mixer.level(.music), "mic": mixer.level(.mic), "echo": mixer.level(.echo),
            "reverb": mixer.level(.reverb), "effect": mixer.level(.effect),
            "noiseReduction": mixer.level(.noiseReduction), "muted": mixer.muted,
            "sound": VoicePreset.allCases.firstIndex(of: mixer.sound) ?? 0,
        ]
        state["sounds"] = VoicePreset.allCases.map(\.title)
        // So a friend can sign in to their own Spotify in the browser, through the https relay page.
        if let clientID = room.spotifyClientID {
            state["spotify"] = ["clientID": clientID, "redirect": SpotifyAuth.webRedirectURI]
        }
        // Just how many: the page asks for the songs themselves when a shelf opens.
        state["favorites"] = [
            "a": room.favorites.filter { $0.source == .appleMusic }.count,
            "s": room.favorites.filter { $0.source == .spotify }.count,
        ]
        let press = player.vocalsPress
        state["vocals"] = [
            "state": player.vocals.rawValue, "caption": player.vocalsCaption, "singerOn": player.singerOn,
            "pressTitle": press.title, "pressDetail": press.detail as Any,
        ]
        return state
    }

    /// Apple Music and Spotify favorites on the Mac. Picking one searches YouTube for `q`.
    private func favoritesList() -> [[String: Any]] {
        (room?.favorites ?? []).map { ["id": $0.id, "t": $0.title, "a": $0.artist, "s": $0.source.rawValue, "q": $0.searchText] }
    }

    private func queueEntry(_ entry: KaraokeQueue.Entry, room: RoomHost) -> [String: Any] {
        var result: [String: Any] = ["id": entry.id.uuidString, "title": room.songTitle(entry) ?? ""]
        if let video = entry.video { result["video"] = video.id }
        if let savedID = entry.savedID { result["savedID"] = savedID }
        return result
    }

    private func searchState(_ text: String) -> [String: Any] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let video = YouTubeVideo(link: text) {
            let track = KaraokeTrack(video: video)
            return ["searching": false, "results": [["id": video.id, "title": track.name, "channel": track.artist ?? ""]]]
        }
        guard !text.isEmpty else { return ["searching": false, "results": []] }
        guard search.hasKey else {
            return ["searching": false, "results": [], "failure": tr("Mac 沒有設定 YouTube 搜尋。", "YouTube search isn't set up on the Mac.")]
        }
        if !search.shows(text) { search.search(text) }
        var reply: [String: Any] = [
            "searching": search.searching,
            "results": search.results.map { ["id": $0.id, "title": $0.title, "channel": $0.channel] },
        ]
        switch search.failure {
        case .quota: reply["failure"] = tr("今天的 YouTube 搜尋次數用完了。", "YouTube searches are used up for today.")
        case .offline: reply["failure"] = tr("Mac 連不上 YouTube。", "The Mac can't reach YouTube.")
        case .rejected(let why): reply["failure"] = why
        case nil: break
        }
        return reply
    }

    // MARK: Address

    /// The Mac's address on the Wi‑Fi: en0 first, then any other private IPv4 address.
    private static func localAddress() -> String? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return nil }
        defer { freeifaddrs(first) }
        var found: [(name: String, address: String)] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            guard text.hasPrefix("192.168.") || text.hasPrefix("10.") || text.hasPrefix("172.") else { continue }
            found.append((String(cString: entry.ifa_name), text))
        }
        return (found.first { $0.name == "en0" } ?? found.first)?.address
    }

    // MARK: The page

    /// One page, styled like the Roomtone remote: dark plastic, a green screen and rubber keys.
    static let spotifyReturnPage = #"""
<!doctype html>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="referrer" content="no-referrer">
<title>Roomtone</title>
<body style="margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#141a33;color:#f4e7b0;font:18px -apple-system,system-ui,sans-serif;text-align:center;padding:24px">
<p id="m">回到 Roomtone…<br>Going back to Roomtone…</p>
<script>
let saved = null;
try { saved = JSON.parse(localStorage.getItem("rtSpotifySignIn") || "null"); } catch (e) {}
if (saved && saved.k) {
  location.replace("/?k=" + encodeURIComponent(saved.k) + "#spotify=" + encodeURIComponent(location.hash.slice(1)));
} else {
  document.getElementById("m").textContent = "請用手機相機重新掃描 Mac 上的包廂 QR Code，再登入一次。 Scan the room QR code on the Mac again, then sign in again.";
}
</script>
"""#

    static let page = #"""
<!doctype html>
<html lang="zh-Hant">
<head>
<meta charset="utf-8">
<script>
// Keep the mic ticket out of saved or shared browser links.
if (location.hash) history.replaceState(null, "", location.pathname + location.search);
</script>
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="theme-color" content="#1c1a1d">
<meta name="apple-mobile-web-app-capable" content="yes">
<title>Roomtone 遙控器</title>
<style>
:root {
  --body: #232124; --body2: #2f2c30; --rubber: #4c4a4e; --rubber2: #5a585c; --key: #eeeae1; --print: #dcd4c2;
  --lcd1: #c4d9ad; --lcd2: #8fbd9c; --ink: #0e2929; --orange: #d68045; --red: #c2546a; --green: #579975;
  --yellow: #dbb352; --blue: #5473b3; --led: #eb523d; --amber: #faad52;
  /* The song machine's key colors, muted like old plastic. */
  --k-grey: #4f4f4f; --k-amber: #b07545; --k-red: #8c332b; --k-yellow: #c2a661; --k-green: #4d704d; --k-blue: #485c87;
  --silver: #ccc9bf; --lamp: #ff4026;
}
* { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
html, body { margin: 0; color: var(--key);
  font: 15px/1.3 -apple-system, "PingFang TC", "Helvetica Neue", sans-serif; }
/* The page is the remote, edge to edge: brushed metal on top like the song machine, matte plastic keys below. */
html { background: #151515; overflow-x: clip; }
body { min-height: 100vh; min-height: 100dvh;
  background: radial-gradient(#ffffff0a 0.6px, transparent 0.8px) 0 0 / 3px 3px,
              radial-gradient(#ffffff07 0.6px, transparent 0.8px) 1.5px 1.5px / 4px 4px,
              linear-gradient(#292929, #1e1e1e 40%, #171717); }
.remote { --side: max(14px, calc((100vw - 560px) / 2)); min-height: 100vh; min-height: 100dvh;
  padding: 0 var(--side) calc(env(safe-area-inset-bottom) + 18px); }
.plate { position: relative; margin: 0 calc(-1 * var(--side)) 6px; padding: calc(env(safe-area-inset-top) + 10px) var(--side) 18px;
  background: repeating-linear-gradient(0deg, #ffffff08 0 .6px, transparent .6px 1.4px, #0000000d 1.4px 2px),
              linear-gradient(100deg, transparent 20%, #ffffff12 50%, transparent 80%),
              linear-gradient(#454545, #2e2e2e 55%, #242424);
  box-shadow: 0 1.5px 0 #000c, 0 2.5px 0 #ffffff1a, 0 6px 10px #0008; }
.plate::before, .plate::after { content: ""; position: absolute; bottom: 6px; width: 9px; height: 9px; border-radius: 50%;
  background: linear-gradient(#0009, #0009) center / 6px 1.2px no-repeat, linear-gradient(#0009, #0009) center / 1.2px 6px no-repeat,
              radial-gradient(circle at 35% 30%, #b3b3b3, #474747 70%); transform: rotate(28deg); box-shadow: 0 .6px .5px #0009; }
.plate::before { left: 8px; } .plate::after { right: 8px; }
.top { display: flex; align-items: center; justify-content: space-between; padding: 2px 6px 10px; }
.brand { font: 900 16px -apple-system, "Helvetica Neue", sans-serif; letter-spacing: 2.5px; color: var(--silver);
  text-shadow: 0 -1px 0 #0009; line-height: 1.15; }
.brand .model { font: 700 10px ui-monospace, Menlo, monospace; letter-spacing: 0; margin-left: 4px; }
.brand small { display: block; font: 800 9.5px -apple-system, sans-serif; letter-spacing: 1.5px; color: #a9a597; }
.ir { width: 22px; height: 10px; border-radius: 6px; background: #3b1415; box-shadow: inset 0 1px 2px #000; }
.ir.on { background: var(--led); box-shadow: 0 0 8px var(--led); }
.lcd { position: relative; border-radius: 9px; padding: 10px 11px 9px; color: var(--ink);
  background: linear-gradient(var(--lcd1), var(--lcd2)); box-shadow: 0 0 0 9px #161517, 0 0 0 10px #ffffff12,
  inset 0 0 18px #0003; font-family: ui-monospace, "SF Mono", Menlo, monospace; margin: 10px 10px 4px;
  text-shadow: 1px 1px 0 #0e292930; }
.lcd::after { content: ""; position: absolute; inset: 0; border-radius: 9px; pointer-events: none;
  background: repeating-linear-gradient(0deg, #0000 0 2px, #0e29290d 2px 3px); }
.lcd .row { display: flex; justify-content: space-between; gap: 8px; font-size: 12px; font-weight: 700; }
.tag { background: var(--ink); color: var(--lcd1); padding: 0 4px; }
.title { font-size: 17px; font-weight: 800; margin: 6px 0 4px; overflow-wrap: anywhere; min-width: 0; }
.now-line { display: flex; justify-content: space-between; align-items: center; gap: 8px; }
.lcd-label { font-size: 10px; font-weight: 800; letter-spacing: .05em; opacity: .8; }
.next-line { display: flex; align-items: center; gap: 8px; border-top: 1px solid #0e29295c; margin-top: 7px; padding-top: 5px; }
.next-line .name { flex: 1; min-width: 0; overflow-wrap: anywhere; font-size: 13px; font-weight: 800; }
.bar { height: 6px; border: 1.3px solid var(--ink); margin: 6px 0 4px; }
.bar i { display: block; height: 100%; background: var(--ink); width: 0; }
.tabs { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 9px; margin: 26px 0 16px; }
.tabs .key { font-size: 15px; min-height: 52px; }
.search-results { max-height: min(43rem, 55dvh); overflow-y: auto; }
.playback-controls { display: grid; gap: 16px; margin: 4px 0 16px; }
.playback-controls .key { min-height: 44px; }
.vox { display: flex; align-items: center; justify-content: center; }
.vox .cap { position: absolute; top: -17px; left: -10px; right: -10px; text-align: center; font: 800 10px ui-monospace, Menlo, monospace;
  color: var(--print); opacity: .8; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.vox.karaoke .cap { color: var(--amber); opacity: 1; }
.vox .dim { opacity: .4; }
.search { display: flex; gap: 10px; align-items: center; margin: 6px 6px 4px; }
.search input { margin: 0; flex: 1; width: auto; }
.search .key { min-width: 52px; font-size: 18px; }
.thumb { width: 72px; height: 40px; border-radius: 3px; object-fit: cover; flex: none; background: #0e292922;
  box-shadow: 0 0 0 1px #0e2929aa; filter: saturate(.85); }
.sub { font-weight: 800; font-size: 11px; letter-spacing: .5px; padding: 8px 10px 2px; opacity: .7; }
button { font: inherit; color: var(--key); border: 0; cursor: pointer; }
/* A chunky glossy key that stands up off the body: its side wall is stacked shadows, and pressing sinks it. */
.key { --k: var(--k-grey); --side-c: color-mix(in srgb, var(--k) 48%, #000);
  position: relative; border-radius: 11px; padding: 0 6px; min-height: 48px; font-weight: 800; font-size: 15px;
  margin-bottom: 6px; color: var(--key);
  background: linear-gradient(#ffffff3d 0, #ffffff0d 46%, transparent 48%) padding-box,
              radial-gradient(circle at 35% 10%, #ffffff26, transparent 60%),
              linear-gradient(color-mix(in srgb, var(--k) 78%, #fff), var(--k) 55%, color-mix(in srgb, var(--k) 80%, #000));
  box-shadow: inset 0 1px 0 #ffffff55, inset 0 -1px 0 #0005, 0 0 0 .5px #0009,
              0 1px 0 var(--side-c), 0 2px 0 var(--side-c), 0 3px 0 var(--side-c), 0 4px 0 var(--side-c),
              0 5px 0 color-mix(in srgb, var(--k) 38%, #000), 0 6px 0 color-mix(in srgb, var(--k) 32%, #000),
              0 7px 0 1.5px #000b, 0 10px 12px #000a;
  text-shadow: 0 -1px 0 #0007; transition: transform .05s, box-shadow .05s; }
.key:active, .key.down { transform: translateY(5px);
  box-shadow: inset 0 1px 0 #ffffff30, inset 0 -1px 0 #0005, 0 0 0 .5px #0009,
              0 1px 0 var(--side-c), 0 2px 0 1.5px #000b, 0 3px 4px #000a; }
.key:disabled, .key.dim { opacity: .45; }
.key.lit { box-shadow: inset 0 1px 0 #ffffff55, 0 0 0 .5px #0009, 0 1px 0 var(--side-c), 0 2px 0 var(--side-c), 0 3px 0 var(--side-c),
  0 4px 0 var(--side-c), 0 5px 0 var(--side-c), 0 6px 0 var(--side-c), 0 7px 0 1.5px #000b, 0 0 14px color-mix(in srgb, var(--k) 70%, transparent); }
.lamp { position: absolute; top: -12px; left: 50%; width: 6px; height: 6px; margin-left: -3px; border-radius: 50%;
  background: #3a0b07; box-shadow: 0 0 0 .5px #0008; }
.on .lamp { background: var(--lamp); box-shadow: 0 0 6px var(--lamp); }
.amber { --k: var(--k-amber); } .orange { --k: var(--k-amber); } .red { --k: var(--k-red); } .green { --k: var(--k-green); }
.yellow { --k: var(--k-yellow); color: #1a1a1a; text-shadow: 0 1px 0 #fff4; } .blue { --k: var(--k-blue); }
.grid { display: grid; gap: 10px; }
.g3 { grid-template-columns: repeat(3, 1fr); } .g2 { grid-template-columns: repeat(2, 1fr); }
.big { min-height: 64px; font-size: 20px; border-radius: 32px; }
.step { display: grid; grid-template-columns: 52px 1fr 52px; gap: 8px; align-items: center; }
.step .val { text-align: center; font: 700 15px ui-monospace, Menlo, monospace; color: var(--print); }
.step .name { grid-column: 1 / -1; font-size: 12px; color: var(--print); letter-spacing: .5px; margin-bottom: -4px; }
.sec { margin-top: 16px; } .hide { display: none !important; }
.list { background: linear-gradient(var(--lcd1), var(--lcd2)); color: var(--ink); border-radius: 9px; overflow: hidden;
  font-family: ui-monospace, "SF Mono", Menlo, monospace; box-shadow: 0 0 0 6px #161517, inset 0 0 14px #0003; margin: 10px 6px; }
.item { display: flex; flex-wrap: wrap; align-items: center; gap: 6px 8px; padding: 9px 10px; border-bottom: 1px solid #0e292933; }
.item .acts { flex: 1 1 100%; display: flex; justify-content: flex-end; align-items: center; gap: 8px; }
.item .actions { flex: 0 0 auto; position: relative; }
.actions summary { list-style: none; cursor: pointer; padding: 8px; font-weight: 900; text-align: center;
  min-width: 36px; min-height: 40px; box-shadow: inset 0 0 0 1px #0e29295c; border-radius: 4px; }
.actions summary::-webkit-details-marker { display: none; }
.actions[open] summary { background: #0e292925; }
.actions .choices { display: flex; gap: 6px; flex-wrap: wrap; padding: 6px 0 0; }
.queue-status { font-size: 11px; font-weight: 800; }
.add-song:disabled { opacity: .5; }
.item:last-child { border-bottom: 0; }
.item .t { flex: 1; min-width: 0; font-weight: 700; font-size: 14px; overflow: hidden; display: -webkit-box;
  -webkit-line-clamp: 2; -webkit-box-orient: vertical; }
.item .t small { display: block; font-weight: 500; font-size: 11px; opacity: .7; }
.item .n { font-weight: 800; font-size: 12px; opacity: .75; }
.mini { background: var(--ink); color: var(--lcd1); border: 0; border-radius: 4px; min-height: 40px; padding: 6px 9px; font: 700 12px ui-monospace, Menlo, monospace; white-space: nowrap; }
.mini.alt { background: transparent; color: var(--ink); box-shadow: inset 0 0 0 1.4px var(--ink); }
.empty { padding: 14px 10px; font-size: 13px; }
input { width: 100%; font: 600 16px ui-monospace, Menlo, monospace; color: var(--ink); border: 0; outline: 0;
  background: linear-gradient(var(--lcd1), var(--lcd2)); border-radius: 8px; padding: 12px; box-shadow: 0 0 0 6px #161517; margin: 6px 6px 0;
  width: calc(100% - 12px); }
input::placeholder { color: #0e292966; }
.toast { position: fixed; left: 50%; top: calc(env(safe-area-inset-top) + 14px); transform: translate(-50%, -30px); opacity: 0;
  background: #0e2929f2; color: var(--lcd1); font: 800 16px ui-monospace, Menlo, monospace; padding: 11px 14px; border-radius: 5px;
  box-shadow: inset 0 0 0 2px #0e2929, inset 0 0 0 3px #c4d9ad59, 0 6px 18px #0008; transition: .2s; width: min(380px, calc(100vw - 28px));
  z-index: 9; pointer-events: none; }
.toast.show { opacity: 1; transform: translate(-50%, 0); }
.toast.hint::before { content: "⚠ "; }
.toast small { display: block; margin-top: 4px; font-size: 13px; font-weight: 600; opacity: .9; line-height: 1.35; }
.note { text-align: center; font-size: 12px; color: #9c9585; margin-top: 14px; }
.stripe { height: 4px; border-radius: 2px; margin: 0 8px 12px; background: linear-gradient(90deg, #e06b6b, #e7a74f, #e5d35b, #67b37a, #5a8fd6, #9a6ad0); opacity: .55; }
#raise-glass { margin: 0 12px 4px auto; min-height: 38px; padding: 0 12px; }
.cheers-dialog { color: var(--key); width: min(360px, calc(100% - 32px)); border: 1px solid #b8945488; border-radius: 16px;
  background: linear-gradient(155deg, #30241f, #15191b 55%, #111516); box-shadow: 0 16px 50px #000a; padding: 17px 18px 20px; text-align: center; }
.cheers-dialog::backdrop { background: #080809d9; }
.cheers-close { display: block; background: transparent; color: var(--print); border: 1px solid #ffffff33;
  border-radius: 9px; min-width: 40px; min-height: 40px; font-size: 20px; margin-left: auto; }
.cheers-heading { margin: 2px 0 6px; font: 700 29px Georgia, serif; color: var(--amber); }
.cheers-copy { min-height: 38px; margin: 0; color: var(--print); }
.cheers-actions { display: flex; justify-content: center; gap: 10px; margin-top: 12px; }
.cheers-actions .key { flex: 1; padding: 0 10px; }
.beer-stage { height: 192px; display: grid; place-items: center; position: relative; overflow: hidden; }
.beer-stage::after { content: ""; position: absolute; width: 96px; height: 96px; top: 34px; left: calc(50% - 48px);
  border: 2px solid #ffda88; border-radius: 50%; opacity: 0; pointer-events: none; }
.beer-stage.impact::after { animation: glass-impact 450ms ease-out; }
@keyframes glass-impact { 0% { opacity: .78; transform: scale(.55); } 100% { opacity: 0; transform: scale(1.55); } }
.beer-glass { --beer: .79; --lean: 0deg; position: relative; width: 94px; height: 133px; border: 1.5px solid #d3e0de9c;
  border-bottom: 6px solid #e2e6de8f; border-radius: 9px 9px 22px 22px / 7px 7px 16px 16px; overflow: hidden;
  background: linear-gradient(100deg, #8fb7b711, #e9fff220 20%, #0002 33% 76%, #ffefb13f 92%, #f8ffdd0d);
  box-shadow: inset 7px 0 10px #e0fff51a, inset -7px 0 8px #d0ffed17, 0 8px 16px #0006;
  transform: rotate(var(--lean)); transition: transform 250ms ease-out; }
.beer-glass::after { content: ""; position: absolute; inset: 14px 6px 9px; border-radius: 20%;
  background: radial-gradient(circle at 22% 32%, #ebfdfb75 0 1px, transparent 2px) 0 0 / 21px 25px,
              radial-gradient(circle at 73% 19%, #fbffd34f 0 .8px, transparent 1.8px) 0 0 / 17px 31px;
  mask-image: linear-gradient(100deg, #000 0%, #0005 45%, #000 94%); pointer-events: none; }
.beer-liquid { position: absolute; inset: auto 4px 0; height: calc(100% * var(--beer));
  border-top: 10px solid #fff1c5; border-radius: 45% 40% 18px 18px / 5px 6px 8px 8px;
  background: radial-gradient(circle at 24% 64%, #ffef915e 0 1px, transparent 2px) 0 0 / 13px 16px,
              linear-gradient(100deg, #a14c13, #ec9e34 35%, #d78321 71%, #fbc368); transition: height 300ms ease-out; }
.beer-glass.empty .beer-liquid { opacity: 0; }
.beer-stage.raising .beer-glass { animation: glass-raise 1080ms ease-out both; }
@keyframes glass-raise { 0% { transform: translateY(22px) rotate(0); } 53% { transform: translateY(-16px) rotate(11deg); }
  64% { transform: translateY(-12px) rotate(4deg); } 100% { transform: translateY(0) rotate(0); } }
@media (prefers-reduced-motion: reduce) {
  .beer-glass, .beer-liquid, .beer-stage.raising .beer-glass, .beer-stage.impact::after { animation: none; transition: none; }
}
/* The printed manual: a little booklet that opens and turns its pages in 3D. The pages lie flat to read. */
.manual-link { background: none; border: 0; color: var(--amber); font: 700 13px -apple-system, sans-serif; padding: 6px 8px; }
.manual { position: fixed; inset: 0; z-index: 50; background: rgba(0,0,0,.74); display: flex; flex-direction: column;
  align-items: center; justify-content: center; gap: 16px; padding: 16px; }
.manual.hide { display: none; }
.mstage { perspective: 1400px; }
.mbook { position: relative; width: min(84vw, 360px, calc((100vh - 120px) / 1.38)); aspect-ratio: 1 / 1.38;
  transform: rotateX(7deg); transform-origin: 50% 100%; animation: mrise .5s cubic-bezier(.2,.8,.3,1);
  transform-style: preserve-3d; }
@keyframes mrise { from { transform: translateY(40vh) rotateX(50deg) scale(.85); opacity: 0; } }
@media (prefers-reduced-motion: reduce) { .mbook { animation: none; } .leaf { transition: none !important; } }
.mbook::before { content: ""; position: absolute; inset: -6px -7px -8px -7px; background: #701917; border-radius: 6px;
  box-shadow: 0 16px 36px rgba(0,0,0,.55); transform: translateZ(-2px); }
.leaf { position: absolute; inset: 0; transform-origin: 0 50%; transform-style: preserve-3d;
  transition: transform .6s ease-in-out, visibility 0s 0s; }
.leaf.turned { transform: rotateY(-178deg); visibility: hidden; transition: transform .6s ease-in-out, visibility 0s .6s; }
.face { position: absolute; inset: 0; backface-visibility: hidden; -webkit-backface-visibility: hidden; overflow: hidden;
  background: linear-gradient(90deg, rgba(0,0,0,.07), transparent 12%, transparent 92%, rgba(0,0,0,.04)), #f2ead6;
  color: #29241f; text-align: left; padding: 22px 22px 16px; display: flex; flex-direction: column; gap: 10px; border-radius: 2px; }
.face.back { transform: rotateY(180deg); background: #e9dfc8; }
.face.cover { background: linear-gradient(135deg, #9e211c, #751411); color: #f5cc66; align-items: center; justify-content: center;
  text-align: center; gap: 12px; border-radius: 3px; cursor: pointer; }
.face.cover::after { content: ""; position: absolute; inset: 14px; border: 1.5px solid rgba(245,204,102,.7); border-radius: 3px; pointer-events: none; }
.cover .brand2 { font: 900 30px -apple-system, sans-serif; letter-spacing: 4px; }
.cover .model2 { font: 700 15px ui-monospace, Menlo, monospace; }
.cover .rule { width: 50%; height: 2px; background: #f5cc66; }
.cover .icon { font-size: 64px; line-height: 1.1; filter: grayscale(1) sepia(1) saturate(3) hue-rotate(-10deg); }
.cover .t1 { font: 800 30px -apple-system, "PingFang TC", sans-serif; }
.cover .t2 { font: 600 15px -apple-system, "PingFang TC", sans-serif; opacity: .85; }
.cover .t3 { font: 700 14px -apple-system, sans-serif; margin-top: 18px; }
.mhead { display: flex; justify-content: space-between; color: #9e211c; font: 700 10px ui-monospace, Menlo, monospace;
  border-bottom: 1.2px solid #9e211c; padding-bottom: 6px; }
.mtitle { display: flex; align-items: center; gap: 10px; font: 800 20px -apple-system, "PingFang TC", sans-serif; margin-top: 4px; }
.mstep { width: 34px; height: 34px; border-radius: 50%; background: #9e211c; color: #fff; display: grid; place-items: center;
  font: 900 19px -apple-system, sans-serif; flex: none; }
.micon { font-size: 44px; text-align: center; margin: 4px 0; filter: grayscale(1) contrast(1.2); opacity: .8; }
.face ul { margin: 0; padding-left: 18px; font: 500 14px/1.5 -apple-system, "PingFang TC", sans-serif; }
.face li { margin-bottom: 6px; } .face li::marker { color: #9e211c; }
.mnote { margin-top: auto; color: #9e211c; border: 1px solid rgba(158,33,28,.6); border-radius: 3px; padding: 8px;
  font: 600 12px/1.4 -apple-system, "PingFang TC", sans-serif; }
.mnum { text-align: center; font: 600 10px ui-monospace, Menlo, monospace; color: rgba(41,36,31,.6); }
.mkeys { display: flex; gap: 10px; align-items: center; }
.mkey { background: rgba(255,255,255,.14); border: 1px solid rgba(255,255,255,.22); color: #fff; border-radius: 999px;
  font: 700 14px -apple-system, "PingFang TC", sans-serif; padding: 9px 14px; }
.mkey:disabled { opacity: .35; }
#mpage { color: rgba(255,255,255,.85); font: 600 13px -apple-system, sans-serif; min-width: 74px; text-align: center; }
</style>
</head>
<body>
<div class="remote">
  <div class="plate">
  <div class="top"><div class="brand">ROOMTONE<span class="model">KTV-2000</span><small data-t="點歌遙控器 · 網頁|KARAOKE REMOTE · WEB"></small></div>
    <button class="key amber" id="raise-glass" data-t="乾杯|Cheers"></button><div class="ir" id="ir"></div></div>
  <div class="stripe"></div>
  <div class="lcd">
    <div class="row"><span class="tag" id="mode"></span><span id="status"></span></div>
    <div class="now-line">
      <div class="title"><div class="lcd-label" data-t="正在唱|NOW"></div><div id="title"></div></div>
      <button class="mini" id="pp" data-c="playPause"></button>
    </div>
    <div class="bar"><i id="bar"></i></div>
    <div class="row"><span id="time"></span><span id="flags"></span></div>
    <div class="next-line"><span class="lcd-label" data-t="下一首|NEXT"></span><span class="name" id="next"></span>
      <button class="mini alt" id="skip"></button>
    </div>
  </div>
  </div>
  <div class="tabs">
    <button class="key amber on" data-tab="songs"><span class="lamp"></span><span data-t="點歌|Songs"></span></button>
    <button class="key amber" data-tab="queue"><span class="lamp"></span><span data-t="待播|Queue"></span></button>
    <button class="key" data-tab="more"><span class="lamp"></span><span data-t="播放|Playback"></span></button>
    <button class="key" data-tab="sound"><span class="lamp"></span><span data-t="音效|Sound"></span></button>
  </div>

  <section id="more" class="hide">
    <div class="playback-controls">
      <div class="grid g2">
        <button class="key green vox" id="vocals"><span class="cap" id="vcap"></span><span id="vlabel"></span></button>
        <button class="key" id="lyrics" data-c="lyrics"></button>
      </div>
    </div>
    <div class="step"><div class="name" data-t="倒退 / 快轉 10 秒|BACK / AHEAD 10 S"></div>
      <button class="key" data-c="back10">◀◀</button><div class="val" id="pos"></div><button class="key" data-c="forward10">▶▶</button></div>
    <div class="step sec"><div class="name" data-t="音調|KEY"></div>
      <button class="key" data-c="keyDown">♭ −</button><div class="val" id="key"></div><button class="key" data-c="keyUp">♯ +</button></div>
    <div class="step sec"><div class="name" data-t="歌詞大小|LYRICS SIZE"></div>
      <button class="key" data-c="lyricsSmaller">A−</button><div class="val" id="lsize"></div><button class="key" data-c="lyricsBigger">A+</button></div>
    <div class="grid g2 sec">
      <button class="key" data-c="replay" data-t="⟲ 重唱|⟲ Start over"></button>
      <button class="key blue" id="big" data-c="bigVideo"></button>
    </div>
  </section>

  <section id="songs">
    <div class="search"><input id="q" type="search" enterkeyhint="search" autocomplete="off" data-p="搜尋歌名、歌手、歌號，或貼 YouTube 連結|Search a song, artist, number, or paste a YouTube link">
      <button class="key yellow" id="yt" aria-label="search">🔍</button></div>
    <div class="list search-results" id="songlist"></div>
  </section>

  <section id="queue" class="hide"><div class="list" id="queuelist"></div></section>

  <section id="sound" class="hide">
    <div class="grid" id="levels"></div>
    <div class="step sec"><div class="name" data-t="音場|VOICE SOUND"></div>
      <button class="key" id="sDown">◀</button><div class="val" id="sname"></div><button class="key" id="sUp">▶</button></div>
    <div class="grid sec"><button class="key red" id="mute"></button></div>
  </section>
  <p class="note"><span data-t="麥克風請用 Roomtone Mic App。|For the mic, use the Roomtone Mic app."></span>
    <button class="manual-link" id="manual-open" data-t="📖 說明書|📖 Manual"></button></p>
  <div class="manual hide" id="manual" role="dialog" aria-modal="true">
    <div class="mstage"><div class="mbook" id="mbook"></div></div>
    <div class="mkeys"><button class="mkey" id="mprev"></button><span id="mpage"></span>
      <button class="mkey" id="mnext"></button><button class="mkey" id="mclose"></button></div>
  </div>
</div>
<div class="toast" id="toast"></div>
<dialog class="cheers-dialog" id="cheers-dialog" aria-labelledby="cheers-heading">
  <button class="cheers-close" id="cheers-done" aria-label="Close">×</button>
  <h2 class="cheers-heading" id="cheers-heading" data-t="乾杯|Cheers"></h2>
  <p class="cheers-copy" id="cheers-status" aria-live="polite"></p>
  <div class="beer-stage" id="beer-stage" aria-hidden="true">
    <div class="beer-glass" id="beer-glass"><div class="beer-liquid"></div></div>
  </div>
  <div class="cheers-actions">
    <button class="key yellow" id="cheers-join" data-t="舉杯|Raise glass"></button>
    <button class="key yellow" id="cheers-sip" data-t="喝一口|Take a sip" hidden></button>
  </div>
</dialog>
<script>
const K = new URLSearchParams(location.search).get("k");
let lastLists = "", S = null, zh = true, tab = "songs", view = "mine", results = null, searching = false, failure = null, toastTimer;
let editing = false, editRevision = 0, searchRevision = 0;
// Apple Music and Spotify favorites from the Mac, fetched when a shelf opens.
let favs = null, favsKey = "";
const $ = id => document.getElementById(id);
const t = pair => { const [a, b] = pair.split("|"); return zh ? a : (b ?? a); };
const time = s => Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0");
const pct = v => Math.round(v * 100);
function el(tag, cls, text) { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; }

async function api(path, body, quiet) {
  const url = path + (path.includes("?") ? "&" : "?") + "k=" + encodeURIComponent(K);
  const opts = body === undefined ? {} : { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) };
  if (!quiet) { $("ir").classList.add("on"); setTimeout(() => $("ir").classList.remove("on"), 120); }
  const r = await fetch(url, opts);
  if (!r.ok) throw new Error(await r.text());
  return r.json();
}
function toast(text, detail, hint) {
  const box = $("toast"); box.textContent = text;
  if (detail) box.appendChild(el("small", null, detail));
  box.classList.toggle("hint", !!hint);
  box.classList.add("show"); clearTimeout(toastTimer);
  toastTimer = setTimeout(() => box.classList.remove("show"), hint ? 3600 : detail ? 3200 : 1800);
  if (navigator.vibrate) navigator.vibrate(hint ? [12, 60, 12] : 12);
}
// Something that can't be done right now, and why. Nothing is sent to the Mac.
function hint(text, detail) { toast(text, detail, true); }
// What a key is for, the first few times it's pressed, then never again.
function teach(key, text, detail) {
  const name = "RemoteHint." + key, seen = +(localStorage.getItem(name) || 0);
  if (seen >= 3) return;
  localStorage.setItem(name, seen + 1); toast(text, detail);
}
async function send(cmd, text, detail) {
  if (editing) return;
  editing = true;
  editRevision++;
  render();
  try {
    S = await api("/api/command", cmd);
    if (text) toast(typeof text === "function" ? text() : text, detail);
  } catch (e) {
    toast(t("沒有連上 Mac|Can't reach the Mac"));
  } finally {
    editing = false;
    render();
  }
}
const SEEK = ["playPause", "replay", "back10", "forward10", "keyDown", "keyUp", "keyReset"];
const LYRICS = ["lyrics", "lyricsBigger", "lyricsSmaller"];
// Keys that can't work right now only say why, and nothing changes on the Mac.
function control(c) {
  if (!S) return;
  const p = S.player;
  if (!p.title) return hint(t("現在沒有在播歌|Nothing is playing"), t("先按「點歌」選一首|Press SONGS to pick one"));
  if (SEEK.includes(c) && !p.saved)
    return hint(t("YouTube 直播不能調整|Can't change a stream"), t("暫停、快轉和音調要等歌下載好|Pause, seek and key work once the song has downloaded"));
  if (LYRICS.includes(c) && !p.lyricsAvailable)
    return hint(t("這首沒有歌詞|No lyrics for this song"), t("Mac 找不到這首的歌詞，可在 Mac 的歌曲旁放同名的 .lrc 檔|The Mac found none. Put a .lrc file with the same name next to the song on the Mac"));
  const said = {
    playPause: () => S.player.playing ? t("▶ 播放|▶ Playing") : t("❚❚ 暫停|❚❚ Paused"),
    replay: () => t("重唱 ⟲|From the top ⟲"),
    back10: () => t("◀◀ 倒退 10 秒|◀◀ Back 10 s"), forward10: () => t("▶▶ 快轉 10 秒|▶▶ Ahead 10 s"),
    keyDown: () => t("降 ♭ |Key ♭ ") + keyText(), keyUp: () => t("升 ♯ |Key ♯ ") + keyText(),
    lyrics: () => S.player.lyricsShown ? t("歌詞 開|Lyrics on") : t("歌詞 關|Lyrics off"),
    lyricsBigger: () => t("歌詞大小 |Lyrics size ") + pct(S.player.lyricsSize) + "%",
    lyricsSmaller: () => t("歌詞大小 |Lyrics size ") + pct(S.player.lyricsSize) + "%",
  }[c];
  send({ control: { _0: c } }, said);
}
function keyText() { const k = S.player.semitones; return k === 0 ? t("原調|0") : (k > 0 ? "+" : "") + k; }
function addSong(video, savedID, title) {
  const command = savedID ? { addSaved: { _0: savedID } } : { add: { _0: video } };
  return send(command, () => queuePosition(video, savedID) || t("未能加入待播|Couldn’t add to the queue"), title);
}
const addNext = (v, title) => send({ addNext: { _0: v } }, t("已插播 ⇡|Plays next ⇡"), title);
const playVideo = (v, title) => send({ play: { _0: v } }, t("立即播放 ▶|Playing now ▶"), title);
const playSaved = (id, title) => send({ playSaved: { _0: id } }, t("立即播放 ▶|Playing now ▶"), title);

async function level(name, step) {
  const now = S.mixer[name], value = Math.min(1, Math.max(0, Math.round((now + step) * 20) / 20));
  if (value === now) return hint(step > 0 ? t("已經最大聲|Already at the top") : t("已經最小聲|Already at the bottom"));
  try {
    S = await api("/api/level", { control: name, value }); render();
    const label = (LEVELS.find(l => l[0] === name) || [, name])[1];
    toast((step > 0 ? "▲ " : "▼ ") + t(label) + " " + pct(S.mixer[name]) + "%", "▮".repeat(Math.round(S.mixer[name] * 10)).padEnd(10, "▯"));
  } catch (e) { toast(t("沒有連上 Mac|Can't reach the Mac")); }
}
async function sound(step) {
  const n = S.sounds.length, index = (S.mixer.sound + step + n) % n;
  try { S = await api("/api/sound", { index }); render(); toast(t("音場|Sound"), S.sounds[index]); } catch (e) {}
}

function texts() {
  document.querySelectorAll("[data-t]").forEach(e => e.textContent = t(e.dataset.t));
  document.querySelectorAll("[data-p]").forEach(e => e.placeholder = t(e.dataset.p));
  document.documentElement.lang = zh ? "zh-Hant" : "en";
  if (!$("manual").classList.contains("hide")) manualBuild();
}

function render() {
  if (!S) return;
  if (zh !== S.chinese) { zh = S.chinese; texts(); }
  const p = S.player;
  $("mode").textContent = { more: t("播放|PLAYBACK"), songs: t("點歌|SONGS"), queue: t("待播|QUEUE"), sound: t("音效|SOUND") }[tab];
  const mics = S.mics || [];
  $("status").textContent = S.mixer.muted ? t("Mac 麥克風靜音|Mac mic muted")
    : (mics.length ? t("麥克風 ×|MIC ×") + mics.length + "  " : "") + t("已連線 ▮▮▮|Linked ▮▮▮");
  $("title").textContent = p.title || t("— 請點歌 —|— Pick a song —");
  $("bar").style.width = p.saved && p.duration ? (100 * p.position / p.duration) + "%" : "0";
  $("time").textContent = p.saved ? time(p.position) + " / " + time(p.duration) + (p.playing ? "  ▶" : "  ❚❚") : (p.title ? "YouTube" : "");
  $("flags").textContent = p.saved ? [p.karaoke ? t("伴唱|KTV") : t("原唱|VOX"), p.semitones ? (p.semitones > 0 ? "+" : "") + p.semitones : ""].filter(Boolean).join(" · ") : "";
  const next = S.upcoming[0];
  $("next").textContent = next ? next.title : t("待播清單是空的|Queue empty");
  $("skip").textContent = p.title ? t("切歌|Skip") : t("播放|Play");
  $("skip").ariaLabel = next ? $("skip").textContent + " · " + next.title : $("skip").textContent;
  $("skip").hidden = !next;

  // Keys on the face
  const saved = p.saved;
  $("pp").textContent = p.playing ? t("❚❚ 暫停|❚❚ Pause") : t("▶ 播放|▶ Play");
  $("pp").disabled = !saved;
  $("pp").hidden = !saved;
  document.querySelectorAll('#more [data-c]').forEach(b => {
    const only = ["back10", "forward10", "replay", "keyDown", "keyUp"].includes(b.dataset.c);
    b.classList.toggle("dim", ((only || b.dataset.c === "playPause") && !saved) || (LYRICS.includes(b.dataset.c) && !p.lyricsAvailable) || (b.dataset.c === "bigVideo" && !p.title));
  });
  $("pos").textContent = saved ? time(p.position) : "—";
  $("key").textContent = p.semitones === 0 ? t("原調|0") : (p.semitones > 0 ? "+" : "") + p.semitones;
  const v = S.vocals;
  $("vcap").textContent = (v.state === "karaoke" ? "● " : "") + v.caption;
  $("vocals").classList.toggle("karaoke", v.state === "karaoke");
  $("vlabel").innerHTML = '<span class="' + (v.singerOn ? "" : "dim") + '">' + t("原唱|VOX") + '</span> | <span class="' + (v.singerOn ? "dim" : "") + '">' + t("伴唱|KTV") + '</span>';
  $("lyrics").textContent = t("歌詞|Lyrics") + " " + (p.lyricsShown ? t("開|ON") : t("關|OFF"));
  $("lyrics").classList.toggle("lit", p.lyricsShown);
  $("lyrics").classList.toggle("dim", !p.lyricsAvailable);
  $("lsize").textContent = pct(p.lyricsSize) + "%";
  $("big").textContent = p.bigVideo ? t("回到電視|Back to TV") : t("⛶ 全螢幕播放|⛶ Fill the screen");
  $("skip").disabled = !next || editing;

  // Lists are only redrawn when what they show changes, so a tap never lands on a line being replaced.
  const key = JSON.stringify([tab, view, $("q").value, S.library, S.upcoming, S.player.title, S.current, results, searching, failure, zh, S.favorites, favs]);
  if (key !== lastLists) {
    lastLists = key;
    if (tab === "songs") renderSongs();
    if (tab === "queue") renderQueue();
  }
  document.querySelectorAll(".add-song").forEach(b => b.disabled = editing);
  if (tab === "sound") renderSound();
}

function songRow(title, sub, buttons, number, video) {
  const row = el("div", "item");
  if (video) { const img = el("img", "thumb"); img.loading = "lazy"; img.alt = ""; img.src = "https://i.ytimg.com/vi/" + video + "/mqdefault.jpg"; row.appendChild(img); }
  else if (number) row.appendChild(el("span", "n", number));
  const tx = el("div", "t", title); if (sub) tx.appendChild(el("small", null, sub)); row.appendChild(tx);
  if (buttons.length) {
    const acts = el("div", "acts");
    buttons.forEach(([label, fn, alt]) => { const b = el("button", "mini" + (alt ? " alt" : ""), label); b.onclick = fn; acts.appendChild(b); });
    row.appendChild(acts);
  }
  return row;
}
function queuePosition(video, savedID) {
  const matches = e => e && ((video && e.video === video) || (savedID && e.savedID === savedID));
  if (matches(S.current)) return t("正在唱|Now");
  const index = S.upcoming.findIndex(matches);
  return index < 0 ? "" : (zh ? "待播第 " + (index + 1) + " 首" : "No. " + (index + 1) + " in queue");
}

function songResult(title, detail, video, savedID, number) {
  const row = songRow(title, detail, [], number, video);
  const acts = el("div", "acts");
  const position = queuePosition(video, savedID);
  if (position) {
    acts.appendChild(el("span", "queue-status", position));
  } else {
    const add = el("button", "mini add-song", t("加入待播|Add to queue"));
    add.disabled = editing;
    add.onclick = () => addSong(video, savedID, title);
    acts.appendChild(add);
  }

  const other = el("details", "actions");
  const summary = el("summary", null, "•••");
  summary.ariaLabel = t("歌曲選項|Song options") + " · " + title;
  other.appendChild(summary);
  const choices = el("div", "choices");
  if (!position) {
    const next = el("button", "mini alt", t("插播|Play next"));
    next.onclick = () => savedID
      ? send({ addSavedNext: { _0: savedID } }, t("已插播|Plays next"), title)
      : addNext(video, title);
    choices.appendChild(next);
  }
  const play = el("button", "mini alt", t("立即播放|Play now"));
  play.onclick = () => savedID ? playSaved(savedID, title) : playVideo(video, title);
  choices.appendChild(play);
  other.appendChild(choices);
  acts.appendChild(other);
  row.appendChild(acts);
  return row;
}

const FAV_NAMES = { a: "Apple Music", s: "Spotify" };
async function loadFavorites() {
  const key = JSON.stringify(S && S.favorites);
  if (favs && favsKey === key) return;
  try { favs = await api("/api/favorites", undefined, true); favsKey = key; } catch (e) { favs = favs || []; }
  renderSongs();
}
function openFavorites(source) { view = "fav-" + source; renderSongs(); loadFavorites(); window.scrollTo(0, 0); }
// A favorite finds its MV: its name goes in the search line and YouTube is searched.
function findMV(song) { $("q").value = song.q; runSearch(); window.scrollTo(0, 0); }
function favoriteRow(song) {
  return songRow(song.t, song.a + (song.s ? " · " + FAV_NAMES[song.s] : ""), [[t("找 MV 🔍|Find MV 🔍"), () => findMV(song)]]);
}
function renderFavorites(list, source) {
  const back = el("button", "mini alt", t("◀ 返回|◀ Back"));
  back.onclick = () => { view = "mine"; renderSongs(); };
  const head = el("div", "item"); head.appendChild(back); head.appendChild(el("div", "t", "▣ Mac · " + FAV_NAMES[source])); list.appendChild(head);
  if (!favs) { list.appendChild(el("div", "empty", t("載入中…|Loading…"))); return; }
  const songs = favs.filter(f => f.s === source);
  if (!songs.length) list.appendChild(el("div", "empty", t("這裡還沒有歌。|No songs here yet.")));
  else list.appendChild(el("div", "sub", t("點「找 MV」搜尋 YouTube|Tap Find MV to search YouTube") + " · " + songs.length));
  songs.forEach(f => list.appendChild(favoriteRow(f)));
}


// ---- A friend's own Spotify, signed in on this phone. The sign-in and the songs stay in this browser;
// the Mac never sees them. Spotify only sends people back to https pages, so it goes through a small
// relay page on GitHub Pages that bounces the browser back here (/spotify-return). Browsers don't offer
// their own SHA-256 to plain http pages, so the sign-in's code challenge is worked out below.
const SP = { account: "rtSpotify", signIn: "rtSpotifySignIn", songs: "rtSpotifySongs" };
const SHA_K = new Uint32Array([0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
  0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,0x0fc19dc6,
  0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,
  0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,
  0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,
  0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2]);
function sha256(data) {
  const n = ((data.length + 9 + 63) >> 6) << 6, m = new Uint8Array(n), dv = new DataView(m.buffer);
  m.set(data); m[data.length] = 0x80;
  const bits = data.length * 8; dv.setUint32(n - 4, bits >>> 0); dv.setUint32(n - 8, Math.floor(bits / 4294967296));
  const H = new Uint32Array([0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19]);
  const w = new Uint32Array(64), r = (x, k) => (x >>> k) | (x << (32 - k));
  for (let o = 0; o < n; o += 64) {
    for (let i = 0; i < 16; i++) w[i] = dv.getUint32(o + i * 4);
    for (let i = 16; i < 64; i++) w[i] = w[i-16] + (r(w[i-15],7) ^ r(w[i-15],18) ^ (w[i-15] >>> 3)) + w[i-7] + (r(w[i-2],17) ^ r(w[i-2],19) ^ (w[i-2] >>> 10));
    let [a, b, c, d, e, f, g, h] = H;
    for (let i = 0; i < 64; i++) {
      const t1 = (h + (r(e,6) ^ r(e,11) ^ r(e,25)) + ((e & f) ^ (~e & g)) + SHA_K[i] + w[i]) >>> 0;
      const t2 = ((r(a,2) ^ r(a,13) ^ r(a,22)) + ((a & b) ^ (a & c) ^ (b & c))) >>> 0;
      h = g; g = f; f = e; e = (d + t1) >>> 0; d = c; c = b; b = a; a = (t1 + t2) >>> 0;
    }
    H[0] += a; H[1] += b; H[2] += c; H[3] += d; H[4] += e; H[5] += f; H[6] += g; H[7] += h;
  }
  const out = new Uint8Array(32), ov = new DataView(out.buffer);
  H.forEach((v, i) => ov.setUint32(i * 4, v));
  return out;
}
const b64url = bytes => btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
function randomText(length) {
  const letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789", bytes = new Uint8Array(length);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, b => letters[b % letters.length]).join("");
}
function loadJSON(key) { try { return JSON.parse(localStorage.getItem(key) || "null"); } catch (e) { return null; } }
// Like FavoriteSong.searchText on the Mac: the singer and the song, without "(Remastered)" or "- Live".
function searchText(title, artist) {
  const name = title.replace(/\s*[(\[（【][^)\]）】]*[)\]）】]/g, "").split(" - ")[0].trim() || title;
  return artist ? artist + " " + name : name;
}
let mySpotify = loadJSON(SP.songs) || [], spBusy = false, spProblem = "";

function spotifySignIn() {
  const room = S && S.spotify;
  if (!room) { toast(t("Mac 還沒設定 Spotify|Spotify isn't set up on the Mac"), t("請房主在電視的「我的最愛 › Spotify」設定|The host sets it up on the TV under Favorites › Spotify")); return; }
  const verifier = randomText(64), nonce = randomText(16);
  localStorage.setItem(SP.signIn, JSON.stringify({ verifier, nonce, k: K, clientID: room.clientID, redirect: room.redirect }));
  const link = new URL("https://accounts.spotify.com/authorize");
  link.search = new URLSearchParams({
    client_id: room.clientID, response_type: "code", redirect_uri: room.redirect, code_challenge_method: "S256",
    code_challenge: b64url(sha256(new TextEncoder().encode(verifier))), scope: "user-library-read user-top-read",
    state: nonce + "~" + location.hostname + "~" + (location.port || "80"), show_dialog: "true",
  }).toString();
  location.href = link.toString();
}
async function spotifyToken(form) {
  let r;
  try { r = await fetch("https://accounts.spotify.com/api/token", { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: new URLSearchParams(form) }); }
  catch (e) { throw new Error(t("連不上 Spotify，請檢查網路。|Can't reach Spotify. Check your internet connection.")); }
  const j = await r.json().catch(() => ({}));
  if (!r.ok || !j.access_token) { const e = new Error(t("Spotify 沒有允許：|Spotify said no: ") + (j.error_description || j.error || r.status)); e.denied = true; throw e; }
  return j;
}
// Back from Spotify: the return page put the code in the address after "#spotify=".
async function finishSpotifySignIn() {
  if (!location.hash.startsWith("#spotify=")) return;
  const back = new URLSearchParams(decodeURIComponent(location.hash.slice(9)));
  history.replaceState(null, "", location.pathname + location.search);
  const saved = loadJSON(SP.signIn);
  localStorage.removeItem(SP.signIn);
  view = "my-s";
  if (!saved || (back.get("state") || "").split("~")[0] !== saved.nonce) { spProblem = t("登入連結已過期，請再登入一次。|That sign-in expired. Sign in again."); return; }
  if (!back.get("code")) { spProblem = back.get("error") === "access_denied" ? t("已取消登入。|Sign-in cancelled.") : t("Spotify 沒有允許：|Spotify said no: ") + (back.get("error") || "?"); return; }
  try {
    const j = await spotifyToken({ grant_type: "authorization_code", code: back.get("code"), redirect_uri: saved.redirect, client_id: saved.clientID, code_verifier: saved.verifier });
    localStorage.setItem(SP.account, JSON.stringify({ clientID: saved.clientID, refresh: j.refresh_token, access: j.access_token, expires: Date.now() + (j.expires_in - 60) * 1000 }));
    toast(t("已連接 Spotify ✓|Spotify connected ✓"));
    refreshMySpotify();
  } catch (e) { spProblem = e.message; }
}
async function spotifyAccess() {
  const account = loadJSON(SP.account);
  if (!account) throw new Error(t("Spotify 已登出，請重新登入。|Spotify signed out. Sign in again."));
  if (account.access && Date.now() < account.expires) return account.access;
  let j;
  try { j = await spotifyToken({ grant_type: "refresh_token", refresh_token: account.refresh, client_id: account.clientID }); }
  catch (e) { if (e.denied) localStorage.removeItem(SP.account); throw e; }
  account.access = j.access_token; account.expires = Date.now() + (j.expires_in - 60) * 1000;
  if (j.refresh_token) account.refresh = j.refresh_token;
  localStorage.setItem(SP.account, JSON.stringify(account));
  return account.access;
}
async function spotifyGet(url) {
  const token = await spotifyAccess();
  let r;
  try { r = await fetch(url, { headers: { Authorization: "Bearer " + token } }); }
  catch (e) { throw new Error(t("連不上 Spotify，請檢查網路。|Can't reach Spotify. Check your internet connection.")); }
  if (r.status === 403) throw new Error(t("Spotify 拒絕了（403）。請房主把你的 Spotify email 加進他的 App 名單（最多 5 人），可能也需要 Premium。|Spotify refused (403). Ask the host to add your Spotify email to their app's list (5 people at most); it may also need Premium."));
  if (r.status === 429) throw new Error(t("Spotify 請求太多次，稍後再試。|Too many requests to Spotify. Try again later."));
  if (!r.ok) throw new Error("Spotify " + r.status);
  return r.json();
}
async function refreshMySpotify() {
  if (spBusy) return;
  spBusy = true; spProblem = ""; renderSongs();
  try {
    const songs = [], seen = new Set();
    const add = track => {
      if (!track || !track.name || songs.length >= 500) return;
      const artist = (track.artists && track.artists[0] && track.artists[0].name) || "";
      const key = (artist + "|" + track.name).toLowerCase();
      if (!seen.has(key)) { seen.add(key); songs.push({ t: track.name, a: artist, q: searchText(track.name, artist) }); }
    };
    let next = "https://api.spotify.com/v1/me/tracks?limit=50";
    while (next && songs.length < 500) { const page = await spotifyGet(next); (page.items || []).forEach(item => add(item.track)); next = page.next; }
    try { const top = await spotifyGet("https://api.spotify.com/v1/me/top/tracks?limit=50&time_range=medium_term"); (top.items || []).forEach(add); } catch (e) {}
    mySpotify = songs;
    localStorage.setItem(SP.songs, JSON.stringify(songs));
  } catch (e) { spProblem = e.message; }
  spBusy = false; renderSongs();
}
function spotifySignOut() {
  localStorage.removeItem(SP.account); localStorage.removeItem(SP.songs);
  mySpotify = []; spProblem = ""; view = "mine"; renderSongs();
}
function renderMySpotify(list) {
  const back = el("button", "mini alt", t("◀ 返回|◀ Back"));
  back.onclick = () => { view = "mine"; renderSongs(); };
  const head = el("div", "item"); head.appendChild(back); head.appendChild(el("div", "t", t("♥ 我的 Spotify|♥ My Spotify"))); list.appendChild(head);
  if (spProblem) list.appendChild(el("div", "empty", "⚠︎ " + spProblem));
  if (!loadJSON(SP.account)) {
    list.appendChild(el("div", "empty", t("用你自己的 Spotify 登入，看你按讚的歌。房主要先把你的 Spotify email 加進他的 App 名單（最多 5 人）。|Sign in with your own Spotify to see your liked songs. The host must first add your Spotify email to their app's list (5 people at most).")));
    const row = el("div", "item"), b = el("button", "mini", t("用 Spotify 登入|Sign in with Spotify"));
    b.disabled = !(S && S.spotify); b.onclick = spotifySignIn; row.appendChild(b); list.appendChild(row);
    if (!(S && S.spotify)) list.appendChild(el("div", "empty", t("Mac 還沒設定 Spotify。|Spotify isn't set up on the Mac yet.")));
    return;
  }
  if (spBusy) list.appendChild(el("div", "empty", t("載入中…|Loading…")));
  else list.appendChild(el("div", "sub", t("點「找 MV」搜尋 YouTube|Tap Find MV to search YouTube") + " · " + mySpotify.length));
  mySpotify.forEach(song => list.appendChild(favoriteRow(song)));
  const tools = el("div", "item"), again = el("button", "mini alt", t("↻ 重新整理|↻ Refresh")), out = el("button", "mini alt", t("登出|Sign out"));
  again.onclick = refreshMySpotify; out.onclick = spotifySignOut; tools.append(again, out); list.appendChild(tools);
}

// My songs come first because they are already on the Mac.
function renderSongs() {
  if (!S) return;
  const list = $("songlist"); list.replaceChildren();
  const q = $("q").value.trim().toLowerCase();
  if (!q && view === "my-s") { renderMySpotify(list); return; }
  if (!q && view.startsWith("fav-")) { renderFavorites(list, view.slice(4)); return; }
  const mine = S.library.filter(s => !q || s.number === q || s.title.toLowerCase().includes(q));
  const seen = new Set();
  if (mine.length) list.appendChild(el("div", "sub", t("我的歌曲|MY SONGS") + " · " + mine.length));
  mine.forEach(s => {
    if (s.video) seen.add(s.video);
    const detail = s.number + " · " + (s.backing ? t("伴唱可用|karaoke ready") : t("原唱|with vocals"));
    list.appendChild(songResult(s.title, detail, s.video, s.id, s.number));
  });
  if (q && view === "yt") {
    list.appendChild(el("div", "sub", "YOUTUBE"));
    if (searching) list.appendChild(el("div", "empty", t("搜尋中…|Searching…")));
    else if (failure) list.appendChild(el("div", "empty", failure));
    else if (results && !results.length) list.appendChild(el("div", "empty", t("找不到影片，換個字試試。|No videos found.")));
    (results || []).filter(r => !seen.has(r.id)).forEach(r => {
      list.appendChild(songResult(r.title, r.channel, r.id));
    });
  } else if (q) {
    const b = el("button", "mini", t("在 YouTube 搜尋|Search YouTube"));
    b.onclick = runSearch; const row = el("div", "item"); row.appendChild(b); list.appendChild(row);
  }
  // Typed text also finds your own Spotify songs and the Mac's favorites.
  if (q) {
    const mine = mySpotify.filter(f => f.t.toLowerCase().includes(q) || f.a.toLowerCase().includes(q)).slice(0, 8);
    if (mine.length) list.appendChild(el("div", "sub", t("我的 SPOTIFY|MY SPOTIFY") + " · " + mine.length));
    mine.forEach(f => list.appendChild(favoriteRow(f)));
  }
  if (q && favs) {
    const hits = favs.filter(f => f.t.toLowerCase().includes(q) || f.a.toLowerCase().includes(q)).slice(0, 8);
    if (hits.length) list.appendChild(el("div", "sub", t("我的最愛|FAVORITES") + " · " + hits.length));
    hits.forEach(f => list.appendChild(favoriteRow(f)));
  }
  if (!q) {
    const counts = S.favorites || {};
    const shelves = ["a", "s"].filter(source => counts[source] > 0);
    const signedIn = !!loadJSON(SP.account);
    if (shelves.length || S.spotify || signedIn) {
      list.appendChild(el("div", "sub", t("我的最愛|FAVORITES")));
      if (S.spotify || signedIn) {
        const row = songRow(t("♥ 我的 Spotify|♥ My Spotify"), signedIn ? mySpotify.length + t(" 首|  songs") : t("用自己的帳號登入|Sign in with your own account"),
                            [[signedIn ? t("打開 ▸|Open ▸") : t("登入 ▸|Sign in ▸"), () => { view = "my-s"; renderSongs(); window.scrollTo(0, 0); }]]);
        row.onclick = e => { if (e.target.tagName !== "BUTTON") { view = "my-s"; renderSongs(); } };
        list.appendChild(row);
      }
      shelves.forEach(source => {
        const row = songRow("▣ Mac · " + FAV_NAMES[source], counts[source] + t(" 首|  songs"), [[t("打開 ▸|Open ▸"), () => openFavorites(source)]]);
        row.onclick = e => { if (e.target.tagName !== "BUTTON") openFavorites(source); };
        list.appendChild(row);
      });
      if (!favs) loadFavorites();
    } else if (!S.library.length) {
      list.appendChild(el("div", "empty", t("在上面輸入歌名，再按搜尋。|Type a song above, then tap Search.")));
    }
  }
}
async function runSearch() {
  const q = $("q").value.trim(); if (!q) return;
  const revision = ++searchRevision;
  view = "yt"; searching = true; failure = null; results = null; renderSongs();
  for (let i = 0; i < 30 && revision === searchRevision; i++) {
    try {
      const r = await api("/api/search?q=" + encodeURIComponent(q));
      if (revision !== searchRevision) return;
      results = r.results; failure = r.failure || null; searching = r.searching;
      if (!r.searching) break;
    } catch (e) { failure = t("沒有連上 Mac|Can't reach the Mac"); searching = false; break; }
    await new Promise(res => setTimeout(res, 600));
  }
  if (revision === searchRevision) { searching = false; renderSongs(); }
}
function renderQueue() {
  const list = $("queuelist"); list.replaceChildren();
  if (S.player.title) list.appendChild(songRow(S.player.title, t("▶ 正在唱|▶ Now singing"), [], null, S.current && S.current.video));
  if (!S.upcoming.length) list.appendChild(el("div", "empty", t("待播清單是空的。到「點歌」加歌。|The queue is empty. Add songs in Songs.")));
  S.upcoming.forEach((e, i) => {
    const video = e.video;
    const btns = i === 0 ? [[S.player.title ? t("切到這首|Skip to it") : t("開始|Play"), () => send({ next: { _0: e.id } }, t("切歌 ▶▶|Skip ▶▶"), e.title)]]
                         : [[t("插播 ⇡|Next ⇡"), () => send({ moveToFront: { _0: e.id } }, t("已插播 ⇡|Moved up ⇡"), e.title)]];
    btns.push([t("刪除|Remove"), () => send({ remove: { _0: e.id } }, t("已刪除|Removed"), e.title), true]);
    list.appendChild(songRow(e.title, t("第 |No. ") + (i + 1) + t(" 首|"), btns, String(i + 1), video));
  });
}
const LEVELS = [["music", "音樂|MUSIC"], ["mic", "麥克風|MIC"], ["echo", "迴音|ECHO"], ["reverb", "殘響|REVERB"], ["effect", "效果強度|EFFECT"]];
function renderSound() {
  const box = $("levels");
  if (!box.children.length) LEVELS.forEach(([name, label]) => {
    const row = el("div", "step"); row.appendChild(el("div", "name", t(label)));
    const down = el("button", "key", "−"), val = el("div", "val"), up = el("button", "key", "+");
    val.id = "lv-" + name; down.onclick = () => level(name, -0.05); up.onclick = () => level(name, 0.05);
    row.append(down, val, up); box.appendChild(row);
  });
  LEVELS.forEach(([name, label]) => { $("lv-" + name).textContent = "▮".repeat(Math.round(S.mixer[name] * 10)).padEnd(10, "▯") + " " + pct(S.mixer[name]); });
  $("sname").textContent = S.sounds[S.mixer.sound];
  $("mute").textContent = S.mixer.muted ? t("解除 Mac 麥克風靜音|Unmute Mac mic") : t("Mac 麥克風靜音|Mute Mac mic");
}

document.querySelectorAll("[data-tab]").forEach(b => b.onclick = () => {
  tab = b.dataset.tab;
  document.querySelectorAll("[data-tab]").forEach(x => x.classList.toggle("on", x === b));
  ["more", "songs", "queue", "sound"].forEach(id => $(id).classList.toggle("hide", id !== tab));
  render();
  ({ songs: () => teach("search", t("點歌|SONGS"), t("輸入歌名、歌手或歌號，選一首就能點播或插播|Type a song, artist or number, then pick one to queue or sing now")),
     queue: () => teach("upNext", t("待播|QUEUE"), t("排隊中的歌。選一首可以插播或刪除|Songs waiting their turn. Pick one to move it up or remove it")),
     more: () => teach("player", t("播放|PLAYBACK"), t("暫停、快轉、音調和歌詞大小|Pause, skip ahead, key and lyric size")),
     sound: () => teach("sound", t("音效|SOUND"), t("用 − 和 + 調音樂、麥克風和回音大小|Use − and + to set music, mic and echo")) }[tab] || (() => {}))();
});
document.querySelectorAll("[data-c]").forEach(b => b.onclick = () => control(b.dataset.c));
$("vocals").onclick = () => {
  if (!S) return;
  const v = S.vocals;
  if (v.state === "vocals" || v.state === "karaoke") {
    // Both versions are there: switch. The Mac also says it on the TV.
    send({ control: { _0: "vocals" } }, v.pressTitle, v.pressDetail);
  } else {
    hint(v.pressTitle, v.pressDetail);
  }
};
$("skip").onclick = () => { const n = S?.upcoming[0]; if (n) send({ next: { _0: n.id } }, t("切歌 ▶▶|Skip ▶▶"), n.title); };
$("yt").onclick = runSearch;
$("q").addEventListener("input", () => { searchRevision++; view = "mine"; results = null; searching = false; failure = null; renderSongs(); });
$("q").addEventListener("keydown", e => { if (e.key === "Enter") { e.preventDefault(); $("q").blur(); runSearch(); } });
$("sDown").onclick = () => sound(-1); $("sUp").onclick = () => sound(1);
$("mute").onclick = async () => { try { S = await api("/api/level", { control: "muteOutput", value: S.mixer.muted ? 0 : 1 }); render(); } catch (e) {} };

// Browsers on the same device use one guest ID across tabs. The native mic has a room session ID.
function browserGuestID() {
  const key = "roomtone.cheers.guest";
  try {
    const stored = localStorage.getItem(key);
    if (stored) return stored;
  } catch {}
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  bytes[6] = (bytes[6] & 15) | 64;
  bytes[8] = (bytes[8] & 63) | 128;
  const hex = [...bytes].map(b => b.toString(16).padStart(2, "0")).join("");
  const id = [hex.slice(0, 8), hex.slice(8, 12), hex.slice(12, 16), hex.slice(16, 20), hex.slice(20)].join("-");
  try { localStorage.setItem(key, id); } catch {}
  return id;
}
let guestID, cheersRun = 0, drinkLevel = 1;
const people = count => zh ? count + " 人" : count === 1 ? "1 guest" : count + " guests";
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));

function resetGlass() {
  drinkLevel = 1;
  $("beer-glass").classList.remove("empty");
  $("beer-glass").style.setProperty("--beer", ".79");
  $("beer-glass").style.setProperty("--lean", "0deg");
  $("beer-stage").classList.remove("raising", "impact");
  $("cheers-sip").hidden = true;
  $("cheers-sip").textContent = t("喝一口|Take a sip");
  $("cheers-join").hidden = false;
  $("cheers-join").disabled = false;
  $("cheers-status").textContent = t("準備好就舉杯。大家的杯子會在電視上相碰。|Raise your glass when you’re ready. Everyone who joins appears on the TV.");
}
$("raise-glass").onclick = () => {
  resetGlass();
  $("cheers-dialog").showModal();
};
$("cheers-done").onclick = () => $("cheers-dialog").close();
$("cheers-dialog").addEventListener("close", () => { cheersRun++; });
$("cheers-join").onclick = async () => {
  const run = ++cheersRun;
  $("cheers-join").disabled = true;
  $("cheers-status").textContent = t("正在舉杯…|Raising your glass…");
  try {
    guestID ||= browserGuestID();
    let round = await api("/api/cheers", { id: guestID });
    while (run === cheersRun && round.phase === "gathering") {
      $("cheers-status").textContent = t("舉杯中 · |Glasses up · ") + people(round.count);
      await wait(160);
      if (run !== cheersRun) return;
      round = await api("/api/cheers?round=" + encodeURIComponent(round.id), undefined, true);
    }
    if (run !== cheersRun) return;
    $("cheers-join").hidden = true;
    $("cheers-status").textContent = t("準備乾杯 · |Ready · ") + people(round.count);
    // The keyframe impact is about 0.57 seconds after the browser animation starts.
    await wait(Math.max(0, (round.startsIn + .72 - .57) * 1000));
    if (run !== cheersRun) return;
    $("beer-stage").classList.add("raising");
    await wait(570);
    if (run !== cheersRun) return;
    $("beer-stage").classList.add("impact");
    $("cheers-status").textContent = t("乾杯！ · |Cheers! · ") + people(round.count);
    if (navigator.vibrate) navigator.vibrate([18, 22, 10]);
    await wait(500);
    if (run === cheersRun) $("cheers-sip").hidden = false;
  } catch (error) {
    if (run !== cheersRun) return;
    $("cheers-join").hidden = false;
    $("cheers-join").disabled = false;
    $("cheers-status").textContent = t("沒有連上 Mac，請再試一次。|Couldn’t reach the Mac. Try again.");
  }
};
$("cheers-sip").onclick = async () => {
  if (drinkLevel <= 0) { resetGlass(); return; }
  const run = cheersRun;
  $("beer-stage").classList.remove("raising");
  $("cheers-sip").disabled = true;
  $("beer-glass").style.setProperty("--lean", "-21deg");
  drinkLevel = Math.max(0, drinkLevel - .26);
  $("beer-glass").style.setProperty("--beer", String(drinkLevel * .79));
  await wait(280);
  $("cheers-sip").disabled = false;
  if (run !== cheersRun) return;
  $("beer-glass").style.setProperty("--lean", "0deg");
  if (drinkLevel <= 0) {
    $("beer-glass").classList.add("empty");
    $("cheers-sip").textContent = t("再來一杯|Another glass");
    $("cheers-status").textContent = t("喝完了！|Glass empty!");
  }
};

async function poll() {
  if (!editing) {
    const revision = editRevision;
    try {
      const state = await api("/api/state", undefined, true);
      if (!editing && revision === editRevision) { S = state; render(); }
    } catch (e) { $("status").textContent = t("沒有連上 Mac|Can't reach the Mac"); }
  }
  setTimeout(poll, 1000);
}
// The manual: a cover, then one leaf per page. Turned leaves swing over to the left.
const MANUAL = [
  { icon: "📱", title: "這是網頁遙控器|This is the web remote", lines: [
    "用手機相機掃電視旁或桌上的 QR Code，就會打開這一頁。|Scan the QR code by the TV or on the table with your Camera and this page opens.",
    "可以點歌、排待播、切歌、調音效、乾杯。|Pick songs, line them up, skip, change the sound, and cheers.",
  ], note: "不用裝 App，也不用登入。|No app and no sign-in needed." },
  { step: 1, icon: "🎤", title: "想唱歌？裝 App|Want to sing? Get the app", lines: [
    "網頁不能當麥克風：瀏覽器的聲音延遲太高。|The web page can’t be a mic: a browser adds too much delay.",
    "請在 iPhone 或 iPad 裝 Roomtone Mic（iOS 18 以上）。朋友的手機可以接上主人的 Mac 安裝。|Install Roomtone Mic on an iPhone or iPad (iOS 18 or later). A friend’s phone can be installed from the host’s Mac.",
  ] },
  { step: 2, icon: "📶", title: "同一個 Wi‑Fi|Same Wi‑Fi", lines: [
    "手機和 Mac 連同一個 Wi‑Fi，不要用訪客網路或熱點。|Phone and Mac on the same Wi‑Fi. Avoid guest networks and hotspots.",
    "有開 VPN 的話先關掉。|Turn off any VPN.",
  ] },
  { step: 3, icon: "🔳", title: "用 App 掃 QR Code|Scan with the app", lines: [
    "第一次打開 App 會直接開相機，對準 QR Code。|The app opens straight to the camera the first time. Point it at the QR code.",
    "手機震一下、寫「你是麥克風 1」，就連好了。|A buzz and “You’re mic 1” means you’re in.",
  ], note: "會問「區域網路」和「麥克風」權限，都要允許。|Allow Local Network and Microphone when asked." },
  { step: 4, icon: "🎶", title: "一起唱|Sing together", lines: [
    "按紅色「麥克風」鍵，對著手機底部唱。|Tap the red MIC key and sing into the bottom of the phone.",
    "最多 4 支麥克風一起唱，各有號碼。沒在唱的會自動壓低。|Up to 4 mics at once, each numbered. Quiet ones are turned down.",
    "鎖定手機後回來，會自動連回、拿回原本號碼。|Lock the phone and come back: it rejoins with the same number.",
  ] },
  { step: 5, icon: "⚠️", title: "連不上的時候|When it won’t connect", lines: [
    "這頁打不開：確認同一個 Wi‑Fi，再掃一次 QR Code。|This page won’t load: check the Wi‑Fi and scan the QR again.",
    "App 一直「正在連線」：設定 › Roomtone Mic › 打開「區域網路」。|App stuck on Connecting: Settings › Roomtone Mic › Local Network on.",
    "麥克風已滿：在 Mac 的「配對與混音」中斷一支。|All mics in use: drop one from Pairing & Mix on the Mac.",
  ], note: "祝唱得開心！|Have a great night!" },
];
let mpage = 0;
function manualBuild() {
  const book = $("mbook"); book.textContent = "";
  const leaves = [];
  const cover = el("div", "leaf"), front = el("div", "face cover");
  front.append(el("div", "brand2", "ROOMTONE"), el("div", "model2", "KTV-2000"), el("div", "rule"), el("div", "icon", "🎤"),
    el("div", "t1", t("使用說明書|Owner’s Manual")), el("div", "t2", t("怎麼連上麥克風|How to connect a mic")),
    el("div", "t3", t("▶ 點一下打開|▶ Tap to open")));
  front.onclick = () => manualGo(1);
  cover.append(front, el("div", "face back"));
  leaves.push(cover);
  MANUAL.forEach((p, i) => {
    const leaf = el("div", "leaf"), face = el("div", "face");
    const head = el("div", "mhead"); head.append(el("span", null, "ROOMTONE KTV-2000"), el("span", null, t("使用說明書|MANUAL")));
    const title = el("div", "mtitle");
    if (p.step) title.append(el("span", "mstep", String(p.step)));
    title.append(el("span", null, t(p.title)));
    const ul = el("ul"); p.lines.forEach(l => ul.append(el("li", null, t(l))));
    face.append(head, title, el("div", "micon", p.icon), ul);
    if (p.note) face.append(el("div", "mnote", t(p.note)));
    face.append(el("div", "mnum", "— " + (i + 1) + " —"));
    leaf.append(face, el("div", "face back"));
    leaves.push(leaf);
  });
  leaves.forEach((leaf, i) => book.append(leaf));
  manualLayout();
}
function manualLayout() {
  const leaves = [...$("mbook").children], n = leaves.length;
  leaves.forEach((leaf, i) => {
    const turned = i < mpage && i < n - 1;
    leaf.classList.toggle("turned", turned);
    leaf.style.zIndex = turned ? i : n - i;
  });
  $("mprev").textContent = t("‹ 上一頁|‹ Back"); $("mclose").textContent = t("✕ 闔上|✕ Close");
  $("mnext").textContent = mpage === 0 ? t("打開 ›|Open ›") : t("下一頁 ›|Next ›");
  $("mprev").disabled = mpage === 0; $("mnext").disabled = mpage >= n - 1;
  $("mpage").textContent = mpage === 0 ? t("封面|Cover") : t("第 " + mpage + " / " + (n - 1) + " 頁|Page " + mpage + " of " + (n - 1));
}
function manualGo(page) {
  const n = $("mbook").children.length;
  mpage = Math.max(0, Math.min(n - 1, page)); manualLayout();
}
function manualOpen() { mpage = 0; manualBuild(); $("manual").classList.remove("hide"); }
function manualClose() { $("manual").classList.add("hide"); }
$("manual-open").onclick = manualOpen;
$("mclose").onclick = manualClose;
$("mprev").onclick = () => manualGo(mpage - 1);
$("mnext").onclick = () => manualGo(mpage + 1);
$("manual").onclick = e => { if (e.target === $("manual")) manualClose(); };
$("mbook").addEventListener("click", e => {
  if (mpage === 0 || e.target.closest(".cover")) return;
  const r = $("mbook").getBoundingClientRect();
  manualGo(mpage + (e.clientX - r.left < r.width / 3 ? -1 : 1));
});
let mtouch = null;
$("mbook").addEventListener("touchstart", e => { mtouch = e.touches[0].clientX; }, { passive: true });
$("mbook").addEventListener("touchend", e => {
  if (mtouch == null) return;
  const dx = e.changedTouches[0].clientX - mtouch; mtouch = null;
  if (Math.abs(dx) > 40) { e.preventDefault(); manualGo(mpage + (dx < 0 ? 1 : -1)); }
});
document.addEventListener("keydown", e => {
  if ($("manual").classList.contains("hide")) return;
  if (e.key === "ArrowRight") manualGo(mpage + 1);
  if (e.key === "ArrowLeft") manualGo(mpage - 1);
  if (e.key === "Escape") manualClose();
});
texts(); poll(); finishSpotifySignIn();
</script>
</body>
</html>
"""#
}
