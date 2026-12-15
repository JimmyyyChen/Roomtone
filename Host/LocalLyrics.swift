import SwiftUI

/// Subtitles or lyrics saved next to a local track: `Song.vtt`, `Song.zh-TW.vtt`, `Song.srt` or `Song.lrc`.
/// YouTube downloads save their subtitles this way.
@MainActor
final class LyricsStore: ObservableObject {
    struct Cue: Equatable {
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
    private var preferred: Track.ID?

    static let fileTypes: Set<String> = ["vtt", "srt", "lrc"]

    func load(for file: URL) {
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
                let label = language.isEmpty ? "Lyrics · " + item.pathExtension.uppercased() : Self.displayName(language)
                return Track(id: item.lastPathComponent, language: language, name: label, cues: cues)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // Keep the language picked for the last song when this one has it too.
        let previous = tracks.first { $0.language == preferred }
        selected = (previous ?? tracks.first)?.id
    }

    func choose(_ id: Track.ID?) {
        selected = id
        preferred = tracks.first { $0.id == id }?.language
    }

    var current: Track? { tracks.first { $0.id == selected } }

    /// The line being sung at this time, and the one after it.
    func lines(at seconds: Double) -> (now: String?, next: String?) {
        guard let cues = current?.cues else { return (nil, nil) }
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
        if store.current != nil, lines.now != nil || lines.next != nil {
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

/// Chooses which saved subtitles to show, or none.
struct LyricsMenu: View {
    @ObservedObject var store: LyricsStore

    var body: some View {
        if !store.tracks.isEmpty {
            Menu {
                Button("Off") { store.choose(nil) }
                ForEach(store.tracks) { track in
                    Button(track.name) { store.choose(track.id) }
                }
            } label: {
                Label(store.current?.name ?? "Lyrics off", systemImage: "captions.bubble")
            }
            .menuStyle(.button)
            .fixedSize()
            .help("Lyrics saved with this track")
        }
    }
}
