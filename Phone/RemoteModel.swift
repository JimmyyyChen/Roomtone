import SwiftUI
import UIKit

/// A song this phone has seen in the room, for the song book (SONGS key).
struct PhonebookSong: Codable, Identifiable, Equatable {
    let video: YouTubeVideo
    var title: String
    var singer: String
    var seen: Date

    var id: String { video.id }
}

/// The songs sung or queued in the room while this phone was in it, kept on the phone.
/// The SONGS key shows them like an old phone book: the Mac's songs (我的歌曲), Recent, then by singer.
@MainActor
final class SongHistory: ObservableObject {
    @Published private(set) var songs: [PhonebookSong] = []
    private let key = "PhonebookSongs"
    private var lastCurrent: KaraokeQueue.Entry.ID?

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([PhonebookSong].self, from: data) {
            songs = saved.map { song in
                var song = song
                song.singer = Self.tidy(song.singer)
                return song
            }
        }
    }

    /// Remembers a song. `bump` moves it to the top of Recent.
    func note(_ video: YouTubeVideo, title: String, channel: String?, bump: Bool) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Skip songs whose name isn't known yet; they're noted again when it arrives.
        guard !title.isEmpty, !title.hasPrefix("YouTube · ") else { return }
        let singer = Self.singer(title: title, channel: channel)
        if let index = songs.firstIndex(where: { $0.video == video }) {
            var song = songs[index]
            song.title = title
            song.singer = singer
            if bump { song.seen = .now }
            guard song != songs[index] else { return }
            songs[index] = song
        } else {
            songs.append(PhonebookSong(video: video, title: title, singer: singer, seen: .now))
            if songs.count > 400 {
                songs.sort { $0.seen > $1.seen }
                songs.removeLast(songs.count - 400)
            }
        }
        save()
    }

    /// Notes the songs in the room's queue. The song that just started goes to the top of Recent.
    func note(_ queue: KaraokeQueue?) {
        guard let queue else { return }
        if let current = queue.current, let track = current.track {
            note(track.video, title: track.name, channel: track.artist, bump: current.id != lastCurrent)
            if !track.name.hasPrefix("YouTube · ") { lastCurrent = current.id }
        }
        for entry in queue.upcoming {
            guard let track = entry.track else { continue }
            note(track.video, title: track.name, channel: track.artist, bump: false)
        }
    }

    var recent: [PhonebookSong] {
        Array(songs.sorted { $0.seen > $1.seen }.prefix(12))
    }

    /// Singers in phonebook order (Taiwan collation).
    var singers: [(name: String, count: Int)] {
        Dictionary(grouping: songs, by: \.singer)
            .map { ($0.key, $0.value.count) }
            .sorted { Self.before($0.0, $1.0) }
    }

    func songs(by singer: String) -> [PhonebookSong] {
        songs.filter { $0.singer == singer }.sorted { Self.before($0.title, $1.title) }
    }

    static func before(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "zh-Hant-TW")) == .orderedAscending
    }

    /// A good guess at the singer: the part of a title like "周杰倫 Jay Chou【晴天】Official MV"
    /// before the song's name, or else the channel.
    static func singer(title: String, channel: String?) -> String {
        var cut = title.endIndex
        for mark in ["【", "《", "「", "『", "〈", " - ", " – ", " — ", "｜", " | ", "／"] {
            if let range = title.range(of: mark), range.lowerBound < cut { cut = range.lowerBound }
        }
        let head = title[..<cut].trimmingCharacters(in: .whitespaces)
        if cut != title.endIndex, !head.isEmpty, head.count <= 24 { return tidy(head) }
        if var name = channel {
            for noise in [" - Topic", "官方頻道", "官方", "Official Channel", "Official", "VEVO", "頻道"] {
                name = name.replacingOccurrences(of: noise, with: "", options: .caseInsensitive)
            }
            name = name.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return tidy(name) }
        }
        return "其他 OTHER"
    }

    /// One name per singer: "周杰倫 Jay Chou" and "周杰倫" both become "周杰倫".
    static func tidy(_ name: String) -> String {
        let words = name.split(separator: " ")
        let chinese = words.filter { word in word.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) } }
        return !chinese.isEmpty && chinese.count < words.count ? chinese.joined(separator: " ") : name
    }

    #if ROOMTONE_DEMO
    /// Sample songs for the simulator demo mode, only if the song book is empty.
    func addDemoSongs() {
        guard songs.isEmpty else { return }
        let titles = ["周杰倫 Jay Chou【晴天 Sunny Day】Official MV", "周杰倫 Jay Chou【七里香】Official MV",
                      "蔡依林 Jolin Tsai《日不落》MV", "五月天 Mayday【溫柔】Official Live", "孫燕姿 Yanzi Sun - 遇見",
                      "張惠妹 A-Mei【聽海】", "王菲 - 紅豆", "梁靜茹 Fish Leong【勇氣】", "伍佰 Wu Bai & China Blue【挪威的森林】"]
        for (index, title) in titles.enumerated() {
            if let video = YouTubeVideo(link: "https://youtu.be/demo" + String(format: "%07d", index)) {
                note(video, title: title, channel: nil, bump: true)
            }
        }
    }
    #endif

    private func save() {
        if let data = try? JSONEncoder().encode(songs) { UserDefaults.standard.set(data, forKey: key) }
    }
}

/// What the remote's green screen is doing: which mode, which line is picked, and short messages.
@MainActor
final class RemoteModel: ObservableObject {
    enum Mode: Equatable {
        /// 點歌: search and the song book on one page.
        case search, upNext, sound, player
    }

    /// A short message over the bottom of the screen, like an old remote's display.
    enum Flash: Equatable {
        case level(MixerControl, Double)
        case text(String, String?)
        /// Something that can't be done right now, and why. Nothing was sent to the Mac.
        case hint(String, String?)
    }

    @Published var mode = Mode.search {
        didSet {
            guard mode != oldValue else { return }
            selection = 0
            page = nil
            choosing = nil
            confirmLeave = false
            lyricsTiming = false
        }
    }
    /// 歌詞對時 is open: the lyrics on the green screen, to drag into line with the singing.
    @Published var lyricsTiming = false
    /// A song picked from a list, waiting for 點播 (add to the line) or 插播 (sing now).
    @Published var choosing: Choice? {
        didSet {
            guard choosing != oldValue else { return }
            if oldValue == nil {
                keptSelection = selection
                selection = 0
            } else if choosing == nil {
                selection = keptSelection
            }
        }
    }
    private var keptSelection = 0

    struct Choice: Equatable {
        let title: String
        let channel: String?
        /// Set for YouTube songs, which can wait in line.
        let video: YouTubeVideo?
        /// Set for songs saved on the Mac, which it plays from its own copy.
        let savedID: String?
        /// Set for a song already waiting in line, with its place (0 = next).
        var entry: KaraokeQueue.Entry.ID? = nil
        var place = 0
    }
    @Published var selection = 0
    /// The singer open in the song book, or `RemoteModel.recentPage`.
    @Published var page: String? {
        didSet { if page != oldValue { selection = 0 } }
    }
    @Published private(set) var flash: Flash?
    /// The screen's backlight, on for a while after each press.
    @Published private(set) var lit = true
    /// The little IR light at the top, on for a blink when a key sends something.
    @Published private(set) var sending = false
    @Published var confirmLeave = false
    @Published var searchText = ""
    @Published var codeText = ""

    static let recentPage = "\u{1}recent"
    /// The song book page with the songs saved on the Mac (我的歌曲).
    static let macPage = "\u{1}mac"
    private var dim: Task<Void, Never>?
    private var hide: Task<Void, Never>?
    private var blink: Task<Void, Never>?

    init() { wake() }

    /// A key was pressed: blink the IR light and wake the backlight.
    func press() {
        blink?.cancel()
        sending = true
        blink = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(110))
            if !Task.isCancelled { self?.sending = false }
        }
        wake()
    }

    func wake() {
        if !lit { withAnimation(.easeOut(duration: 0.25)) { lit = true } }
        dim?.cancel()
        dim = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 1.2)) { self?.lit = false }
        }
    }

    /// What a key is for, the first few times it's pressed, then never again.
    func teach(_ key: String, _ title: String, _ detail: String) {
        let defaultsKey = "RemoteHint." + key
        let seen = UserDefaults.standard.integer(forKey: defaultsKey)
        guard seen < 3 else { return }
        UserDefaults.standard.set(seen + 1, forKey: defaultsKey)
        show(.text(title, detail), seconds: 2.6)
    }

    func show(_ flash: Flash, seconds: Double = 1.8) {
        self.flash = flash
        hide?.cancel()
        hide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.flash = nil }
        }
    }
}

/// Rubber-key clicks you can feel.
@MainActor
enum KeyFeel {
    private static let tap = UIImpactFeedbackGenerator(style: .light)
    private static let thunk = UIImpactFeedbackGenerator(style: .rigid)

    static func key() { tap.impactOccurred(intensity: 0.75) }
    static func switchClick() { thunk.impactOccurred(intensity: 0.9) }
    private static let select = UISelectionFeedbackGenerator()
    /// A light tick, like a wheel passing a notch.
    static func tick() { select.selectionChanged() }
}
