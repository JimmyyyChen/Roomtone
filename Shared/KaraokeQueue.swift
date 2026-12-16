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
        let video: YouTubeVideo?
        let savedID: String?

        init(track: KaraokeTrack) {
            id = UUID()
            video = track.video
            savedID = nil
        }

        init(savedID: String) {
            id = UUID()
            video = nil
            self.savedID = savedID
        }

        var track: KaraokeTrack? { video.map(KaraokeTrack.init(video:)) }

        func title(in library: [LibrarySong]) -> String {
            if let song = library.first(where: { $0.id == savedID || (video != nil && $0.video == video) }) {
                return song.title
            }
            return track?.name ?? tr("Mac 上的歌曲", "Song on the Mac")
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

    mutating func addSaved(_ id: String, next: Bool) {
        let entry = Entry(savedID: id)
        if next { upcoming.insert(entry, at: 0) } else { upcoming.append(entry) }
    }

    mutating func remove(_ id: Entry.ID) {
        upcoming.removeAll { $0.id == id }
    }

    /// 插播: puts a new song first in line, so it plays next.
    mutating func addNext(_ track: KaraokeTrack) {
        upcoming.insert(Entry(track: track), at: 0)
    }

    /// 插播 for a song already waiting: moves it to the front of the line.
    @discardableResult
    mutating func moveToFront(_ id: Entry.ID) -> Bool {
        guard let index = upcoming.firstIndex(where: { $0.id == id }), index > 0 else { return false }
        upcoming.insert(upcoming.remove(at: index), at: 0)
        return true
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

    mutating func loadSaved(_ id: String) {
        current = Entry(savedID: id)
    }

    mutating func removeUnavailableFiles(_ available: Set<String>) {
        upcoming.removeAll { $0.savedID.map { !available.contains($0) } ?? false }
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
    case addSaved(String)
    case next(KaraokeQueue.Entry.ID)
    /// Sings a YouTube video now, in place of the current song.
    case play(YouTubeVideo)
    /// Sings a song saved on the Mac now, by its `LibrarySong` id.
    case playSaved(String)
    /// 插播: puts a YouTube video first in line, so it plays next.
    case addNext(YouTubeVideo)
    case addSavedNext(String)
    /// 插播 for a waiting song: moves it to the front of the line.
    case moveToFront(KaraokeQueue.Entry.ID)
    /// Takes a waiting song out of the line.
    case remove(KaraokeQueue.Entry.ID)
    /// A key on the remote that works the song on stage.
    case control(PlayerControl)
    /// Lines the lyrics up with the singing: they show this many seconds later than written (negative: earlier).
    case lyricsTiming(Double)
}

/// One line of a song's lyrics and when it's sung, in the lyrics' own time.
struct LyricsLine: Codable, Equatable {
    let start: Double
    let text: String
}

/// The lyrics of the song on stage, sent to the phone once so it can drag them into line with the singing.
struct LyricsSheet: Equatable {
    let id: String
    let lines: [LyricsLine]
}

/// One datagram's worth of the lyrics on stage.
struct LyricsPage: Codable {
    let id: String
    let offset: Int
    let total: Int
    let lines: [LyricsLine]

    /// Pages that each fit in one datagram, with long lines cut short.
    static func pages(for sheet: LyricsSheet, limit: Int = 820) -> [Self] {
        let lines = sheet.lines.map { LyricsLine(start: ($0.start * 100).rounded() / 100, text: String($0.text.prefix(60))) }
        let encoder = JSONEncoder()
        var pages: [Self] = []
        var start = 0
        while start < lines.count {
            var end = start + 1
            while end < lines.count,
                  let data = try? encoder.encode(Self(id: sheet.id, offset: start, total: lines.count,
                                                      lines: Array(lines[start...end]))),
                  data.count <= limit {
                end += 1
            }
            pages.append(Self(id: sheet.id, offset: start, total: lines.count, lines: Array(lines[start..<end])))
            start = end
        }
        return pages
    }
}

struct LyricsReceiver {
    private var id: String?
    private var lines: [Int: [LyricsLine]] = [:]

    /// The whole sheet, once every page of it has come in.
    mutating func receive(_ page: LyricsPage) -> LyricsSheet? {
        guard page.total > 0, page.offset >= 0, page.offset + page.lines.count <= page.total else { return nil }
        if id != page.id {
            id = page.id
            lines.removeAll()
        }
        lines[page.offset] = page.lines
        let all = lines.keys.sorted().flatMap { lines[$0] ?? [] }
        return all.count == page.total ? LyricsSheet(id: page.id, lines: all) : nil
    }
}

/// Lyrics counted in lines, so they can be dragged a line at a time: 2.5 is halfway from the third line
/// to the fourth. Before the first line and after the last, a line counts as four seconds.
enum LyricsLines {
    static func position(of time: Double, in starts: [Double]) -> Double {
        guard let first = starts.first, let last = starts.last else { return 0 }
        if time < first { return (time - first) / 4 }
        guard let index = starts.lastIndex(where: { $0 <= time }), index < starts.count - 1 else {
            return Double(starts.count - 1) + (time - last) / 4
        }
        let span = max(0.1, starts[index + 1] - starts[index])
        return Double(index) + (time - starts[index]) / span
    }

    static func time(at position: Double, in starts: [Double]) -> Double {
        guard let first = starts.first, let last = starts.last else { return 0 }
        if position < 0 { return first + position * 4 }
        let index = Int(position.rounded(.down))
        if index >= starts.count - 1 { return last + (position - Double(starts.count - 1)) * 4 }
        return starts[index] + (position - Double(index)) * (starts[index + 1] - starts[index])
    }

    /// Let go close to a line, and that line starts right now.
    static func snapped(_ position: Double) -> Double {
        let nearest = position.rounded()
        return abs(position - nearest) < 0.15 ? nearest : position
    }

    /// The shift that puts lyrics position `position` at song time `songTime`, to a tenth of a second.
    static func offset(placing position: Double, at songTime: Double, starts: [Double]) -> Double {
        ((songTime - time(at: snapped(position), in: starts)) * 10).rounded() / 10
    }

    /// How a shift reads: 提早 1.2 秒, 延後 0.5 秒, or 原本的時間.
    static func label(_ offset: Double) -> String {
        if abs(offset) < 0.05 { return tr("原本的時間", "As written") }
        let amount = String(format: "%.1f", abs(offset))
        return offset < 0 ? tr("提早 \(amount) 秒", "\(amount) s earlier") : tr("延後 \(amount) 秒", "\(amount) s later")
    }
}

/// What the phone can do to the song on stage, so nobody has to walk to the Mac.
enum PlayerControl: String, Codable, CaseIterable {
    case playPause, replay, back10, forward10
    case keyDown, keyUp, keyReset
    case vocals
    case lyrics, lyricsBigger, lyricsSmaller
    /// Makes the video fill the Mac's window, or brings back the TV.
    case bigVideo
}

/// The 原唱/伴唱 key's state for the song on stage.
enum VocalsState: String, Codable {
    /// With the singer; the karaoke version is ready and switches at once.
    case vocals
    /// The karaoke version is playing.
    case karaoke
    /// Karaoke was picked but isn't made yet: the singer stays on until it's ready, then it switches by itself.
    case making
    /// With the singer; the karaoke version hasn't been made. Picking karaoke starts making it.
    case notMade
    /// The song is already a backing track, so there's no singer to take out.
    case backing
    /// A YouTube stream: the singer can't be taken out until the song is saved.
    case youtube
    /// The vocal remover isn't set up on this Mac.
    case unavailable
    /// Making the karaoke version failed; picking karaoke tries again.
    case failed
    /// Nothing is playing.
    case none
}

extension PlayerState {
    /// The 原唱/伴唱 key's small caption: is karaoke ready, on, or why not.
    var vocalsCaption: String {
        switch vocals {
        case .vocals: tr("伴唱已備好", "KARAOKE READY")
        case .karaoke: tr("● 伴唱中", "● KARAOKE")
        case .making: tr("製作中", "MAKING") + (karaokePercent.map { " \($0)%" } ?? "…")
        case .notMade: tr("伴唱未製作", "NOT MADE YET")
        case .backing: tr("已是伴奏", "BACKING TRACK")
        case .youtube: tr("直播無伴唱", "STREAM ONLY")
        case .unavailable: tr("無法去人聲", "NO REMOVER")
        case .failed: tr("製作失敗", "FAILED")
        case .none: tr("原唱/伴唱", "VOCALS")
        }
    }

    /// True when the singer is what's heard now (also while karaoke is being made).
    var singerOn: Bool { vocals != .karaoke && vocals != .backing }

    private var minutesLeft: String {
        karaokeMinutes.map { tr("約 \($0) 分鐘", "about \($0) min") } ?? tr("馬上", "soon")
    }

    /// What pressing 原唱/伴唱 does, said right away: a title, and a short reason when it can't switch yet.
    var vocalsPress: (title: String, detail: String?) {
        switch vocals {
        case .vocals: (tr("伴唱 ♪", "KARAOKE ♪"), tr("已去掉原唱人聲", "The singer is off"))
        case .karaoke: (tr("原唱 🎤", "VOCALS 🎤"), tr("已開啟原唱人聲", "The singer is back on"))
        case .notMade:
            (tr("伴唱還沒做好", "Karaoke isn't ready"), tr("先唱原唱，做好後就能切換", "Sing with vocals for now; it can switch once it's made"))
        case .failed:
            (tr("伴唱製作失敗", "Making karaoke failed"), tr("請在 Mac 的「我的歌曲」重試", "Try again from My songs on the Mac"))
        case .making:
            (tr("伴唱製作中", "Making karaoke") + (karaokePercent.map { " \($0)%" } ?? ""),
             tr("\(minutesLeft)，好了會自動切換", "\(minutesLeft.prefix(1).uppercased() + minutesLeft.dropFirst()). It switches by itself."))
        case .backing: (tr("這首已經是伴奏", "Already a backing track"), tr("沒有人聲可以去掉", "There's no singer to take out"))
        case .youtube: (tr("YouTube 直播不能切伴唱", "No karaoke on a stream"), tr("要下載好的歌才能去人聲", "Only downloaded songs can lose the singer"))
        case .unavailable: (tr("這台 Mac 不能做伴唱", "This Mac can't make karaoke"), tr("需要先安裝去人聲工具", "The vocal remover isn't installed"))
        case .none: (tr("現在沒有在播歌", "Nothing is playing"), nil)
        }
    }
}

/// The song on stage, as the phone's remote shows it. The Mac sends it about once a second.
struct PlayerState: Codable, Equatable {
    var title: String?
    /// A saved song, so play/pause, seek, key and vocals work. YouTube streams only show their title.
    var saved = false
    var playing = false
    /// Whole seconds, so the state changes once a second at most.
    var position = 0
    var duration = 0
    var semitones = 0
    var karaoke = false
    /// The instrumental is still being made, so the song plays with the singer for now.
    var karaokePending = false
    var lyricsAvailable = false
    var lyricsShown = false
    /// 1 = normal size.
    var lyricsSize = 1.0
    var bigVideo = false
    /// What the 原唱/伴唱 key can do right now, and how far the karaoke version is.
    var vocals = VocalsState.none
    /// While the karaoke version is being made: how far along, and about how many minutes are left.
    var karaokePercent: Int?
    var karaokeMinutes: Int?
    /// Why the karaoke version failed, in the Mac's words.
    var vocalsNote: String?
    /// Which lyrics are showing (the phone gets their lines once), how much they're shifted, and the
    /// song's time to a tenth of a second, so the phone can scroll them along with the singing.
    var lyricsID: String?
    var lyricsOffset = 0.0
    var exactPosition = 0.0

    static func time(_ seconds: Int) -> String {
        String(format: "%d:%02d", max(0, seconds) / 60, max(0, seconds) % 60)
    }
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
