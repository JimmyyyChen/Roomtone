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

    /// Words that name a kind of video, so search sends the query as it is.
    private static let videoKinds = karaokeTerms + ["mv", "official", "官方", "live", "現場", "现场", "cover", "翻唱", "lyrics", "歌詞", "歌词"]

    /// The words sent to YouTube's search. Roomtone plays the official music video and removes the singer itself,
    /// so it adds "MV" unless the query already names a kind of video, such as 伴奏 or live.
    static func searchQuery(_ query: String) -> String {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = normalized(text)
        return videoKinds.contains { folded.contains($0) } ? text : text + " MV"
    }

    /// A search for a backing track of a song, from its video title: "晴天 周杰倫 MV" becomes "晴天 周杰倫 伴奏".
    static func backingQuery(forTitle title: String) -> String {
        var text = title
        text = text.replacingOccurrences(
            of: #"\b(official\s+(music\s+)?video|official\s+mv|official\s+audio|music\s+video|lyrics?\s+video|m/?v|hd|4k|lyrics?)\b"#,
            with: " ", options: [.regularExpression, .caseInsensitive])
        for word in ["官方完整版", "官方高畫質", "官方高画质", "官方版", "官方", "完整版", "高畫質", "高画质", "動態歌詞", "动态歌词", "歌詞版", "歌词版"] {
            text = text.replacingOccurrences(of: word, with: " ")
        }
        text = text.replacingOccurrences(of: #"[【】\[\]()（）「」『』《》〈〉|｜\-–—_/:："'“”‘’]"#, with: " ", options: .regularExpression)
        let name = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (name.isEmpty ? title : name) + " 伴奏"
    }

    /// Whether a video is already a backing track, so Roomtone plays it as it is instead of removing the singer:
    /// one of the built-in backing tracks, or a title that says so. "KTV" alone doesn't count, since many KTV videos keep the singer.
    static func isBackingTrack(_ video: YouTubeVideo?, title: String) -> Bool {
        if let video, catalog.contains(where: { $0.video == video }) { return true }
        let folded = normalized(title)
        return ["instrumental", "karaoke", "伴奏", "無人聲", "无人声", "off vocal", "inst"].contains { term in
            term == "inst" ? folded.split(separator: " ").contains("inst") : folded.contains(term)
        }
    }

    static func searchURL(_ query: String) -> URL? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        var url = URLComponents()
        url.scheme = "https"
        url.host = "www.youtube.com"
        url.path = "/results"
        url.queryItems = [URLQueryItem(name: "search_query", value: searchQuery(text))]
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

    /// Puts a different video in a waiting song's place, such as a backing track found for it.
    @discardableResult
    mutating func replace(_ id: Entry.ID, with track: KaraokeTrack) -> Bool {
        guard let index = upcoming.firstIndex(where: { $0.id == id }) else { return false }
        upcoming[index] = Entry(track: track)
        return true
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
    /// 點播: adds a YouTube video to the songs in line.
    case add(YouTubeVideo)
    case next(KaraokeQueue.Entry.ID)
    /// 插播: sings a YouTube video now.
    case play(YouTubeVideo)
    /// 插播: sings a song saved on the Mac now, by its `LibrarySong` id.
    case playSaved(String)
}

/// A song saved on the Mac (我的歌曲), as the phone's song book shows it.
struct LibrarySong: Codable, Identifiable, Equatable {
    /// The YouTube video's id, or a short code for a file added on the Mac.
    let id: String
    let title: String
    /// Set for songs saved from YouTube, which can also wait in line (點播).
    let video: YouTubeVideo?
    /// Whether it can be sung without the singer: a 伴唱 version is ready, or it is a backing track.
    let backing: Bool

    init(id: String, title: String, video: YouTubeVideo?, backing: Bool) {
        self.id = id
        // Long titles are cut so a page of songs fits in one datagram, counting JSON's escapes.
        var short = title
        while Self.jsonSize(short) > 140 { short.removeLast() }
        self.title = short
        self.video = video
        self.backing = backing
    }

    private static func jsonSize(_ text: String) -> Int {
        text.utf8.reduce(0) { size, byte in
            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): size + 2
            case 0..<0x20: size + 6
            default: size + 1
            }
        }
    }
}

/// A song's 歌號: five digits, like the numbers in a KTV song book. The Mac and the phone both work it out
/// from the song's `LibrarySong` id, so the same song has the same number everywhere.
enum SongNumber {
    static func of(_ id: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in id.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(10000 + hash % 90000)
    }

    /// Whether the text is a whole 歌號.
    static func isNumber(_ text: String) -> Bool {
        text.count == 5 && text.allSatisfy { $0.isASCII && $0.isNumber }
    }
}

extension LibrarySong {
    var number: String { SongNumber.of(id) }
}

/// One datagram's worth of the Mac's songs.
struct SongLibraryPage: Codable {
    static let pageSize = 4
    let songs: [LibrarySong]
    let offset: Int
    let total: Int

    static func pages(for songs: [LibrarySong]) -> [Self] {
        stride(from: 0, to: max(1, songs.count), by: pageSize).map { offset in
            Self(songs: Array(songs.dropFirst(offset).prefix(pageSize)), offset: offset, total: songs.count)
        }
    }
}

struct SongLibraryReceiver {
    private var revision: UInt32?
    private var pages: [Int: [LibrarySong]] = [:]

    /// The whole list, once every page of the newest revision has come in.
    mutating func receive(_ page: SongLibraryPage, revision: UInt32) -> [LibrarySong]? {
        let size = SongLibraryPage.pageSize
        guard page.total >= 0, page.offset >= 0, page.offset < max(1, page.total),
              page.offset.isMultiple(of: size),
              page.songs.count == min(size, page.total - page.offset) else { return nil }
        if let previous = self.revision, Int32(bitPattern: revision &- previous) < 0 { return nil }
        if self.revision != revision {
            self.revision = revision
            pages.removeAll()
        }
        pages[page.offset] = page.songs
        let count = (max(1, page.total) - 1) / size + 1
        guard pages.count == count else { return nil }
        return pages.keys.sorted().flatMap { pages[$0] ?? [] }
    }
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
