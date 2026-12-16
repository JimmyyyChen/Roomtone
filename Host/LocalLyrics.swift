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
    /// How big the lyrics are drawn, 1 = normal. Stays the same for the next songs and after quitting.
    @Published var size: Double = UserDefaults.standard.object(forKey: "LyricsSize") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(size, forKey: "LyricsSize") }
    }
    static let sizeRange: ClosedRange<Double> = 0.6...2.0

    /// Makes the lyrics one step bigger (`steps` > 0) or smaller.
    func resize(_ steps: Int) {
        size = min(Self.sizeRange.upperBound, max(Self.sizeRange.lowerBound, ((size + Double(steps) * 0.1) * 10).rounded() / 10))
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

    /// Sets the shift of the lyrics showing now, to a tenth of a second, and remembers it for this song.
    func setTiming(_ seconds: Double) {
        guard let id = selected else { return }
        setOffset((seconds * 10).rounded() / 10, for: id)
    }

    /// When each line of the lyrics showing now starts, in the lyrics' own time.
    var starts: [Double] { current?.cues.map(\.start) ?? [] }

    /// A short name for the lyrics showing now, the same each time for the same lyrics.
    var sheetID: String? {
        guard let track = current else { return nil }
        // FNV-1a, so it stays the same between launches.
        var hash: UInt32 = 2_166_136_261
        for byte in (offsetKey(track.id) + "#\(track.cues.count)").utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return String(hash, radix: 36)
    }

    /// The lyrics showing now, for the phone.
    var sheet: LyricsSheet? {
        guard let id = sheetID, let cues = current?.cues else { return nil }
        return LyricsSheet(id: id, lines: cues.map { LyricsLine(start: $0.start, text: $0.text.replacingOccurrences(of: "\n", with: " ")) })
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
///
/// When the lyrics don't match the singing, drag them up or down (or swipe with two fingers): they open into
/// a short list with a ▶ marker, and the line moved onto the marker is the one sung now. Let go and they stay
/// that way for this song; 復原 puts them back.
struct LyricsOverlay: View {
    @ObservedObject var store: LyricsStore
    let position: Double
    /// Lets the lyrics be dragged into line with the singing.
    var adjustable = false
    var stageContrast = false
    var displayScale: CGFloat = 1
    /// A click on the lyrics that isn't a drag, and what the hint says it does.
    var tap: (() -> Void)?
    var tapHint: String?

    /// How far the lyrics have been dragged, in lines (positive shows later lines).
    @State private var dragged: Double?
    @State private var startOffset = 0.0
    @State private var hovering = false
    /// After a drag: the shift from before it, so 復原 can put it back.
    @State private var undo: Double?
    @State private var undoTask: Task<Void, Never>?
    @StateObject private var wheel = LyricsScroll()

    private var scale: CGFloat { CGFloat(store.size) * displayScale }
    private var rowHeight: CGFloat { 30 * scale }

    var body: some View {
        let lines = store.lines(at: position)
        if store.shown, store.current != nil {
            ZStack(alignment: .bottom) {
                if let dragged {
                    dragList(dragged)
                } else if lines.now != nil || lines.next != nil || adjustable {
                    plain(lines)
                }
            }
            .frame(maxWidth: .infinity)
            .background {
                if dragged != nil || lines.now != nil || lines.next != nil {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(stageContrast ? 0.84 : 0.73), location: 0.25),
                        .init(color: .black.opacity(stageContrast ? 0.88 : 0.79), location: 0.72),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                            .init(color: .black, location: 0.88), .init(color: .clear, location: 1),
                        ], startPoint: .leading, endPoint: .trailing)
                    }
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) { if adjustable { banner } }
            .contentShape(Rectangle())
            .allowsHitTesting(adjustable)
            .onHover { inside in
                hovering = inside
                inside ? wheel.start(scrolled, ended: release) : wheel.stop()
            }
            .onDisappear { wheel.stop() }
            .gesture(DragGesture(minimumDistance: 4)
                .onChanged { value in move(by: value.translation.height) }
                .onEnded { _ in release() })
            .onTapGesture { tap?() }
            .pointerStyle(adjustable ? .rowResize : nil)
            .animation(.easeOut(duration: 0.18), value: dragged == nil)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(lines.now ?? "")
            .accessibilityAdjustableAction { direction in
                guard adjustable else { return }
                store.nudge(direction == .increment ? -0.5 : 0.5)
            }
        }
    }

    private func plain(_ lines: (now: String?, next: String?)) -> some View {
        VStack(spacing: 6 * scale) {
            Text(lines.now ?? " ")
                .font(.system(size: 32 * scale, weight: .bold))
                .foregroundStyle(Palette.ink)
            Text(lines.next ?? " ")
                .font(.system(size: 19 * scale, weight: .semibold))
                .foregroundStyle(Palette.ink.opacity(0.76))
        }
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .minimumScaleFactor(0.6)
        .shadow(color: .black, radius: 2, y: 2)
        .padding(.horizontal, 30)
        .padding(.vertical, 16 * scale)
    }

    /// While dragging: a few lines on either side, and a ▶ ◀ marker on the line sung now.
    private func dragList(_ dragged: Double) -> some View {
        let starts = store.starts
        let now = LyricsLines.position(of: position - startOffset, in: starts) + dragged
        let cues = store.current?.cues ?? []
        let middle = Int(now.rounded())
        let shown = max(0, middle - 3)...max(0, min(cues.count - 1, middle + 3))
        return ZStack {
            // The marker: the line on it is the one being sung.
            HStack {
                Text("▶").foregroundStyle(KTV.gold)
                Spacer()
                Text("◀").foregroundStyle(KTV.gold)
            }
            .font(.system(size: 18 * scale, weight: .heavy))
            .padding(.horizontal, 18)
            .frame(height: rowHeight)
            .background(KTV.gold.opacity(0.14))
            ForEach(Array(shown), id: \.self) { index in
                let distance = Double(index) - now
                Text(cues.indices.contains(index) ? cues[index].text : "")
                    .font(.system(size: 24 * scale, weight: abs(distance) < 0.5 ? .bold : .medium))
                    .foregroundStyle(Palette.ink.opacity(abs(distance) < 0.5 ? 1 : max(0.25, 0.7 - abs(distance) * 0.15)))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 50)
                    .offset(y: CGFloat(distance) * rowHeight)
            }
        }
        .frame(height: rowHeight * 5)
        .clipped()
        .shadow(color: .black.opacity(0.8), radius: 3)
        .padding(.top, 34 * min(scale, 1.2))
        .padding(.bottom, 10)
    }

    /// Above the lyrics: how to line them up (on hover), how far they're moved (while dragging), and 復原.
    @ViewBuilder private var banner: some View {
        let label: String? = {
            if let dragged {
                let preview = LyricsLines.offset(placing: LyricsLines.position(of: position - startOffset, in: store.starts) + dragged,
                                                 at: position, starts: store.starts)
                return tr("把正在唱的那句移到 ▶ ◀ 中間 · ", "Move the line being sung between ▶ ◀ · ") + LyricsLines.label(preview)
            }
            if undo != nil { return tr("歌詞已", "Lyrics now ") + LyricsLines.label(store.offset) }
            if hovering {
                return tr("歌詞對不上？上下拖動歌詞來對準", "Lyrics off? Drag them up or down to line them up")
                    + (tapHint.map { " · " + $0 } ?? "")
            }
            return nil
        }()
        if let label {
            HStack(spacing: 10) {
                Image(systemName: "arrow.up.and.down").font(.system(size: 12, weight: .heavy))
                Text(label).font(.system(size: 13, weight: .heavy, design: .monospaced))
                if let before = undo, dragged == nil {
                    Button(tr("↶ 復原", "↶ Undo")) {
                        store.setTiming(before)
                        undo = nil
                    }
                    .buttonStyle(KTVScreenButton(size: 12))
                }
            }
            .foregroundStyle(KTV.osdGreen)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
            .offset(y: -12)
            .transition(.opacity)
        }
    }

    private func move(by points: CGFloat) {
        guard adjustable, !store.starts.isEmpty else { return }
        if dragged == nil {
            startOffset = store.offset
            undoTask?.cancel()
            undo = nil
        }
        // The lines follow the finger: dragging up brings later lines onto the marker.
        dragged = Double(-points / rowHeight)
    }

    private func scrolled(_ total: CGFloat) { move(by: total) }

    private func release() {
        guard let dragged else { return }
        let starts = store.starts
        let target = LyricsLines.position(of: position - startOffset, in: starts) + dragged
        let before = startOffset
        store.setTiming(LyricsLines.offset(placing: target, at: position, starts: starts))
        self.dragged = nil
        wheel.reset()
        guard store.offset != before else { return }
        undo = before
        undoTask?.cancel()
        undoTask = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { undo = nil }
        }
    }
}

/// Two-finger swipes and the scroll wheel over the lyrics, which drag them like the mouse does.
@MainActor
final class LyricsScroll: ObservableObject {
    private var monitor: Any?
    private var total: CGFloat = 0
    private var done: DispatchWorkItem?

    func start(_ moved: @escaping (CGFloat) -> Void, ended: @escaping () -> Void) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return event }
                let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 24
                guard step != 0 else { return nil }
                self.total += step
                moved(self.total)
                // The swipe is over once it rests a moment (or its glide stops).
                self.done?.cancel()
                let finish = DispatchWorkItem { [weak self] in
                    ended()
                    self?.reset()
                }
                self.done = finish
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: finish)
                return nil
            }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if total != 0 { done?.perform() }
        done?.cancel()
        done = nil
    }

    func reset() {
        total = 0
        done?.cancel()
        done = nil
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
                    Divider()
                    LyricsSizeItems(store: store)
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

/// Menu items that make the lyrics bigger or smaller (⌘+ and ⌘−) and put them back to normal.
struct LyricsSizeItems: View {
    @ObservedObject var store: LyricsStore

    var body: some View {
        Button(tr("歌詞放大（\(Int((store.size * 100).rounded()))%）", "Bigger lyrics (\(Int((store.size * 100).rounded()))%)")) { store.resize(1) }
            .keyboardShortcut("=", modifiers: .command)
            .disabled(store.size >= LyricsStore.sizeRange.upperBound)
        Button(tr("歌詞縮小", "Smaller lyrics")) { store.resize(-1) }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(store.size <= LyricsStore.sizeRange.lowerBound)
        if store.size != 1 {
            Button(tr("歌詞大小還原", "Normal lyrics size")) { store.size = 1 }
                .keyboardShortcut("0", modifiers: .command)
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
