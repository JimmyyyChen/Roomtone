import AVFoundation
import SwiftUI

/// Subtitles or lyrics saved next to a local track: `Song.vtt`, `Song.zh-TW.vtt`, `Song.srt` or `Song.lrc`.
/// YouTube downloads save their subtitles this way, and lyrics found online are saved as `Song.lrc`.
/// Each set of lyrics can be shifted earlier or later; online lyrics are shifted to match the singing by themselves.
@MainActor
final class LyricsStore: ObservableObject {
    struct Cue: Equatable, Sendable {
        let start: Double
        let end: Double
        let text: String
    }

    struct Track: Identifiable, Equatable {
        let id: String
        let language: String
        let name: String
        let cues: [Cue]
    }

    @Published private(set) var tracks: [Track] = []
    @Published var selected: Track.ID?
    /// Whether lyrics show over the video. Stays the same for the next songs and after quitting.
    @Published var shown: Bool = UserDefaults.standard.object(forKey: "ShowLyrics") as? Bool ?? true {
        didSet { UserDefaults.standard.set(shown, forKey: "ShowLyrics") }
    }
    /// Seconds each set of lyrics shows later than written; negative shows them earlier.
    @Published private(set) var offsets: [Track.ID: Double] = [:]
    private var preferred: Track.ID?
    private var folder: URL?
    private var aligning: Set<String> = []

    static let fileTypes: Set<String> = ["vtt", "srt", "lrc"]

    func load(for file: URL) {
        folder = file.deletingLastPathComponent()
        let stem = file.deletingPathExtension().lastPathComponent
        let items = (try? FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(),
                                                                  includingPropertiesForKeys: nil)) ?? []
        tracks = items
            .filter { Self.fileTypes.contains($0.pathExtension.lowercased()) }
            .compactMap { item -> Track? in
                let name = item.deletingPathExtension().lastPathComponent
                let language: String
                if name == stem {
                    language = ""
                } else if name.hasPrefix(stem + ".") {
                    language = String(name.dropFirst(stem.count + 1))
                } else {
                    return nil
                }
                guard let text = try? String(contentsOf: item, encoding: .utf8) else { return nil }
                let cues = item.pathExtension.lowercased() == "lrc" ? Self.parseLRC(text) : Self.parseCues(text)
                guard !cues.isEmpty else { return nil }
                let label = language.isEmpty ? "Lyrics" : Self.displayName(language)
                return Track(id: item.lastPathComponent, language: language, name: label, cues: cues)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        offsets = Dictionary(uniqueKeysWithValues: tracks.compactMap { track in
            (UserDefaults.standard.object(forKey: offsetKey(track.id)) as? Double).map { (track.id, $0) }
        })
        // Keep the language picked for the last song when this one has it too. Otherwise prefer subtitles in the
        // song's own language, then lyrics in the song's own words, over translations.
        let previous = preferred.flatMap { language in tracks.first { $0.language == language } }
        let script = Self.script(of: stem)
        let native = tracks.first { !$0.language.isEmpty && $0.language.lowercased().hasPrefix(script) }
        let plain = tracks.first { $0.language.isEmpty }
        selected = (previous ?? native ?? plain ?? tracks.first)?.id
    }

    /// The language a title is most likely sung in, as a language code prefix.
    private static func script(of title: String) -> String {
        if title.unicodeScalars.contains(where: { (0x3040...0x30FF).contains($0.value) }) { return "ja" }
        if title.unicodeScalars.contains(where: { (0xAC00...0xD7AF).contains($0.value) }) { return "ko" }
        if title.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) { return "zh" }
        return "en"
    }

    // MARK: Timing

    private func offsetKey(_ id: Track.ID) -> String {
        "LyricsOffset." + (folder?.path(percentEncoded: false) ?? "") + "/" + id
    }

    /// The shift of the lyrics showing now.
    var offset: Double { selected.flatMap { offsets[$0] } ?? 0 }

    /// Shows the lyrics earlier (negative) or later (positive), and remembers it for this song.
    func nudge(_ seconds: Double) {
        guard let id = selected else { return }
        setOffset(((offset + seconds) * 10).rounded() / 10, for: id)
    }

    func resetTiming() {
        guard let id = selected else { return }
        setOffset(0, for: id)
    }

    private func setOffset(_ value: Double, for id: Track.ID) {
        offsets[id] = value
        UserDefaults.standard.set(value, forKey: offsetKey(id))
    }

    /// Lines up `.lrc` lyrics that have no timing set yet with the singing in this song's separated voice.
    /// Subtitles that came with the video already match it, so they're left alone.
    func align(vocals: URL) {
        guard folder != nil,
              let track = tracks.first(where: {
                  $0.id.lowercased().hasSuffix(".lrc") && UserDefaults.standard.object(forKey: offsetKey($0.id)) == nil
              }),
              aligning.insert(offsetKey(track.id)).inserted else { return }
        let key = offsetKey(track.id)
        let cues = track.cues
        Task.detached(priority: .utility) { [weak self] in
            let shift = LyricsTiming.offset(cues: cues, vocals: vocals) ?? 0
            await self?.aligned(key: key, shift: shift)
        }
    }

    private func aligned(key: String, shift: Double) {
        aligning.remove(key)
        UserDefaults.standard.set(shift, forKey: key)
        if let track = tracks.first(where: { offsetKey($0.id) == key }) { offsets[track.id] = shift }
    }

    func choose(_ id: Track.ID?) {
        selected = id
        if id != nil { shown = true }
        preferred = tracks.first { $0.id == id }?.language
    }

    var current: Track? { tracks.first { $0.id == selected } }

    /// The line being sung at this time, and the one after it.
    func lines(at time: Double) -> (now: String?, next: String?) {
        guard shown, let cues = current?.cues else { return (nil, nil) }
        let seconds = time - offset
        guard let index = cues.lastIndex(where: { $0.start <= seconds }) else { return (nil, cues.first?.text) }
        let next = cues.indices.contains(index + 1) ? cues[index + 1] : nil
        // Hold a line through a short pause so it doesn't flicker off before the next one.
        let holdsUntil = next.map { $0.start - cues[index].end < 1.5 ? $0.start : cues[index].end } ?? cues[index].end
        return (holdsUntil > seconds ? cues[index].text : nil, next?.text)
    }

    private static func displayName(_ language: String) -> String {
        Locale.current.localizedString(forIdentifier: language) ?? language
    }

    // MARK: Parsing

    /// WebVTT and SubRip. Also cleans up YouTube's rolling captions, where each line repeats in the next cue.
    static func parseCues(_ text: String) -> [Cue] {
        var cues: [Cue] = []
        var lastLine: String?
        let blocks = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let timing = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timing].components(separatedBy: "-->")
            guard parts.count == 2,
                  let start = seconds(parts[0]),
                  let end = seconds(parts[1].split(separator: " ", omittingEmptySubsequences: true).first.map(String.init) ?? ""),
                  end - start > 0.02 else { continue }
            var body = lines[(timing + 1)...].map(clean).filter { !$0.isEmpty }
            if let first = body.first, first == lastLine { body.removeFirst() }
            guard !body.isEmpty else { continue }
            lastLine = body.last
            cues.append(Cue(start: start, end: end, text: body.joined(separator: "\n")))
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// `[mm:ss.xx]` lyrics. Each line lasts until the next one starts.
    static func parseLRC(_ text: String) -> [Cue] {
        var timed: [(Double, String)] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let stamps = line.matches(of: /\[(\d+):(\d{1,2}(?:[.:]\d+)?)\]/)
            guard let last = stamps.last else { continue }
            let words = clean(String(line[last.range.upperBound...]))
            for stamp in stamps {
                guard let minutes = Double(stamp.1),
                      let secs = Double(stamp.2.replacingOccurrences(of: ":", with: ".")) else { continue }
                timed.append((minutes * 60 + secs, words))
            }
        }
        timed.sort { $0.0 < $1.0 }
        return timed.indices.compactMap { index in
            let (start, words) = timed[index]
            guard !words.isEmpty else { return nil }
            let end = timed.indices.contains(index + 1) ? timed[index + 1].0 : start + 6
            return Cue(start: start, end: end, text: words)
        }
    }

    private static func seconds(_ stamp: String) -> Double? {
        let fields = stamp.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(fields.count) else { return nil }
        var total = 0.0
        for field in fields {
            guard let value = Double(field) else { return nil }
            total = total * 60 + value
        }
        return total
    }

    private static func clean(_ line: String) -> String {
        line.replacing(/<[^>]*>/, with: "")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespaces)
    }
}

/// The current line in large type over the stage, with the next line under it.
struct LyricsOverlay: View {
    @ObservedObject var store: LyricsStore
    let position: Double

    var body: some View {
        let lines = store.lines(at: position)
        if store.shown, store.current != nil, lines.now != nil || lines.next != nil {
            VStack(spacing: 6) {
                Text(lines.now ?? " ")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text(lines.next ?? " ")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Palette.ink.opacity(0.55))
            }
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.6)
            .shadow(color: .black.opacity(0.8), radius: 4)
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom))
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(lines.now ?? "")
        }
    }
}

/// Click to show or hide the lyrics. The arrow beside it chooses the language and fixes the timing.
struct LyricsMenu: View {
    @ObservedObject var store: LyricsStore

    var body: some View {
        if !store.tracks.isEmpty {
            Menu {
                if store.tracks.count > 1 {
                    Picker("Language", selection: Binding(get: { store.selected }, set: { store.choose($0) })) {
                        ForEach(store.tracks) { track in
                            Text(track.name).tag(Optional(track.id))
                        }
                    }
                    .pickerStyle(.inline)
                }
                if store.shown, store.current != nil {
                    Divider()
                    Button("Show Lyrics Earlier (0.5 s)") { store.nudge(-0.5) }
                    Button("Show Lyrics Later (0.5 s)") { store.nudge(0.5) }
                    if store.offset != 0 {
                        Button("Reset Timing (\(String(format: "%+.1f", store.offset)) s)") { store.resetTiming() }
                    }
                }
            } label: {
                Label(store.shown ? "Lyrics on" : "Lyrics off",
                      systemImage: store.shown ? "captions.bubble.fill" : "captions.bubble")
            } primaryAction: {
                store.shown.toggle()
            }
            .menuStyle(.button)
            .fixedSize()
            .help(store.shown ? "Hide the lyrics. The arrow chooses the language and timing."
                              : "Show the lyrics. The arrow chooses the language and timing.")
        }
    }
}

// MARK: - Lyrics found online

/// Finds timed lyrics on LRCLIB (lrclib.net), a free lyrics library that needs no key, for songs whose video
/// has none in the song's own words. Found lyrics are saved next to the song as `Song.lrc`, so each song is looked up once.
enum OnlineLyrics {
    private static let notFoundKey = "LyricsNotFound"

    /// No lyrics file saved yet, and not looked up without luck before.
    static func shouldLook(for file: URL) -> Bool {
        let path = file.path(percentEncoded: false)
        return !FileManager.default.fileExists(atPath: lyricsFile(for: file).path(percentEncoded: false))
            && !(UserDefaults.standard.stringArray(forKey: notFoundKey) ?? []).contains(path)
    }

    static func lyricsFile(for file: URL) -> URL {
        file.deletingPathExtension().appendingPathExtension("lrc")
    }

    /// Looks the song up by its video title and saves the best match. Returns whether lyrics were saved.
    static func fetch(for file: URL, title: String) async -> Bool {
        let duration = (try? await AVURLAsset(url: file).load(.duration)).map(CMTimeGetSeconds)
        var reached = false
        for query in queries(for: title) {
            guard let results = await search(query) else { continue }
            reached = true
            if let match = best(results, title: title, duration: duration), let lyrics = match.syncedLyrics {
                let text = "[ti:\(match.trackName)]\n[ar:\(match.artistName)]\n[by:LRCLIB]\n" + lyrics
                return (try? text.write(to: lyricsFile(for: file), atomically: true, encoding: .utf8)) != nil
            }
        }
        // Only a real "not there" is remembered; a dropped connection tries again next time.
        if reached {
            let list = UserDefaults.standard.stringArray(forKey: notFoundKey) ?? []
            UserDefaults.standard.set(list + [file.path(percentEncoded: false)], forKey: notFoundKey)
        }
        return false
    }

    /// Searches to try, best first. LRCLIB finds nothing when extra words like "Official Music Video" are left in,
    /// so these keep just the song's name and the singer.
    static func queries(for title: String) -> [String] {
        func tidy(_ text: String) -> String {
            var text = text.replacingOccurrences(
                of: #"\b(official\s+(music\s+)?video|official\s+lyrics?\s+video|official\s+mv|official\s+audio|music\s+video|lyrics?\s+video|lyrics?|m/v|mv|hd|4k)\b"#,
                with: " ", options: [.regularExpression, .caseInsensitive])
            for word in ["官方完整版", "官方高畫質", "官方高画质", "官方版", "官方", "完整版", "高畫質", "高画质", "動態歌詞", "动态歌词", "歌詞版", "歌词版"] {
                text = text.replacingOccurrences(of: word, with: " ")
            }
            text = text.replacingOccurrences(of: #"[【】\[\]()（）「」『』《》〈〉<>|｜\-–—_/:："'“”‘’]"#, with: " ", options: .regularExpression)
            return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var found: [String] = []
        // Notes in parentheses or square brackets, like "(Official Video)" or "（電影主題曲）", only get in the way.
        let plain = title.replacingOccurrences(of: #"[(（\[][^)）\]]*[)）\]]"#, with: " ", options: .regularExpression)
        // A name in 【】《》「」 is usually the song, and the words before it the singer.
        if let match = plain.firstMatch(of: /[【《「『〈](.+?)[】》」』〉]/) {
            let name = tidy(String(match.1))
            let singer = tidy(String(plain[..<match.range.lowerBound]))
            if !name.isEmpty { found.append(singer.isEmpty ? name : name + " " + singer) }
            found.append(tidy(plain))
            found.append(name)
        } else {
            found.append(tidy(plain))
        }
        // Titles often add an English name after the Chinese one ("愛人錯過 Somewhere in time"), which the
        // library doesn't have, so also try the Chinese, Japanese or Korean words alone.
        let native = found.map { query in
            query.split(separator: " ")
                .filter { $0.unicodeScalars.contains { (0x3040...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) } }
                .joined(separator: " ")
        }
        var seen = Set<String>()
        return (found.prefix(1) + native.prefix(1) + found.dropFirst() + native.dropFirst())
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    struct Match: Decodable {
        let trackName: String
        let artistName: String
        let duration: Double?
        let syncedLyrics: String?
    }

    private static func search(_ query: String) async -> [Match]? {
        var url = URLComponents(string: "https://lrclib.net/api/search")!
        url.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let address = url.url else { return nil }
        var request = URLRequest(url: address, timeoutInterval: 12)
        request.setValue("Roomtone (karaoke app)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode([Match].self, from: data)
    }

    /// The timed result whose song name and singer both appear in the title, closest in length to the video.
    static func best(_ results: [Match], title: String, duration: Double?) -> Match? {
        let folded = fold(title)
        let fitting = results.filter { result in
            guard result.syncedLyrics?.isEmpty == false else { return false }
            let names = result.trackName.components(separatedBy: " - ")
                .map { fold($0.replacingOccurrences(of: #"[(（][^)）]*[)）]"#, with: "", options: .regularExpression)) }
                .filter { !$0.isEmpty }
            let singers = result.artistName
                .split(whereSeparator: { ",&/;、()（）".contains($0) || $0.isWhitespace })
                .map { fold(String($0)) }
                .filter { $0.count >= 2 }
            return names.contains { folded.contains($0) } && singers.contains { folded.contains($0) }
        }
        guard let duration else { return fitting.first }
        return fitting.min { abs(($0.duration ?? 0) - duration) < abs(($1.duration ?? 0) - duration) }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }
}

/// Finds how far to shift lyrics so they line up with the singing in a video, whose intro is often longer
/// than the album version the lyrics were timed to.
enum LyricsTiming {
    /// Lines that credit the writers, not sung, which LRCLIB lyrics often start with.
    private static let credits = /作詞|作词|作曲|編曲|编曲|監製|监制|製作|制作|詞：|词：|曲：|(?i)lyrics by|composed by|producer/

    /// Seconds to show the lyrics later (or earlier, if negative). It compares when the separated voice is loud
    /// with when lines are sung, ten times a second, and picks the shift where they match best.
    static func offset(cues: [LyricsStore.Cue], vocals: URL) -> Double? {
        guard let envelope = loudness(of: vocals), envelope.count > 100 else { return nil }
        let sung = cues.filter { $0.text.firstMatch(of: credits) == nil }
        guard sung.count >= 4 else { return nil }

        // How loud the voice is, from 0 to 1 against its loud parts, centered so silence counts against a match.
        let sorted = envelope.sorted()
        let loud = max(sorted[Int(Double(sorted.count - 1) * 0.9)], 1e-6)
        let level = envelope.map { min(1, $0 / loud) }
        let mean = level.reduce(0, +) / Float(level.count)
        var sums = [Float](repeating: 0, count: level.count + 1)
        for (index, value) in level.enumerated() { sums[index + 1] = sums[index] + value - mean }
        // Time before or after the song counts as silence, so pushing lines off either end doesn't look like a match.
        func total(_ from: Int, _ to: Int) -> Float {
            let a = min(max(from, 0), level.count), b = min(max(to, 0), level.count)
            let inside = b > a ? sums[b] - sums[a] : 0
            return inside - mean * Float((to - from) - max(0, b - a))
        }

        // Each line is sung for up to 4 seconds from its start.
        let spans = sung.enumerated().map { index, cue -> (Int, Int) in
            let next = index + 1 < sung.count ? sung[index + 1].start : cue.start + 4
            return (Int(cue.start * 10), Int(min(next, cue.start + 4) * 10))
        }
        func score(_ shift: Int) -> Float { spans.reduce(0) { $0 + total($1.0 + shift, $1.1 + shift) } }

        // Songs repeat, so a shift by a whole verse can also fit. Small shifts are far more likely, so bigger ones
        // must fit clearly better to win.
        func weighted(_ shift: Int) -> Float { score(shift) - Float(abs(shift)) * 0.05 }
        var bestShift = 0
        var bestScore = weighted(0)
        for shift in -200...900 where shift != 0 {
            let value = weighted(shift)
            if value > bestScore {
                bestScore = value
                bestShift = shift
            }
        }
        // Keep the lyrics as they are unless another shift is clearly better (by about a second of singing).
        if bestScore - weighted(0) <= 5 { bestShift = 0 }

        // That finds the right part of the song, but leans toward the loud middle of each line. Lines start where
        // the voice rises after a pause, so line up those rises within three seconds of it.
        let rise = level.indices.map { index -> Float in
            let before = level[max(0, index - 6)..<index].min() ?? 0
            let after = level[index..<min(level.count, index + 3)].max() ?? 0
            return max(0, after - before)
        }
        func onsets(_ shift: Int) -> Float {
            sung.reduce(0) { total, cue in
                let frame = Int((cue.start * 10).rounded()) + shift
                return total + (rise.indices.contains(frame) ? rise[frame] : 0)
            }
        }
        var refined = bestShift
        var refinedScore = onsets(bestShift)
        for shift in (bestShift - 30)...(bestShift + 30) {
            let value = onsets(shift)
            if value > refinedScore + 0.01 {
                refinedScore = value
                refined = shift
            }
        }
        // Show each line a moment before it's sung, so there's time to read it.
        return (Double(refined) - 3).rounded() / 10
    }

    /// The voice's loudness ten times a second.
    private static func loudness(of url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let hop = max(1, Int(format.sampleRate / 10))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(hop * 100)) else { return nil }
        var envelope: [Float] = []
        while file.framePosition < file.length {
            do { try file.read(into: buffer) } catch { break }
            let count = Int(buffer.frameLength)
            guard count > 0, let channels = buffer.floatChannelData else { break }
            let channelCount = Int(format.channelCount)
            var start = 0
            while start + hop <= count {
                var power: Float = 0
                for channel in 0..<channelCount {
                    let samples = channels[channel]
                    for index in start..<(start + hop) { power += samples[index] * samples[index] }
                }
                envelope.append((power / Float(hop * channelCount)).squareRoot())
                start += hop
            }
        }
        return envelope
    }
}
