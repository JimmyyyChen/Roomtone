import Foundation

struct YouTubeVideo: Equatable, Identifiable, Codable {
    let id: String

    init?(link: String) {
        var value = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.contains("://") { value = "https://" + value }
        guard let url = URLComponents(string: value),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased(), url.user == nil, url.password == nil else { return nil }

        let segments = url.path.split(separator: "/").map(String.init)
        let candidate: String?
        switch host {
        case "youtu.be", "www.youtu.be":
            candidate = segments.count == 1 ? segments.first : nil
        case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com":
            if segments == ["watch"] {
                candidate = url.queryItems?.first(where: { $0.name == "v" })?.value
            } else if segments.count == 2, ["shorts", "embed", "live"].contains(segments[0]) {
                candidate = segments[1]
            } else {
                candidate = nil
            }
        default: candidate = nil
        }
        guard let candidate else { return nil }
        self.init(id: candidate)
    }

    private init?(id: String) {
        guard id.utf8.count == 11,
              id.utf8.allSatisfy({ byte in
                  (65...90).contains(byte) || (97...122).contains(byte) ||
                  (48...57).contains(byte) || byte == 45 || byte == 95
              }) else { return nil }
        self.id = id
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let video = Self(id: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid YouTube video ID")
        }
        self = video
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(id)
    }

    var watchURL: URL { URL(string: "https://www.youtube.com/watch?v=" + id)! }
    var embedURL: URL { URL(string: "https://www.youtube.com/embed/" + id)! }
}

struct KaraokeTrack: Equatable, Identifiable {
    let video: YouTubeVideo
    let name: String
    let artist: String?
    private let searchNames: [String]

    var id: String { video.id }

    static let catalog: [KaraokeTrack] = [
        preset("晴天", id: "KK6rwuGB0Ic", aliases: ["Sunny Day", "Qing Tian"]),
        preset("彩虹", id: "JUNgZDba-aM", aliases: ["Rainbow", "Cai Hong"]),
        preset("魚仔", id: "wVq6Ronsluw", artist: "盧廣仲", aliases: ["卢广仲", "鹿廣仲", "鹿广仲", "鱼仔", "Crowd Lu"])
    ]

    init(video: YouTubeVideo) {
        if let preset = Self.catalog.first(where: { $0.video == video }) {
            self = preset
        } else {
            let info = YouTubeTitles.shared.info(for: video)
            self = KaraokeTrack(video: video, name: info?.title ?? "YouTube · " + video.id, artist: info?.channel)
        }
    }

    private init(video: YouTubeVideo, name: String, artist: String?, aliases: [String] = []) {
        self.video = video
        self.name = name
        self.artist = artist
        searchNames = [name, artist ?? ""] + aliases
    }

    private static let karaokeTerms = ["instrumental", "karaoke", "純伴奏", "纯伴奏", "伴奏", "無人聲", "无人声", "ktv"]

    static func search(_ query: String) -> [KaraokeTrack] {
        let text = karaokeTerms.reduce(normalized(query)) { $0.replacingOccurrences(of: $1, with: "") }
        guard !text.isEmpty else { return catalog }
        let words = text.split(separator: " ")
        return catalog.filter { track in
            let names = track.searchNames.map { normalized($0).replacingOccurrences(of: " ", with: "") }
            let combinations = names.flatMap { first in names.map { first + $0 } }
            return words.allSatisfy { word in combinations.contains { $0.contains(word) } }
        }
    }

    /// The words sent to YouTube's search: adds "伴奏 KTV" unless the query already asks for a karaoke version.
    static func backingQuery(_ query: String) -> String {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = normalized(text)
        return karaokeTerms.contains { folded.contains($0) } ? text : text + " 伴奏 KTV"
    }

    static func searchURL(_ query: String) -> URL? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        var url = URLComponents()
        url.scheme = "https"
        url.host = "www.youtube.com"
        url.path = "/results"
        url.queryItems = [URLQueryItem(name: "search_query", value: text + " 伴奏 無人聲")]
        return url.url
    }

    private static func preset(_ name: String, id: String, artist: String = "周杰倫", aliases: [String]) -> KaraokeTrack {
        KaraokeTrack(video: YouTubeVideo(link: "https://www.youtube.com/watch?v=" + id)!,
                     name: name, artist: artist,
                     aliases: artist == "周杰倫" ? aliases + ["周杰伦", "Jay Chou"] : aliases)
    }

    private static func normalized(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                                  locale: Locale(identifier: "en_US_POSIX"))
        return folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
}

struct KaraokeQueue: Equatable {
    struct Entry: Identifiable, Equatable, Codable {
        let id: UUID
        let video: YouTubeVideo
        var track: KaraokeTrack { KaraokeTrack(video: video) }

        init(track: KaraokeTrack) {
            id = UUID()
            video = track.video
        }
    }

    private(set) var current: Entry?
    private(set) var upcoming: [Entry] = []

    init(current: Entry? = nil, upcoming: [Entry] = []) {
        self.current = current
        self.upcoming = upcoming
    }

    mutating func add(_ track: KaraokeTrack) {
        upcoming.append(Entry(track: track))
    }

    mutating func remove(_ id: Entry.ID) {
        upcoming.removeAll { $0.id == id }
    }

    mutating func load(_ track: KaraokeTrack) {
        current = Entry(track: track)
    }

    @discardableResult
    mutating func advance() -> Bool {
        guard !upcoming.isEmpty else { return false }
        current = upcoming.removeFirst()
        return true
    }
}

enum SongCommand: Codable {
    case add(YouTubeVideo)
    case next(KaraokeQueue.Entry.ID)
}

struct SongQueuePage: Codable {
    // Keep each snapshot datagram smaller than a live mic datagram.
    static let pageSize = 10
    let current: KaraokeQueue.Entry?
    let upcoming: [KaraokeQueue.Entry]
    let offset: Int
    let total: Int
    let acknowledgedEdit: UInt32

    static func pages(for queue: KaraokeQueue, acknowledging edit: UInt32) -> [Self] {
        let total = queue.upcoming.count
        return stride(from: 0, to: max(1, total), by: pageSize).map { offset in
            Self(current: queue.current, upcoming: Array(queue.upcoming.dropFirst(offset).prefix(pageSize)),
                 offset: offset, total: total, acknowledgedEdit: edit)
        }
    }
}

struct SongQueueReceiver {
    private var revision: UInt32?
    private var pages: [Int: [KaraokeQueue.Entry]] = [:]

    mutating func receive(_ page: SongQueuePage, revision: UInt32) -> KaraokeQueue? {
        let size = SongQueuePage.pageSize
        guard page.total >= 0, page.offset >= 0, page.offset < max(1, page.total),
              page.offset.isMultiple(of: size),
              page.upcoming.count == min(size, page.total - page.offset) else { return nil }
        if let previous = self.revision, Int32(bitPattern: revision &- previous) < 0 { return nil }
        if self.revision != revision {
            self.revision = revision
            pages.removeAll()
        }
        pages[page.offset] = page.upcoming
        let count = (max(1, page.total) - 1) / size + 1
        guard pages.count == count else { return nil }
        return KaraokeQueue(current: page.current, upcoming: pages.keys.sorted().flatMap { pages[$0] ?? [] })
    }
}
