import Foundation

/// A song someone likes in Apple Music or Spotify. Roomtone doesn't play it from there: picking it
/// searches YouTube for the MV, like typing its name.
struct FavoriteSong: Codable, Identifiable, Equatable {
    enum Source: String, Codable {
        case appleMusic = "a"
        case spotify = "s"
    }

    let id: String
    let title: String
    let artist: String
    let source: Source

    init(title: String, artist: String, source: Source) {
        // Long names are cut so a page of songs fits in one datagram, counting JSON's escapes.
        var title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        while Self.jsonSize(title) > 90 { title.removeLast() }
        while Self.jsonSize(artist) > 48 { artist.removeLast() }
        self.title = title
        self.artist = artist
        self.source = source
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in (source.rawValue + "|" + artist.lowercased() + "|" + title.lowercased()).utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        id = source.rawValue + String(hash, radix: 36)
    }

    private enum CodingKeys: String, CodingKey {
        case id = "i", title = "t", artist = "a", source = "s"
    }

    /// What to search YouTube for: the singer and the song's name, without "(Remastered)", "- Live" and the like.
    var searchText: String {
        var name = title
        for (open, close) in [("(", ")"), ("[", "]"), ("（", "）"), ("【", "】")] {
            while let start = name.range(of: open), let end = name.range(of: close, range: start.upperBound..<name.endIndex) {
                name.removeSubrange(start.lowerBound..<end.upperBound)
            }
        }
        if let dash = name.range(of: " - ") { name = String(name[..<dash.lowerBound]) }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = title }
        return artist.isEmpty ? name : artist + " " + name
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

/// One datagram's worth of the Mac's Apple Music and Spotify favorites.
struct FavoritesPage: Codable {
    static let pageSize = 4
    /// The phone gets at most this many from each service, to keep the network quiet for the mic.
    static let limitPerSource = 100
    let songs: [FavoriteSong]
    let offset: Int
    let total: Int
    /// The Client ID of the room's Spotify app, so a friend can sign in to their own Spotify on the phone.
    var spotifyClientID: String?

    static func pages(for songs: [FavoriteSong], spotifyClientID: String?) -> [Self] {
        stride(from: 0, to: max(1, songs.count), by: pageSize).map { offset in
            Self(songs: Array(songs.dropFirst(offset).prefix(pageSize)), offset: offset, total: songs.count,
                 spotifyClientID: spotifyClientID)
        }
    }
}

struct FavoritesReceiver {
    private var revision: UInt32?
    private var pages: [Int: [FavoriteSong]] = [:]

    /// The whole list, once every page of the newest revision has come in.
    mutating func receive(_ page: FavoritesPage, revision: UInt32) -> [FavoriteSong]? {
        let size = FavoritesPage.pageSize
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
