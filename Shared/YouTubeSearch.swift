import Foundation
import Observation
import SwiftUI

struct YouTubeSearchResult: Identifiable, Equatable {
    let video: YouTubeVideo
    let title: String
    let channel: String
    let thumbnail: URL?

    var id: String { video.id }
}

/// Searches YouTube inside Roomtone with the YouTube Data API.
/// Google gives each project 100 search calls a day, so searches run only when asked and repeat queries use the cache.
@MainActor
final class YouTubeSearch: ObservableObject {
    enum Failure: Error, Equatable {
        case quota
        case rejected(String)
        case offline
    }

    @Published private(set) var query: String?
    @Published private(set) var results: [YouTubeSearchResult] = []
    @Published private(set) var searching = false
    @Published private(set) var failure: Failure?

    private var cache: [String: [YouTubeSearchResult]] = [:]
    private var task: Task<Void, Never>?

    init() {
        // Earlier builds stored a pasted key here. The key now comes from YouTubeAPIKey.swift.
        UserDefaults.standard.removeObject(forKey: "YouTubeAPIKey")
    }

    var hasKey: Bool { !key.isEmpty }
    private var key: String { YouTubeAPIKey.value.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Whether the shown results, progress or error belong to this text.
    func shows(_ text: String) -> Bool {
        query != nil && query == Self.normalized(text)
    }

    func search(_ text: String) {
        let query = Self.normalized(text)
        guard !query.isEmpty, hasKey, !(searching && self.query == query) else { return }
        task?.cancel()
        self.query = query
        failure = nil
        if let cached = cache[query] {
            results = cached
            searching = false
            return
        }
        results = []
        searching = true
        let key = key
        task = Task { [weak self] in
            let outcome = await Self.fetch(query, key: key)
            guard let self, !Task.isCancelled, self.query == query else { return }
            searching = false
            switch outcome {
            case .success(let found):
                cache[query] = found
                results = found
                found.forEach(YouTubeTitles.shared.remember)
            case .failure(let failure):
                self.failure = failure
            }
        }
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func fetch(_ query: String, key: String) async -> Result<[YouTubeSearchResult], Failure> {
        var components = URLComponents(string: "https://www.googleapis.com/youtube/v3/search")!
        components.queryItems = [
            URLQueryItem(name: "part", value: "snippet"),
            URLQueryItem(name: "type", value: "video"),
            URLQueryItem(name: "videoEmbeddable", value: "true"),
            URLQueryItem(name: "maxResults", value: "12"),
            URLQueryItem(name: "q", value: KaraokeTrack.backingQuery(query)),
            URLQueryItem(name: "fields", value: "items(id/videoId,snippet(title,channelTitle,thumbnails/medium/url))"),
            URLQueryItem(name: "key", value: key)
        ]
        // URLComponents leaves "+" as is, and Google would read it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { return .failure(.rejected("Invalid search")) }
        var request = URLRequest(url: url, timeoutInterval: 12)
        #if os(iOS)
        // An API key restricted to iOS apps checks this header.
        if let bundleID = Bundle.main.bundleIdentifier {
            request.setValue(bundleID, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        }
        #endif

        guard let reply = try? await URLSession.shared.data(for: request) else { return .failure(.offline) }
        let (data, response) = reply
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { return .failure(failure(from: data, status: status)) }
        guard let page = try? JSONDecoder().decode(SearchPage.self, from: data) else {
            return .failure(.rejected("YouTube sent an unexpected response."))
        }
        return .success((page.items ?? []).compactMap { item in
            guard let id = item.id.videoId, let snippet = item.snippet,
                  let video = YouTubeVideo(link: "https://youtu.be/" + id) else { return nil }
            return YouTubeSearchResult(video: video, title: decodeEntities(snippet.title),
                                       channel: decodeEntities(snippet.channelTitle ?? ""),
                                       thumbnail: snippet.thumbnails?.medium?.url)
        })
    }

    private static func failure(from data: Data, status: Int) -> Failure {
        guard let body = try? JSONDecoder().decode(ErrorPage.self, from: data).error else {
            return .rejected("YouTube returned HTTP \(status).")
        }
        let reasons = Set(body.errors?.compactMap(\.reason) ?? [])
        if !reasons.isDisjoint(with: ["quotaExceeded", "dailyLimitExceeded", "rateLimitExceeded"]) { return .quota }
        let message = body.message?.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return .rejected(message ?? "YouTube returned HTTP \(status).")
    }

    /// Search titles arrive HTML-escaped, such as `&#39;` and `&amp;`.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var output = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            output += rest[..<amp]
            let after = rest[amp...]
            if let semicolon = after.firstIndex(of: ";"), after.distance(from: amp, to: semicolon) <= 10,
               let character = entity(after[after.index(after: amp)..<semicolon]) {
                output.append(character)
                rest = after[after.index(after: semicolon)...]
            } else {
                output.append("&")
                rest = after.dropFirst()
            }
        }
        return output + rest
    }

    private static func entity(_ name: Substring) -> Character? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        default:
            let code: UInt32?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                code = UInt32(name.dropFirst(2), radix: 16)
            } else if name.hasPrefix("#") {
                code = UInt32(name.dropFirst())
            } else {
                code = nil
            }
            return code.flatMap(Unicode.Scalar.init).map(Character.init)
        }
    }

    private struct SearchPage: Decodable {
        struct Item: Decodable {
            struct ID: Decodable { let videoId: String? }
            struct Snippet: Decodable {
                struct Thumbnails: Decodable {
                    struct Image: Decodable { let url: URL? }
                    let medium: Image?
                }
                let title: String
                let channelTitle: String?
                let thumbnails: Thumbnails?
            }
            let id: ID
            let snippet: Snippet?
        }
        let items: [Item]?
    }

    private struct ErrorPage: Decodable {
        struct Body: Decodable {
            struct Reason: Decodable { let reason: String? }
            let message: String?
            let errors: [Reason]?
        }
        let error: Body
    }
}

/// Names for queued YouTube videos. Search results fill it in. For pasted links and songs added on the
/// other device, it asks YouTube's public oEmbed endpoint, which needs no API key. Use it on the main thread.
@Observable
final class YouTubeTitles {
    struct Info: Equatable {
        let title: String
        let channel: String?
    }

    static let shared = YouTubeTitles()

    private(set) var known: [String: Info] = [:]
    @ObservationIgnored private var requested: Set<String> = []

    /// Returns the video's name if known. Otherwise starts one lookup, and views that asked update when it arrives.
    func info(for video: YouTubeVideo) -> Info? {
        if let info = known[video.id] { return info }
        guard requested.insert(video.id).inserted else { return nil }
        Task { @MainActor in
            if let info = await Self.lookup(video) { self.known[video.id] = info }
        }
        return nil
    }

    func remember(_ result: YouTubeSearchResult) {
        requested.insert(result.id)
        let info = Info(title: result.title, channel: result.channel.isEmpty ? nil : result.channel)
        if known[result.id] != info { known[result.id] = info }
    }

    private static func lookup(_ video: YouTubeVideo) async -> Info? {
        let link = video.watchURL.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        guard let url = URL(string: "https://www.youtube.com/oembed?format=json&url=" + link),
              let reply = try? await URLSession.shared.data(from: url),
              (reply.1 as? HTTPURLResponse)?.statusCode == 200,
              let page = try? JSONDecoder().decode(OEmbed.self, from: reply.0) else { return nil }
        return Info(title: page.title, channel: page.author_name)
    }

    private struct OEmbed: Decodable {
        let title: String
        let author_name: String?
    }
}

struct YouTubeResultLabel: View {
    let result: YouTubeSearchResult

    var body: some View {
        HStack(spacing: 11) {
            AsyncImage(url: result.thumbnail) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Palette.ink.opacity(0.07)
            }
            .frame(width: 96, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(result.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(result.channel)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
