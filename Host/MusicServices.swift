import AppKit
import Combine
import Foundation
import Network

/// Songs you like in Apple Music and Spotify, for the song book. Picking one searches YouTube for its MV.
/// Both lists are kept between launches, so they show at once and refresh quietly.
@MainActor
final class MusicFavorites: ObservableObject {
    static let shared = MusicFavorites()

    enum Status: Equatable {
        case off, loading, ready, failed(String)
    }

    @Published private(set) var apple: [FavoriteSong] = []
    @Published private(set) var spotify: [FavoriteSong] = []
    @Published private(set) var appleStatus = Status.off
    @Published private(set) var spotifyStatus = Status.off
    /// Whether Spotify is signed in on this Mac.
    @Published private(set) var spotifyLinked = false
    /// The Client ID of the user's own Spotify app, from developer.spotify.com.
    @Published var spotifyClientID: String {
        didSet { UserDefaults.standard.set(spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.clientID) }
    }

    /// What the phone's song book gets.
    var forPhone: [FavoriteSong] {
        Array(apple.prefix(FavoritesPage.limitPerSource)) + Array(spotify.prefix(FavoritesPage.limitPerSource))
    }

    var appleConnected: Bool { UserDefaults.standard.bool(forKey: Keys.appleOn) }
    private var clientID: String { spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines) }

    private enum Keys {
        static let appleOn = "AppleMusicFavoritesOn"
        static let appleSongs = "AppleMusicFavorites"
        static let spotifySongs = "SpotifyFavorites"
        static let clientID = "SpotifyClientID"
    }

    private let spotifyAuth = SpotifyAuth()
    private var watcher: AnyCancellable?

    /// Calls `send` with both lists, Apple Music first, and the Spotify Client ID, now and whenever they change.
    func watch(_ send: @escaping ([FavoriteSong], String?) -> Void) {
        watcher = $apple.combineLatest($spotify, $spotifyClientID).sink { apple, spotify, clientID in
            let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
            send(apple + spotify, id.isEmpty ? nil : id)
        }
    }

    private init() {
        spotifyClientID = UserDefaults.standard.string(forKey: Keys.clientID) ?? ""
        apple = Self.load(Keys.appleSongs)
        spotify = Self.load(Keys.spotifySongs)
        spotifyLinked = SpotifyAuth.refreshToken(clientID: spotifyClientID) != nil
        if appleConnected { appleStatus = .ready }
        if spotifyLinked { spotifyStatus = .ready }
        // Refresh quietly. Apple Music only if the Music app is already open, so Roomtone doesn't open it.
        if appleConnected, AppleMusicLibrary.musicIsRunning { refreshApple() }
        if spotifyLinked { refreshSpotify() }
    }

    // MARK: Apple Music

    /// Asks the Music app for your favorites. The first time, macOS asks whether Roomtone may control Music.
    func refreshApple() {
        guard appleStatus != .loading else { return }
        appleStatus = .loading
        Task {
            let outcome = await AppleMusicLibrary.favorites()
            switch outcome {
            case .success(let songs):
                apple = songs
                Self.save(songs, Keys.appleSongs)
                UserDefaults.standard.set(true, forKey: Keys.appleOn)
                appleStatus = .ready
            case .failure(let message):
                appleStatus = .failed(message)
            }
        }
    }

    func disconnectApple() {
        UserDefaults.standard.set(false, forKey: Keys.appleOn)
        UserDefaults.standard.removeObject(forKey: Keys.appleSongs)
        apple = []
        appleStatus = .off
    }

    // MARK: Spotify

    /// Opens Spotify's sign-in page in the browser. Spotify sends the browser back to Roomtone when you agree.
    func connectSpotify() {
        guard !clientID.isEmpty else {
            spotifyStatus = .failed(tr("先貼上你的 Spotify Client ID。", "Paste your Spotify Client ID first."))
            return
        }
        spotifyStatus = .loading
        let clientID = clientID
        Task {
            do {
                try await spotifyAuth.signIn(clientID: clientID)
                spotifyLinked = true
                refreshSpotify(force: true)
            } catch {
                spotifyStatus = .failed(SpotifyAuth.message(error))
            }
        }
    }

    func refreshSpotify(force: Bool = false) {
        guard force || spotifyStatus != .loading else { return }
        spotifyStatus = .loading
        let clientID = clientID
        Task {
            do {
                let songs = try await spotifyAuth.likedSongs(clientID: clientID)
                spotify = songs
                Self.save(songs, Keys.spotifySongs)
                spotifyStatus = .ready
            } catch {
                if case SpotifyClient.Failure.signedOut = error { spotifyLinked = false }
                spotifyStatus = .failed(SpotifyAuth.message(error))
            }
        }
    }

    func disconnectSpotify() {
        spotifyAuth.signOut(clientID: clientID)
        UserDefaults.standard.removeObject(forKey: Keys.spotifySongs)
        spotify = []
        spotifyLinked = false
        spotifyStatus = .off
    }

    // MARK: Saving

    private static func load(_ key: String) -> [FavoriteSong] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([FavoriteSong].self, from: data)) ?? []
    }

    private static func save(_ songs: [FavoriteSong], _ key: String) {
        if let data = try? JSONEncoder().encode(songs) { UserDefaults.standard.set(data, forKey: key) }
    }
}

// MARK: - Apple Music

/// Reads favorites from the Music app on this Mac with AppleScript. It sees songs you favorited on any
/// device when Sync Library is on. No Apple developer account is needed.
enum AppleMusicLibrary {
    enum Outcome {
        case success([FavoriteSong])
        case failure(String)
    }

    private static let bundleID = "com.apple.Music"
    private static let queue = DispatchQueue(label: "Roomtone.AppleMusic")

    static var musicIsRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    static func favorites() async -> Outcome {
        if !musicIsRunning { await openMusicHidden() }
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: read()) }
        }
    }

    /// Opens Music in the background, so asking it for songs doesn't bring its window up.
    private static func openMusicHidden() async {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        for _ in 0..<20 where !musicIsRunning { try? await Task.sleep(for: .milliseconds(250)) }
    }

    /// Favorited songs, most played first. With only a few favorites, the most played songs fill in.
    /// It runs `osascript`, which is many times faster here than NSAppleScript off the main thread.
    private static func read() -> Outcome {
        let source = """
        on joinRows(names, artists, plays)
            set out to {}
            repeat with i from 1 to count names
                set end of out to (item i of names) & tab & (item i of artists) & tab & ((item i of plays) as text)
            end repeat
            set AppleScript's text item delimiters to linefeed
            set s to out as text
            set AppleScript's text item delimiters to ""
            return s
        end joinRows
        tell application "Music"
            set favNames to {}
            set favArtists to {}
            set favCounts to {}
            try
                set favNames to name of (every track of library playlist 1 whose favorited is true)
                set favArtists to artist of (every track of library playlist 1 whose favorited is true)
                set favCounts to played count of (every track of library playlist 1 whose favorited is true)
            end try
            set playNames to {}
            set playArtists to {}
            set playCounts to {}
            if (count favNames) < 30 then
                try
                    set playNames to name of (every track of library playlist 1 whose played count > 2)
                    set playArtists to artist of (every track of library playlist 1 whose played count > 2)
                    set playCounts to played count of (every track of library playlist 1 whose played count > 2)
                end try
            end if
        end tell
        return my joinRows(favNames, favArtists, favCounts) & linefeed & "--" & linefeed & my joinRows(playNames, playArtists, playCounts)
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        do { try process.run() } catch { return .failure(tr("無法讀取「音樂」。", "Couldn't read Music.")) }
        input.fileHandleForWriting.write(Data(source.utf8))
        try? input.fileHandleForWriting.close()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let problem = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            if problem.contains("-1743") {
                return .failure(tr("請到「系統設定 › 隱私權與安全性 › 自動化」，允許 Roomtone 控制「音樂」。",
                                   "Allow Roomtone to control Music in System Settings › Privacy & Security › Automation."))
            }
            if problem.contains("-600") || problem.contains("-609") {
                return .failure(tr("「音樂」沒有開啟，請再試一次。", "Music isn't open. Try again."))
            }
            let reason = problem.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(tr("讀取「音樂」失敗：\(reason)", "Couldn't read Music: \(reason)"))
        }
        let halves = text.components(separatedBy: "\n--\n")
        func songs(_ part: String) -> [(FavoriteSong, Int)] {
            part.split(separator: "\n").compactMap { line in
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard fields.count >= 3, !fields[0].isEmpty else { return nil }
                return (FavoriteSong(title: fields[0], artist: fields[1], source: .appleMusic),
                        Int(fields[2].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
            }
        }
        let favorites = songs(halves.first ?? "").sorted { $0.1 > $1.1 }.map(\.0)
        var all: [FavoriteSong] = []
        var seen = Set<String>()
        for song in favorites where seen.insert(song.id).inserted { all.append(song) }
        if all.count < 30, halves.count > 1 {
            let played = songs(halves[1]).sorted { $0.1 > $1.1 }.map(\.0)
            for song in played where all.count < 60 && seen.insert(song.id).inserted { all.append(song) }
        }
        if all.isEmpty {
            return .failure(tr("「音樂」裡還沒有喜好的歌曲。在歌曲上按 ☆ 加入喜好。", "No favorites in Music yet. Tap ☆ on a song to favorite it."))
        }
        return .success(Array(all.prefix(500)))
    }
}

// MARK: - Spotify

/// Spotify sign-in on the Mac: the browser comes back to a tiny server on 127.0.0.1.
/// The Web API calls live in `SpotifyClient`, shared with the phone.
final class SpotifyAuth: SpotifyClient {
    static let redirectURI = "http://127.0.0.1:43827/callback"
    /// Where Spotify sends a friend back to the phone app after they sign in there.
    static let phoneRedirectURI = "roomtone://spotify-callback"
    /// Where Spotify sends a friend who signs in on the web remote: a relay page that bounces them back to it.
    static let webRedirectURI = "https://jimmyyychen.github.io/roomtone-relay/"
    private static let port: NWEndpoint.Port = 43827
    private var listener: NWListener?

    func signIn(clientID: String) async throws {
        let attempt = Self.attempt(clientID: clientID, redirectURI: Self.redirectURI)
        let code = try await waitForCode(attempt) { NSWorkspace.shared.open(attempt.url) }
        try await finishSignIn(code: code, attempt: attempt, clientID: clientID)
    }

    /// Listens on 127.0.0.1 for Spotify's redirect, for up to five minutes.
    private func waitForCode(_ attempt: Attempt, open: @escaping () -> Void) async throws -> String {
        listener?.cancel()
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters, on: Self.port) else { throw Failure.portBusy }
        self.listener = listener
        defer { listener.cancel(); if self.listener === listener { self.listener = nil } }

        return try await withCheckedThrowingContinuation { continuation in
            var finished = false
            let finish: (Result<String, Error>) -> Void = { result in
                guard !finished else { return }
                finished = true
                listener.cancel()
                continuation.resume(with: result)
            }
            listener.stateUpdateHandler = { update in
                switch update {
                case .ready: open()
                case .failed: finish(.failure(Failure.portBusy))
                case .cancelled: finish(.failure(Failure.cancelled))
                default: break
                }
            }
            listener.newConnectionHandler = { connection in
                connection.start(queue: .main)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                    let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    guard path.hasPrefix("/callback"), let url = URL(string: "http://127.0.0.1" + path) else {
                        Self.reply(connection, status: "404 Not Found", text: "")
                        return
                    }
                    do {
                        let code = try Self.code(from: url, for: attempt)
                        Self.reply(connection, status: "200 OK", text: tr("已連接 Spotify ✓ 可以關掉這頁，回到 Roomtone。", "Spotify is connected ✓ You can close this page and go back to Roomtone."))
                        finish(.success(code))
                    } catch Failure.denied("state") {
                        Self.reply(connection, status: "400 Bad Request", text: tr("登入連結已過期，請回到 Roomtone 再連接一次。", "This sign-in link expired. Go back to Roomtone and connect again."))
                    } catch {
                        Self.reply(connection, status: "200 OK", text: tr("沒有連接 Spotify。", "Spotify wasn't connected."))
                        finish(.failure(error))
                    }
                }
            }
            listener.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 300) { finish(.failure(Failure.timedOut)) }
        }
    }

    private static func reply(_ connection: NWConnection, status: String, text: String) {
        let html = """
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <title>Roomtone</title><body style="font:20px -apple-system,sans-serif;background:#141a33;color:#f4e7b0;\
        display:flex;align-items:center;justify-content:center;height:90vh;text-align:center">\(text)</body>
        """
        let body = Data(html.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}
