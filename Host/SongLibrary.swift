import AppKit
import CryptoKit
import SwiftUI

/// A song saved on this Mac: a YouTube song you saved, a file you added, or one of the examples.
struct SavedSong: Identifiable, Equatable {
    let id: String
    let title: String
    /// The video or audio file.
    let file: URL
    /// Set for songs saved from YouTube, so they can go in Up next and play on request from the iPhone.
    let video: YouTubeVideo?
    let added: Date
    let isExample: Bool

    /// The sound that plays and that karaoke versions are made from, if it's been prepared.
    /// For a video it's an M4A copy of its sound; for an audio file it's the file itself.
    var preparedAudio: URL? {
        ["mp4", "mov", "m4v"].contains(file.pathExtension.lowercased()) ? VideoAudio.existingAudioFile(for: file) : file
    }
}

extension SavedSong {
    /// The id the phone uses for this song: the YouTube video's id, or a short code made from the file.
    var phoneID: String {
        if let video { return video.id }
        return "f" + String(SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined().prefix(12))
    }

    /// Its 歌號, the same one the phone shows.
    var number: String { SongNumber.of(phoneID) }

    /// Whether the file has a picture, so it can play on the TV while nobody sings (公播).
    var hasPicture: Bool { ["mp4", "mov", "m4v"].contains(file.pathExtension.lowercased()) }

    /// This song as the phone's song book shows it.
    @MainActor var forPhone: LibrarySong {
        let backing: Bool = {
            if BackingTracks.isBacking(self) { return true }
            guard let audio = preparedAudio else { return false }
            return VocalRemover.shared.isReady(.demucs, for: audio) || VocalRemover.shared.isReady(.roformer, for: audio)
        }()
        return LibrarySong(id: phoneID, title: title, video: video, backing: backing)
    }
}

/// Videos picked with "Find a 伴奏 version". Roomtone plays them as they are, without removing the singer.
enum BackingTracks {
    private static let key = "BackingTrackVideos"

    static func mark(_ video: YouTubeVideo) {
        var ids = UserDefaults.standard.stringArray(forKey: key) ?? []
        guard !ids.contains(video.id) else { return }
        ids.append(video.id)
        UserDefaults.standard.set(ids, forKey: key)
    }

    /// Whether a song is already a backing track: one picked as a 伴奏 version, a built-in one, or a title that says so.
    static func isBacking(_ video: YouTubeVideo?, title: String) -> Bool {
        if let video, UserDefaults.standard.stringArray(forKey: key)?.contains(video.id) == true { return true }
        return KaraokeTrack.isBackingTrack(video, title: title)
    }

    static func isBacking(_ song: SavedSong) -> Bool { isBacking(song.video, title: song.title) }
}

/// My songs: everything saved on this Mac, kept between launches.
/// YouTube songs live in Movies › Roomtone; added files stay where they are and are listed in a small file.
@MainActor
final class SongLibrary: ObservableObject {
    @Published private(set) var songs: [SavedSong] = []
    /// Songs saved since Roomtone opened, marked New in the list.
    @Published private(set) var fresh: Set<SavedSong.ID> = []

    private struct AddedFile: Codable {
        let path: String
        let added: Date
    }

    private static var addedList: URL {
        URL.applicationSupportDirectory.appending(path: "Roomtone/AddedSongs.json")
    }

    /// Songs that come with the app and were removed from My songs. Their files stay in the app.
    private static let hiddenExamplesKey = "HiddenExampleSongs"

    /// Two music videos bundled with the app. They show like any other song.
    private static let examples = ["我是機車少女 - Last Summer (月亮惹的禍)", "海豚刑警 - 安平之光"]
        .compactMap { Bundle.main.url(forResource: $0, withExtension: "mp4") }

    /// How many times each song was sung from My songs, by its phone id, for 熱門點播.
    @Published private(set) var plays: [String: Int] = UserDefaults.standard.dictionary(forKey: "SongPlays") as? [String: Int] ?? [:]

    init() {
        reload()
    }

    func notePlayed(_ song: SavedSong) {
        plays[song.phoneID, default: 0] += 1
        UserDefaults.standard.set(plays, forKey: "SongPlays")
    }

    /// 熱門點播: the most-sung songs, then the newest.
    func top(_ count: Int) -> [SavedSong] {
        Array(songs.enumerated().sorted { a, b in
            let x = plays[a.element.phoneID] ?? 0, y = plays[b.element.phoneID] ?? 0
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element).prefix(count))
    }

    /// The song with this 歌號, if there is one.
    func song(number: String) -> SavedSong? {
        songs.first { $0.number == number }
    }

    func reload() {
        let manager = FileManager.default
        var found: [SavedSong] = []

        let folders = (try? manager.contentsOfDirectory(at: VideoDownloader.folder, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            guard let video = YouTubeVideo(link: "https://youtu.be/" + folder.lastPathComponent),
                  let file = VideoDownloader.existingFile(for: video) else { continue }
            found.append(SavedSong(id: "yt:" + video.id, title: file.deletingPathExtension().lastPathComponent,
                                   file: file, video: video, added: Self.date(of: file), isExample: false))
        }

        for item in addedFiles() {
            let file = URL(filePath: item.path)
            guard manager.fileExists(atPath: item.path), !found.contains(where: { $0.file == file }) else { continue }
            found.append(SavedSong(id: "file:" + item.path, title: file.deletingPathExtension().lastPathComponent,
                                   file: file, video: nil, added: item.added, isExample: false))
        }
        let hidden = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenExamplesKey) ?? [])
        for file in Self.examples where !hidden.contains("example:" + file.lastPathComponent) {
            found.append(SavedSong(id: "example:" + file.lastPathComponent, title: file.deletingPathExtension().lastPathComponent,
                                   file: file, video: nil, added: Self.date(of: file), isExample: true))
        }
        found.sort { $0.added > $1.added }
        if found != songs { songs = found }
    }

    func markFresh(_ video: YouTubeVideo) {
        fresh.insert("yt:" + video.id)
    }

    func song(for video: YouTubeVideo) -> SavedSong? {
        songs.first { $0.video == video }
    }

    func song(for entry: KaraokeQueue.Entry) -> SavedSong? {
        if let video = entry.video { return song(for: video) }
        guard let id = entry.savedID else { return nil }
        return songs.first { $0.phoneID == id }
    }

    func song(for file: URL) -> SavedSong? {
        songs.first { $0.file.standardizedFileURL == file.standardizedFileURL }
    }

    /// Adds a file from Finder. Returns its entry so it can play right away.
    @discardableResult
    func add(_ file: URL) -> SavedSong? {
        if let existing = song(for: file) { return existing }
        var list = addedFiles()
        list.append(AddedFile(path: file.standardizedFileURL.path(percentEncoded: false), added: Date()))
        save(list)
        reload()
        return song(for: file)
    }

    /// Takes a song off My songs and deletes it for good, not to the Trash: a saved YouTube song's folder,
    /// and what Roomtone made from any song (its sound copy and karaoke versions). An added file stays where it is.
    func remove(_ song: SavedSong) {
        // Work these out before anything moves: they're named after the files as they are now.
        let audio = song.preparedAudio
        var made: [URL] = []
        if ["mp4", "mov", "m4v"].contains(song.file.pathExtension.lowercased()) {
            made.append(VideoAudio.audioURL(for: song.file).deletingLastPathComponent())
        }
        if let audio {
            VocalRemover.shared.forget(audio)
            if let stems = VocalRemover.songFolder(for: audio) { made.append(stems) }
        }
        if song.video != nil {
            // Only a folder inside Movies › Roomtone, never the whole folder or anything outside it.
            func path(_ url: URL) -> String {
                var text = url.standardizedFileURL.path(percentEncoded: false)
                while text.count > 1, text.hasSuffix("/") { text.removeLast() }
                return text
            }
            let folder = song.file.deletingLastPathComponent()
            if path(folder.deletingLastPathComponent()) == path(VideoDownloader.folder) { made.append(folder) }
        }
        for url in made where FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            try? FileManager.default.removeItem(at: url)
        }
        if song.video != nil {
            // Its folder is gone, so it drops off the list below.
        } else if song.isExample {
            let hidden = UserDefaults.standard.stringArray(forKey: Self.hiddenExamplesKey) ?? []
            UserDefaults.standard.set(hidden + [song.id], forKey: Self.hiddenExamplesKey)
        } else {
            save(addedFiles().filter { $0.path != song.file.standardizedFileURL.path(percentEncoded: false) })
        }
        reload()
    }

    func matches(_ query: String) -> [SavedSong] {
        let typed = query.trimmingCharacters(in: .whitespaces)
        if SongNumber.isNumber(typed) { return songs.filter { $0.number == typed } }
        let words = Self.fold(query).split(separator: " ")
        guard !words.isEmpty else { return [] }
        return songs.filter { song in
            let title = Self.fold(song.title)
            return words.allSatisfy { title.contains($0) }
        }
    }

    private func addedFiles() -> [AddedFile] {
        guard let data = try? Data(contentsOf: Self.addedList) else { return [] }
        return (try? JSONDecoder().decode([AddedFile].self, from: data)) ?? []
    }

    private func save(_ list: [AddedFile]) {
        let manager = FileManager.default
        try? manager.createDirectory(at: Self.addedList.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(list).write(to: Self.addedList, options: .atomic)
    }

    private static func date(of file: URL) -> Date {
        let values = try? file.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return values?.creationDate ?? values?.contentModificationDate ?? .distantPast
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
}

// MARK: - Song list

/// The left column: what's playing, what's next, and every saved song.
struct SongSidebar: View {
    @ObservedObject var room: RoomHost
    @ObservedObject var library: SongLibrary
    @ObservedObject var downloader: VideoDownloader
    @ObservedObject private var remover = VocalRemover.shared
    let nowPlayingTitle: String?
    let nowPlayingSaved: Bool
    let play: (SavedSong) -> Void
    let addFile: () -> Void
    @State private var removing: SavedSong?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            upNext
                .padding(.horizontal, 16)
                .padding(.top, 18)
                .padding(.bottom, 14)
            Divider().overlay(Palette.ink.opacity(0.10))
            mySongs
        }
        .confirmationDialog("Remove \(removing?.title ?? "this song") from My songs?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { song in
            Button("Remove", role: .destructive) { library.remove(song) }
        } message: { song in
            Text(song.video != nil
                 ? "The saved video, its lyrics and karaoke versions are deleted for good. This can't be undone."
                 : "Its karaoke versions are deleted. The file stays where it is on your Mac.")
        }
    }

    // MARK: Up next

    private var upNext: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("Up next")
                Spacer()
                Button {
                    if let next = room.songs.upcoming.first { room.advanceSong(expected: next.id) }
                } label: {
                    Label(room.songs.current == nil ? "Play first" : "Next song",
                          systemImage: room.songs.current == nil ? "play.fill" : "forward.end.fill")
                }
                .buttonStyle(RoomButton(filled: true))
                .disabled(room.songs.upcoming.isEmpty)
            }
            if let title = nowPlayingTitle {
                HStack(spacing: 8) {
                    Image(systemName: "waveform").foregroundStyle(Palette.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(nowPlayingSaved ? "Now playing" : "Getting ready")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.muted)
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            }
            if room.songs.upcoming.isEmpty {
                Text("Add songs with + in search or My songs. Friends can add songs from Roomtone Mic.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(Array(room.songs.upcoming.enumerated()), id: \.element.id) { index, entry in
                            upNextRow(entry, number: index + 1)
                        }
                    }
                }
                .frame(height: min(CGFloat(room.songs.upcoming.count) * 44, 190))
            }
        }
    }

    /// A waiting song in a few words: downloading, then making its instrumental, then ready.
    private func karaokeStatus(_ entry: KaraokeQueue.Entry, song: SavedSong?) -> (text: String, ready: Bool) {
        guard let song else {
            guard let video = entry.video else { return ("File unavailable", false) }
            guard let item = downloader.download(for: video) else { return ("Waiting to download", false) }
            switch item.state {
            case .waiting, .starting: return ("Waiting to download", false)
            case .saving, .finishing: return ("Downloading · \(Int(item.progress * 100))%", false)
            case .failed: return ("Couldn’t download", false)
            }
        }
        guard !BackingTracks.isBacking(song), VocalRemover.isInstalled, let audio = song.preparedAudio else { return ("Ready", true) }
        if remover.isReady(.demucs, for: audio) || remover.isReady(.roformer, for: audio) { return ("Ready", true) }
        if let running = remover.running, running.source == audio {
            return ("Ready · making instrumental \(Int(remover.progress * 100))%", true)
        }
        if remover.failure(.demucs, for: audio) != nil { return ("Ready · no instrumental", true) }
        return ("Ready · instrumental waiting", true)
    }

    private func upNextRow(_ entry: KaraokeQueue.Entry, number: Int) -> some View {
        let status = karaokeStatus(entry, song: library.song(for: entry))
        let title = room.songTitle(entry) ?? ""
        return HStack(spacing: 8) {
            Text("\(number)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Palette.muted)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13)).lineLimit(1)
                Text(status.text)
                    .font(.system(size: 11))
                    .foregroundStyle(status.ready ? Palette.green : Palette.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                room.removeSong(entry.id)
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.muted)
            .help("Take off Up next")
            .accessibilityLabel("Remove \(title) from Up next")
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
    }

    // MARK: My songs

    private var mySongs: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("My songs")
                Text("\(library.songs.count)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                Spacer()
                Button {
                    addFile()
                } label: {
                    Label("Add file", systemImage: "plus")
                }
                .buttonStyle(RoomButton())
                .help("Add a song file or music video from your Mac")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            if !downloader.downloads.isEmpty {
                Text(savingSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 16)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(downloader.downloads) { item in
                        downloadRow(item)
                    }
                    ForEach(library.songs) { song in
                        songRow(song)
                    }
                    if library.songs.isEmpty {
                        Text("Songs you save from YouTube or add from your Mac stay here between launches, ready for key changes and karaoke versions.")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.muted)
                            .padding(10)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
        }
    }

    private func songRow(_ song: SavedSong) -> some View {
        let audio = song.preparedAudio
        let fast = audio.map { remover.isReady(.demucs, for: $0) } ?? false
        let best = audio.map { remover.isReady(.roformer, for: $0) } ?? false
        let work = audio.flatMap(workLabel)
        return Button {
            play(song)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: ["mp4", "mov", "m4v"].contains(song.file.pathExtension.lowercased()) ? "film" : "music.note")
                    .foregroundStyle(Palette.muted)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title).font(.system(size: 13)).lineLimit(2).multilineTextAlignment(.leading)
                    HStack(spacing: 5) {
                        if library.fresh.contains(song.id) { tag("New", Palette.green) }
                        if let work { tag(work, Palette.accent) }
                        if fast { tag("Fast ✓", Palette.green) }
                        if best { tag("Best ✓", Palette.green) }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 7)
            .padding(.leading, 6)
            .padding(.trailing, song.video == nil ? 6 : 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Play now")
        .contextMenu {
            Button("Play Now") { play(song) }
            if let video = song.video {
                Button("Add to Up Next") { room.addSong(KaraokeTrack(video: video)) }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([song.file]) }
            Divider()
            Button("Remove from My Songs…") { removing = song }
        }
        .overlay(alignment: .trailing) {
            if let video = song.video {
                Button {
                    room.addSong(KaraokeTrack(video: video))
                } label: {
                    Image(systemName: "text.badge.plus")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.accent)
                .padding(.trailing, 8)
                .help("Add to Up next")
                .accessibilityLabel("Add \(song.title) to Up next")
            }
        }
    }

    /// What's saving: how many now, how many waiting, and why only one at a time.
    private var savingSummary: String {
        let items = downloader.downloads
        let active = items.filter(\.isActive).count
        let waiting = items.filter { $0.state == .waiting }.count
        let failed = items.filter(\.isFailed).count
        var parts: [String] = []
        if active > 0 { parts.append("Saving \(active)") }
        if waiting > 0 { parts.append("\(waiting) waiting") }
        if failed > 0 { parts.append("\(failed) didn’t save") }
        var text = parts.joined(separator: " · ")
        if waiting > 0 {
            text += downloader.streaming
                ? ". One at a time while YouTube plays, so the video doesn’t stall."
                : ". \(downloader.limit) at a time. Up next songs go first."
        }
        return text
    }

    private func downloadRow(_ item: VideoDownloader.Download) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Group {
                switch item.state {
                case .starting:
                    ProgressView().controlSize(.mini)
                case .saving, .finishing:
                    ProgressView(value: item.progress)
                        .progressViewStyle(.circular)
                        .controlSize(.mini)
                case .waiting:
                    Image(systemName: "clock").foregroundStyle(Palette.muted)
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.accent)
                }
            }
            .frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.system(size: 13)).lineLimit(2)
                Text(downloadDetail(item))
                    .font(.system(size: 11))
                    .foregroundStyle(item.isFailed ? Palette.accent : Palette.muted)
                    .lineLimit(item.isFailed ? 4 : 1)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if item.isFailed {
                    Button("Try again") { downloader.save(item.video) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                }
            }
            Spacer(minLength: 0)
            Button {
                downloader.cancel(item.video)
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.muted)
            .help(item.isFailed ? "Take off the list" : "Stop saving this song")
            .accessibilityLabel(item.isFailed ? "Dismiss \(item.title)" : "Stop saving \(item.title)")
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 6)
        .contextMenu {
            Button("Copy Terminal Command") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(VideoDownloader.terminalCommand(for: item.video), forType: .string)
            }
        }
    }

    private func downloadDetail(_ item: VideoDownloader.Download) -> String {
        switch item.state {
        case .starting: return "Getting ready…"
        case .saving: return "Saving · \(Int(item.progress * 100))%"
        case .finishing: return "Finishing…"
        case .waiting: return downloader.place(of: item.video).map { $0 == 1 ? "Next to save" : "Waiting · \($0) in line" } ?? "Waiting"
        case .failed(let message): return message
        }
    }

    /// What the vocal remover is doing for this song: making, paused or waiting.
    private func workLabel(_ audio: URL) -> String? {
        func name(_ version: VocalVersion) -> String { version == .demucs ? "Fast" : "Best" }
        if let job = remover.running, job.source == audio {
            return "Making \(name(job.version)) · \(Int(remover.progress * 100))%"
        }
        if let (job, done) = remover.paused.first(where: { $0.key.source == audio }) {
            return "\(name(job.version)) paused · \(Int(done * 100))%"
        }
        if let job = remover.waiting.first(where: { $0.source == audio }) {
            return "\(name(job.version)) waiting"
        }
        return nil
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 17, weight: .semibold, design: .serif))
    }
}
