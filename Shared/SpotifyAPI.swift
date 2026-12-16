import CryptoKit
import Foundation
import Security

/// Spotify's Web API with PKCE sign-in (no app secret), shared by the Mac and the phone.
/// Each one signs in its own way (the Mac through a tiny server on 127.0.0.1, the phone through
/// a sign-in sheet) and then calls `finishSignIn` with the code Spotify gave back.
/// The person running the room makes one free app at developer.spotify.com; its Client ID is used everywhere.
class SpotifyClient {
    static let scopes = "user-library-read user-top-read"

    enum Failure: Error {
        case cancelled, timedOut, denied(String), signedOut, forbidden, rateLimited, offline, server(Int), portBusy, noClientID
    }

    /// What one sign-in needs to remember between opening Spotify's page and getting the code back.
    struct Attempt {
        let verifier: String
        let state: String
        let redirectURI: String
        let url: URL
    }

    private var accessToken: String?
    private var expires = Date.distantPast

    // MARK: Signing in

    static func attempt(clientID: String, redirectURI: String) -> Attempt {
        let verifier = randomString(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = randomString(16)
        var link = URLComponents(string: "https://accounts.spotify.com/authorize")!
        link.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "state", value: state),
            // Lets a friend pick their own account instead of whoever signed in last.
            URLQueryItem(name: "show_dialog", value: "true"),
        ]
        return Attempt(verifier: verifier, state: state, redirectURI: redirectURI, url: link.url!)
    }

    /// The code from Spotify's redirect, if the redirect belongs to this attempt.
    static func code(from redirect: URL, for attempt: Attempt) throws -> String {
        let items = URLComponents(url: redirect, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == attempt.state else { throw Failure.denied("state") }
        if let code = value("code") { return code }
        throw value("error") == "access_denied" ? Failure.cancelled : Failure.denied(value("error") ?? "unknown")
    }

    func finishSignIn(code: String, attempt: Attempt, clientID: String) async throws {
        let tokens = try await token([
            "grant_type": "authorization_code", "code": code, "redirect_uri": attempt.redirectURI,
            "client_id": clientID, "code_verifier": attempt.verifier,
        ])
        guard let refresh = tokens.refresh else { throw Failure.denied("no refresh token") }
        Self.saveRefreshToken(refresh, clientID: clientID)
        accessToken = tokens.access
        expires = Date().addingTimeInterval(tokens.expiresIn - 60)
    }

    func signOut(clientID: String) {
        accessToken = nil
        Self.deleteRefreshToken(clientID: clientID)
    }

    // MARK: Tokens

    private struct Tokens {
        let access: String
        let refresh: String?
        let expiresIn: Double
    }

    private func token(_ form: [String: String]) async throws -> Tokens {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = Data(form.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)
        }.joined(separator: "&").utf8)
        let (data, response) = try await Self.load(request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard response.statusCode == 200, let access = json["access_token"] as? String else {
            if response.statusCode == 400 || response.statusCode == 401 {
                throw Failure.denied(json["error_description"] as? String ?? json["error"] as? String ?? "\(response.statusCode)")
            }
            throw Failure.server(response.statusCode)
        }
        return Tokens(access: access, refresh: json["refresh_token"] as? String,
                      expiresIn: json["expires_in"] as? Double ?? 3600)
    }

    private func validToken(clientID: String) async throws -> String {
        if let accessToken, Date() < expires { return accessToken }
        guard let refresh = Self.refreshToken(clientID: clientID) else { throw Failure.signedOut }
        let tokens: Tokens
        do {
            tokens = try await token(["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientID])
        } catch Failure.denied {
            Self.deleteRefreshToken(clientID: clientID)
            throw Failure.signedOut
        }
        // Spotify may hand out a new refresh token; the old one then stops working.
        if let fresh = tokens.refresh { Self.saveRefreshToken(fresh, clientID: clientID) }
        accessToken = tokens.access
        expires = Date().addingTimeInterval(tokens.expiresIn - 60)
        return tokens.access
    }

    // MARK: Songs

    /// Liked Songs, newest first, then top tracks that aren't liked. At most 500.
    func likedSongs(clientID: String) async throws -> [FavoriteSong] {
        var songs: [FavoriteSong] = []
        var seen = Set<String>()
        var next: String? = "https://api.spotify.com/v1/me/tracks?limit=50"
        while let link = next, songs.count < 500 {
            let page = try await get(link, clientID: clientID)
            for item in page["items"] as? [[String: Any]] ?? [] {
                if let song = Self.song(item["track"] as? [String: Any]), seen.insert(song.id).inserted { songs.append(song) }
            }
            next = page["next"] as? String
        }
        if let top = try? await get("https://api.spotify.com/v1/me/top/tracks?limit=50&time_range=medium_term", clientID: clientID) {
            for item in top["items"] as? [[String: Any]] ?? [] {
                if let song = Self.song(item), seen.insert(song.id).inserted, songs.count < 500 { songs.append(song) }
            }
        }
        return songs
    }

    private static func song(_ track: [String: Any]?) -> FavoriteSong? {
        guard let track, let name = track["name"] as? String, !name.isEmpty else { return nil }
        let artist = (track["artists"] as? [[String: Any]])?.first?["name"] as? String ?? ""
        return FavoriteSong(title: name, artist: artist, source: .spotify)
    }

    private func get(_ link: String, clientID: String, retried: Bool = false) async throws -> [String: Any] {
        guard let url = URL(string: link) else { throw Failure.server(0) }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + (try await validToken(clientID: clientID)), forHTTPHeaderField: "Authorization")
        let (data, response) = try await Self.load(request)
        switch response.statusCode {
        case 200: return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        case 401 where !retried:
            accessToken = nil
            return try await get(link, clientID: clientID, retried: true)
        case 401: throw Failure.signedOut
        case 403: throw Failure.forbidden
        case 429: throw Failure.rateLimited
        default: throw Failure.server(response.statusCode)
        }
    }

    private static func load(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw Failure.server(0) }
            return (data, http)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.offline
        }
    }

    static func message(_ error: Error) -> String {
        guard let failure = error as? Failure else { return error.localizedDescription }
        switch failure {
        case .cancelled: return tr("已取消連接。", "Connecting was cancelled.")
        case .timedOut: return tr("等太久了，請再連接一次。", "That took too long. Connect again.")
        case .denied(let reason): return tr("Spotify 沒有允許：\(reason)。請檢查 Client ID 和 Redirect URI。", "Spotify said no: \(reason). Check the Client ID and Redirect URI.")
        case .signedOut: return tr("Spotify 已登出，請重新連接。", "Spotify signed out. Connect again.")
        case .forbidden: return tr("Spotify 拒絕了（403）。這個帳號要加進 Spotify App 的 User Management 名單（最多 5 人），可能也需要 Premium。", "Spotify refused (403). Add this account under User Management in the Spotify app (5 people at most); it may also need Premium.")
        case .rateLimited: return tr("Spotify 請求太多次，稍後再試。", "Too many requests to Spotify. Try again later.")
        case .offline: return tr("連不上 Spotify，請檢查網路。", "Can't reach Spotify. Check your internet connection.")
        case .server(let code): return tr("Spotify 發生錯誤（\(code)）。", "Spotify had a problem (\(code)).")
        case .portBusy: return tr("連接埠 43827 被占用，請關掉其他程式後再試。", "Port 43827 is in use. Quit the other app and try again.")
        case .noClientID: return tr("Mac 還沒設定 Spotify。請在電視的「我的最愛 › Spotify」設定。", "Spotify isn't set up on the Mac yet. Set it up on the TV under Favorites › Spotify.")
        }
    }

    // MARK: Keychain

    private static let service = "Roomtone Spotify"

    static func refreshToken(clientID: String) -> String? {
        guard !clientID.isEmpty else { return nil }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: clientID, kSecReturnData as String: true]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func saveRefreshToken(_ token: String, clientID: String) {
        deleteRefreshToken(clientID: clientID)
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: clientID, kSecValueData as String: Data(token.utf8)]
        SecItemAdd(item as CFDictionary, nil)
    }

    private static func deleteRefreshToken(clientID: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: clientID]
        SecItemDelete(query as CFDictionary)
    }

    private static func randomString(_ length: Int) -> String {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return String((0..<length).map { _ in letters[Int.random(in: 0..<letters.count)] })
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
