import AuthenticationServices
import MediaPlayer
import UIKit

/// A friend's own Apple Music and Spotify songs, on their own phone. Nothing is sent to the Mac:
/// picking a song searches YouTube on the phone and adds the video to the room's queue, like any search.
@MainActor
final class PhoneMusic: NSObject, ObservableObject {
    static let shared = PhoneMusic()

    enum Status: Equatable {
        case off, loading, ready, failed(String)
    }

    @Published private(set) var apple: [FavoriteSong] = []
    @Published private(set) var spotify: [FavoriteSong] = []
    @Published private(set) var appleStatus = Status.off
    @Published private(set) var spotifyStatus = Status.off
    @Published private(set) var spotifyLinked = false
    /// The room's Spotify app, from the Mac. Spotify only lets accounts on that app's list sign in.
    @Published private(set) var spotifyClientID: String?

    static let redirectURI = "roomtone://spotify-callback"

    private enum Keys {
        static let appleOn = "PhoneAppleMusicOn"
        static let appleSongs = "PhoneAppleMusicSongs"
        static let spotifySongs = "PhoneSpotifySongs"
        static let clientID = "PhoneSpotifyClientID"
    }

    private let client = SpotifyClient()
    private var signInSession: ASWebAuthenticationSession?

    private override init() {
        super.init()
        spotifyClientID = UserDefaults.standard.string(forKey: Keys.clientID)
        apple = Self.load(Keys.appleSongs)
        spotify = Self.load(Keys.spotifySongs)
        spotifyLinked = spotifyClientID.map { SpotifyClient.refreshToken(clientID: $0) != nil } ?? false
        if UserDefaults.standard.bool(forKey: Keys.appleOn) {
            appleStatus = .ready
            if MPMediaLibrary.authorizationStatus() == .authorized { refreshApple() }
        }
        if spotifyLinked {
            spotifyStatus = .ready
            refreshSpotify()
        }
    }

    var appleConnected: Bool { UserDefaults.standard.bool(forKey: Keys.appleOn) && appleStatus != .off }

    func setSpotifyClientID(_ id: String?) {
        guard let id, !id.isEmpty, id != spotifyClientID else { return }
        spotifyClientID = id
        UserDefaults.standard.set(id, forKey: Keys.clientID)
        spotifyLinked = SpotifyClient.refreshToken(clientID: id) != nil
    }

    // MARK: Apple Music

    /// Reads this iPhone's music library: the Favorite Songs playlist and the most played songs.
    /// With Sync Library on, that includes Apple Music songs added to the library.
    func refreshApple() {
        guard appleStatus != .loading else { return }
        appleStatus = .loading
        MPMediaLibrary.requestAuthorization { status in
            Task { @MainActor in
                guard status == .authorized else {
                    self.appleStatus = .failed(tr("請到「設定 › Roomtone Mic」允許取用「媒體與 Apple Music」。",
                                                  "Allow Media & Apple Music in Settings › Roomtone Mic."))
                    return
                }
                let songs = await Task.detached(priority: .userInitiated) { Self.readLibrary() }.value
                if songs.isEmpty {
                    self.appleStatus = .failed(tr("這支 iPhone 的資料庫裡沒有歌。在「音樂」打開「同步資料庫」，或把歌加入資料庫。",
                                                  "This iPhone's library has no songs. Turn on Sync Library in Music, or add songs to your library."))
                    return
                }
                self.apple = songs
                Self.save(songs, Keys.appleSongs)
                UserDefaults.standard.set(true, forKey: Keys.appleOn)
                self.appleStatus = .ready
            }
        }
    }

    func disconnectApple() {
        UserDefaults.standard.set(false, forKey: Keys.appleOn)
        UserDefaults.standard.removeObject(forKey: Keys.appleSongs)
        apple = []
        appleStatus = .off
    }

    /// Favorite Songs first (by how often they're played), then the most played songs.
    nonisolated private static func readLibrary() -> [FavoriteSong] {
        let names: Set<String> = ["favorite songs", "favourite songs", "喜好項目", "喜愛的歌曲", "最愛的歌曲", "喜爱的歌曲",
                                  "收藏的歌曲", "お気に入りの曲", "즐겨찾는 노래"]
        let playlists = MPMediaQuery.playlists().collections as? [MPMediaPlaylist] ?? []
        let favorites = playlists.first { names.contains(($0.name ?? "").lowercased()) }?.items ?? []
        let played = (MPMediaQuery.songs().items ?? []).filter { $0.playCount > 0 }
        var songs: [FavoriteSong] = []
        var seen = Set<String>()
        for item in favorites.sorted(by: { $0.playCount > $1.playCount }) + played.sorted(by: { $0.playCount > $1.playCount }) {
            guard let title = item.title, !title.isEmpty, songs.count < 300 else { continue }
            let song = FavoriteSong(title: title, artist: item.artist ?? "", source: .appleMusic)
            if seen.insert(song.id).inserted { songs.append(song) }
        }
        return songs
    }

    // MARK: Spotify

    /// Opens Spotify's sign-in sheet. The account has to be on the room's Spotify app list (5 people at most).
    func connectSpotify() {
        guard let clientID = spotifyClientID else {
            spotifyStatus = .failed(SpotifyClient.message(SpotifyClient.Failure.noClientID))
            return
        }
        spotifyStatus = .loading
        let attempt = SpotifyClient.attempt(clientID: clientID, redirectURI: Self.redirectURI)
        let session = ASWebAuthenticationSession(url: attempt.url, callbackURLScheme: "roomtone") { url, error in
            Task { @MainActor in
                self.signInSession = nil
                do {
                    if let error { throw (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin ? SpotifyClient.Failure.cancelled : error }
                    guard let url else { throw SpotifyClient.Failure.cancelled }
                    let code = try SpotifyClient.code(from: url, for: attempt)
                    try await self.client.finishSignIn(code: code, attempt: attempt, clientID: clientID)
                    self.spotifyLinked = true
                    self.refreshSpotify(force: true)
                } catch SpotifyClient.Failure.cancelled {
                    self.spotifyStatus = self.spotifyLinked ? .ready : .off
                } catch {
                    self.spotifyStatus = .failed(SpotifyClient.message(error))
                }
            }
        }
        session.presentationContextProvider = self
        signInSession = session
        if !session.start() {
            signInSession = nil
            spotifyStatus = .failed(tr("無法打開 Spotify 登入頁。", "Couldn't open Spotify sign-in."))
        }
    }

    func refreshSpotify(force: Bool = false) {
        guard let clientID = spotifyClientID, force || spotifyStatus != .loading else { return }
        spotifyStatus = .loading
        Task {
            do {
                let songs = try await client.likedSongs(clientID: clientID)
                spotify = songs
                Self.save(songs, Keys.spotifySongs)
                spotifyStatus = .ready
            } catch {
                if case SpotifyClient.Failure.signedOut = error { spotifyLinked = false }
                spotifyStatus = .failed(SpotifyClient.message(error))
            }
        }
    }

    func disconnectSpotify() {
        if let clientID = spotifyClientID { client.signOut(clientID: clientID) }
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

extension PhoneMusic: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows).first { $0.isKeyWindow } ?? ASPresentationAnchor()
        }
    }
}
