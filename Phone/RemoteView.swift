import SwiftUI
import VisionKit

/// The phone as the remote of the Mac's KTV song machine (點歌機), from the 2000s: a green screen on top,
/// rubber keys below. SEARCH finds songs on YouTube, SONGS (點歌) is the song book: the Mac's songs and
/// songs sung here. UP NEXT (已點) shows what's waiting, and MIC flips the phone into a corded karaoke mic.
/// A picked song can be 點播 (added to the line) or 插播 (sung now). Every key says plainly what it does.
struct RemoteView: View {
    @ObservedObject var client: MicClient
    @ObservedObject var model: RemoteModel
    @ObservedObject var history: SongHistory
    let flip: () -> Void

    @StateObject private var search = YouTubeSearch()
    @FocusState private var field: Field?
    @State private var showingScanner = false
    @State private var scanError: String?
    @Environment(\.openURL) private var openURL

    private enum Field { case search, code }

    private var paired: Bool { client.state == .ready || client.state == .live }

    var body: some View {
        Group {
            if paired { remote } else { pairing }
        }
        .background(RoomBokeh())
        .sheet(isPresented: $showingScanner) { scanner }
        .onChange(of: paired) { _, linked in
            field = nil
            model.confirmLeave = false
            model.choosing = nil
            model.page = nil
            model.selection = 0
            model.mode = .search
            if linked { model.codeText = "" }
        }
    }

    private var remote: some View {
        GeometryReader { proxy in
            // Laid out at 390 points wide, then scaled to fit any iPhone.
            let scale = min(proxy.size.width / 390, proxy.size.height / 780)
            let height = proxy.size.height / scale
            TiltStage(degrees: 4) {
                face(height: height)
                    .frame(width: 390, height: height)
                    .scaleEffect(scale)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea(.keyboard)
    }

    private var pairing: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Text("Roomtone").font(.system(size: 29, weight: .semibold, design: .serif)).italic()
                    Spacer()
                    LanguageSwitch()
                }
                Rooftops()
                    .aspectRatio(1.48, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.26)))
                VStack(alignment: .leading, spacing: 10) {
                    Text(tr("連接 Mac", "Pair with your Mac"))
                        .font(KTVType.heading(28))
                    Text(tr("請連上與 Mac 相同的 Wi-Fi，再掃描 Roomtone 畫面上的 QR Code。播放 MV 時，移動滑鼠即可顯示。",
                            "Join the same Wi-Fi as your Mac and scan the code in Roomtone. If a video fills the screen, move the mouse to show the code."))
                        .foregroundStyle(RemoteColor.print)
                        .lineSpacing(3)
                }
                if client.state == .connecting || client.state == .searching {
                    HStack {
                        ProgressView()
                        Text(tr("正在連線…", "Connecting…"))
                        Spacer()
                        Button(tr("取消", "Cancel")) { client.leave() }
                    }
                } else {
                    if let scanError {
                        Text(scanError).foregroundStyle(RemoteColor.amber)
                    } else if case .issue(let message) = client.state {
                        Text(message).foregroundStyle(RemoteColor.amber)
                    }
                    Button(action: startScan) {
                        Label(tr("掃描配對碼", "Scan room code"), systemImage: "qrcode.viewfinder")
                            .font(.headline).frame(maxWidth: .infinity).frame(height: 54)
                            .foregroundStyle(Color.black)
                            .background(RemoteColor.amber, in: RoundedRectangle(cornerRadius: 13))
                    }
                    HStack {
                        TextField(tr("或貼上配對碼", "Or paste a pairing code"), text: $model.codeText)
                            .focused($field, equals: .code)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .submitLabel(.join).onSubmit(join)
                        Button(tr("連線", "Join"), action: join)
                            .font(.headline).disabled(model.codeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, 16).frame(height: 52)
                    .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 13))
                    Label(tr("連線後，按「麥克風」再點開關即可開始唱。", "Once paired, tap Mic and turn the switch on to sing."),
                          systemImage: "mic")
                        .font(.subheadline)
                        .foregroundStyle(RemoteColor.print)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(RemoteColor.amber)
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 26).padding(.vertical, 20)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - The remote's face

    private func face(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            topCap.frame(height: 50)
            lcd
                .frame(maxHeight: .infinity)
                .padding(.top, 2)
            deviceKeys.padding(.top, 14)
            navigation.padding(.top, 14)
            rockers.padding(.top, 12)
            colorKeys.padding(.top, 12).padding(.bottom, 8)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 4)
        .background {
            ZStack {
                BodyEdge(radius: 44)
                PlasticBody()
                    .clipShape(RoundedRectangle(cornerRadius: 44))
                RoundedRectangle(cornerRadius: 44)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.04), .black.opacity(0.4)],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
            }
        }
        .overlay {
            Sheen().clipShape(RoundedRectangle(cornerRadius: 44))
        }
        .overlay { PartyRim(radius: 44) }
        .padding(.horizontal, 8)
        .padding(.bottom, 10)
    }

    private var topCap: some View {
        ZStack {
            HStack(alignment: .firstTextBaseline) {
                Text("Roomtone")
                    .font(.system(size: 19, weight: .semibold, design: .serif))
                    .italic()
                    .foregroundStyle(LinearGradient(colors: [Color(white: 0.92), Color(white: 0.62)],
                                                    startPoint: .top, endPoint: .bottom))
                RainbowStripe().padding(.leading, 2)
                Spacer()
                LanguageSwitch()
            }
            IRLight(on: model.sending).allowsHitTesting(false)
        }
    }

    // MARK: - Green screen

    private var lcd: some View {
        let page = page()
        let ink = RemoteColor.ink
        return ZStack(alignment: .topLeading) {
            LinearGradient(colors: model.lit ? [RemoteColor.lcdTop, RemoteColor.lcdBottom]
                                             : [RemoteColor.lcdOffTop, RemoteColor.lcdOffBottom],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 0) {
                statusLine
                Rectangle().fill(ink.opacity(0.55)).frame(height: 1).padding(.vertical, 4)
                pageView(page)
                if paired {
                    Rectangle().fill(RemoteColor.ink.opacity(0.55)).frame(height: 1).padding(.top, 4)
                    Ticker(text: tickerText).frame(height: 19)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .shadow(color: ink.opacity(0.22), radius: 0, x: 1, y: 1)  // LCD ghosting
            if let flash = model.flash { flashView(flash) }
            PixelGrid().allowsHitTesting(false)
            LCDGlare()
        }
        .foregroundStyle(ink)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .stroke(.black.opacity(0.7), lineWidth: 7)
                .blur(radius: 4)
                .offset(y: 2)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .allowsHitTesting(false)
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 15)
                .fill(Color(red: 0.09, green: 0.09, blue: 0.10))
                .overlay(RoundedRectangle(cornerRadius: 15).stroke(Color.white.opacity(0.09), lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 1, y: -1)
        )
        .onTapGesture { model.wake() }
    }

    private var statusLine: some View {
        HStack(spacing: 7) {
            Text(modeName)
                .font(RemoteFont.lcd(11, .heavy))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .foregroundStyle(model.lit ? RemoteColor.lcdTop : RemoteColor.lcdOffTop)
                .background(RemoteColor.ink)
            Spacer(minLength: 4)
            if paired {
                Text(client.state == .live ? tr("收音中", "Mic on") : tr("未開麥", "Mic off"))
                if client.mixer?.muted == true { Text(tr("Mac 靜音", "Mac muted")) }
            }
            SignalBars(level: paired ? 4 : (client.state == .searching || client.state == .connecting ? 1 : 0))
        }
        .font(RemoteFont.lcd(11, .bold))
    }

    /// What the ticker says: the song being sung and the next one, or a welcome.
    private var tickerText: String {
        guard let queue = client.songs else { return "" }
        var parts: [String] = []
        if let current = queue.current { parts.append(tr("♪ 正在唱 · ", "♪ Now playing · ") + current.track.name) }
        if let next = queue.upcoming.first { parts.append(tr("下一首 · ", "Next · ") + next.track.name) }
        if parts.isEmpty { return tr("♪ 歡迎光臨，請點歌 ♪", "♪ Welcome to Roomtone · Pick a song ♪") }
        return parts.joined(separator: "   ★   ") + tr("   ★   歡唱愉快 ♪", "   ★   Roomtone ♪")
    }

    private var modeName: String {
        if model.confirmLeave { return tr("離開", "Leave") }
        switch model.mode {
        case .search: return tr("搜尋", "Search")
        case .songs: return tr("點歌", "Songs")
        case .upNext: return tr("待播", "Queue")
        case .sound: return tr("音效", "Sound")
        }
    }

    // MARK: - Pages

    private struct Row: Identifiable {
        let id: String
        var text: String
        var right = ""
        var action: (() -> Void)?
    }

    private struct Page {
        var title = ""
        var right = ""
        var field: Field?
        var rows: [Row] = []
        var notes: [String] = []
    }

    private func page() -> Page {
        if model.confirmLeave {
            return Page(title: tr("離開包廂？", "Leave the room?"),
                        rows: [Row(id: "yes", text: tr("離開", "Leave room"), action: leave),
                               Row(id: "no", text: tr("留下", "Stay connected"), action: { model.confirmLeave = false })])
        }
        if let choice = model.choosing { return choicePage(choice) }
        switch model.mode {
        case .search: return searchPage()
        case .songs: return songBookPage()
        case .upNext: return upNextPage()
        case .sound: return soundPage()
        }
    }

    private func searchPage() -> Page {
        var page = Page(title: tr("搜尋歌曲", "Search songs"), field: .search)
        let text = model.searchText
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            page.notes = [tr("輸入歌名、歌手或歌號來點歌。", "Enter a song, artist or song number."), tr("按「麥克風」，再點開關就能唱。", "Tap Mic, then tap the switch to sing.")]
            return page
        }
        if SongNumber.isNumber(trimmed) {
            // A 歌號 from the TV or the song book.
            if let song = client.library?.first(where: { $0.number == trimmed }) {
                page.rows = [Row(id: "n-" + song.id, text: song.number + " " + song.title,
                                 right: song.backing ? tr("伴唱", "KTV") : "",
                                 action: { model.press(); field = nil
                                           model.choosing = .init(title: song.title, channel: nil,
                                                                  video: song.video, savedID: song.id) })]
            } else {
                page.notes = [tr("查無此歌號", "No song with that number")]
            }
            return page
        }
        if let video = YouTubeVideo(link: text) {
            let track = KaraokeTrack(video: video)
            page.rows = [Row(id: "link", text: track.name, right: queued(video) ? "✓" : "",
                             action: { choose(video, title: track.name, channel: track.artist) })]
            return page
        }
        for track in KaraokeTrack.search(text) {
            page.rows.append(Row(id: "c-" + track.id, text: track.name, right: queued(track.video) ? "✓" : (track.artist ?? ""),
                                 action: { choose(track.video, title: track.name, channel: track.artist) }))
        }
        if search.hasKey {
            if search.shows(text) {
                if search.searching {
                    page.notes.append(tr("搜尋中…", "Searching…"))
                } else if let failure = search.failure {
                    page.notes.append(Self.message(failure))
                } else if search.results.isEmpty {
                    page.notes.append(tr("找不到影片，換個字試試。", "No videos found. Try another search."))
                }
                for result in search.results {
                    page.rows.append(Row(id: "y-" + result.id, text: result.title, right: queued(result.video) ? "✓" : "",
                                         action: { choose(result.video, title: result.title, channel: result.channel) }))
                }
            } else {
                page.rows.append(Row(id: "search", text: tr("搜尋 YouTube ▸", "Search YouTube ▸"), action: { submitSearch() }))
            }
        }
        if let url = KaraokeTrack.searchURL(text) {
            page.rows.append(Row(id: "open", text: tr("在 YouTube 開啟 ↗", "Open in YouTube ↗"), action: { openURL(url) }))
        }
        return page
    }

    private func songBookPage() -> Page {
        if model.page == RemoteModel.macPage {
            var page = Page(title: tr("◀ 我的歌曲", "◀ My songs"))
            let songs = client.library ?? []
            page.rows = songs.map { song in
                Row(id: "m-" + song.id, text: song.number + " " + song.title,
                    right: song.video.map { queued($0) } == true ? "✓" : song.backing ? tr("伴唱", "KTV") : "",
                    action: { model.press(); model.choosing = .init(title: song.title, channel: nil,
                                                                     video: song.video, savedID: song.id) })
            }
            page.right = counter(page.rows)
            if client.library == nil {
                page.notes = [tr("正在載入 Mac 的歌曲…", "Loading songs from Mac…")]
            } else if songs.isEmpty {
                page.notes = [tr("Mac 上還沒有歌。", "No songs saved on the Mac yet.")]
            }
            return page
        }
        if let open = model.page {
            let recent = open == RemoteModel.recentPage
            let songs = recent ? history.recent : history.songs(by: open)
            var page = Page(title: "◀ " + (recent ? tr("最近", "Recent") : open))
            page.rows = songs.map { song in
                Row(id: song.id, text: song.title, right: queued(song.video) ? "✓" : "",
                    action: { choose(song.video, title: song.title, channel: nil) })
            }
            page.right = counter(page.rows)
            if songs.isEmpty { page.notes = [tr("這裡還沒有歌。", "No songs here yet.")] }
            return page
        }
        var page = Page(title: tr("點歌本", "Song book"))
        if let library = client.library {
            page.rows.append(Row(id: "mac", text: tr("▣ 我的歌曲", "▣ My songs"), right: "\(library.count)",
                                 action: { model.page = RemoteModel.macPage }))
        }
        if !history.songs.isEmpty {
            page.rows.append(Row(id: "recent", text: tr("★ 最近", "★ Recent"), right: "\(history.recent.count)",
                                 action: { model.page = RemoteModel.recentPage }))
        }
        for singer in history.singers {
            page.rows.append(Row(id: "s-" + singer.name, text: singer.name, right: "\(singer.count)",
                                 action: { model.page = singer.name }))
        }
        page.right = counter(page.rows)
        if page.rows.isEmpty {
            page.notes = [tr("唱過的歌會在這裡。", "Your songs will appear here.")]
        }
        return page
    }

    private func upNextPage() -> Page {
        var page = Page(title: tr("待播清單", "Queue"))
        guard let queue = client.songs else { return page }
        if let current = queue.current {
            page.rows.append(Row(id: "now", text: "▶ " + current.track.name, right: tr("現在", "NOW")))
        }
        for (index, entry) in queue.upcoming.enumerated() {
            var row = Row(id: entry.id.uuidString, text: "\(index + 1). " + entry.track.name)
            if index == 0 {
                row.right = queue.current == nil ? tr("播放", "PLAY") : tr("下一首", "NEXT")
                row.action = { next() }
            }
            page.rows.append(row)
        }
        page.right = "\(queue.upcoming.count)"
        if queue.upcoming.isEmpty {
            page.notes = [tr("待播清單是空的。", "Your queue is empty.")]
        }
        return page
    }

    /// A picked song: 點播 puts it in line, 插播 sings it now.
    private func choicePage(_ choice: RemoteModel.Choice) -> Page {
        var page = Page(title: "◀ " + choice.title)
        if let video = choice.video {
            page.rows.append(queued(video)
                ? Row(id: "add", text: tr("加入待播", "Add to queue"), right: "✓")
                : Row(id: "add", text: tr("加入待播", "Add to queue"), action: { add(video, title: choice.title, channel: choice.channel) }))
        }
        page.rows.append(Row(id: "now", text: tr("立即播放", "Play now"), right: "▶", action: { playNow(choice) }))
        page.notes = choice.video == nil ? [tr("立即在 Mac 上播放。", "Plays immediately on the Mac.")]
                                         : [tr("立即播放會取代現在的歌曲。", "Play now replaces the current song.")]
        return page
    }

    private func soundPage() -> Page {
        let mixer = client.mixer ?? MixerLevels()
        var page = Page(title: tr("音效", "Voice settings"))
        page.rows = [
            Row(id: "sound", text: tr("音場", "Preset"), right: mixer.sound.title, action: { cycleSound() }),
            Row(id: "effect", text: tr("效果強度", "Effect"), right: Self.levelText(.effect, mixer.level(.effect)),
                action: { change(.effect, by: 0.05) }),
            Row(id: "clean", text: tr("降噪", "Cleanup"), right: Self.levelText(.noiseReduction, mixer.level(.noiseReduction)),
                action: { change(.noiseReduction, by: 0.05) }),
            Row(id: "mute", text: tr("麥克風靜音", "Mute mic"), right: mixer.muted ? tr("開", "ON") : tr("關", "OFF"), action: { toggleMute() }),
        ]
        page.notes = [tr("按 ◀ ▶ 調整", "Use ◀ ▶ to adjust")]
        return page
    }

    private func counter(_ rows: [Row]) -> String {
        let picks = rows.indices.filter { rows[$0].action != nil }
        guard !picks.isEmpty else { return "" }
        let at = (picks.firstIndex(of: picked(rows) ?? picks[0]) ?? 0) + 1
        return "\(at)/\(picks.count)"
    }

    /// The highlighted line: the selection if it can be picked, else the first line that can.
    private func picked(_ rows: [Row]) -> Int? {
        if rows.indices.contains(model.selection), rows[model.selection].action != nil { return model.selection }
        return rows.indices.first { rows[$0].action != nil }
    }

    private func pageView(_ page: Page) -> some View {
        let selected = picked(page.rows)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(page.title).lineLimit(1)
                Spacer(minLength: 4)
                Text(page.right)
            }
            .font(RemoteFont.lcd(13, .heavy))
            if page.field == .search { searchLine }
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(page.rows.enumerated()), id: \.element.id) { index, row in
                            rowView(row, selected: index == selected)
                                .id(row.id)
                                .onTapGesture {
                                    guard let action = row.action else { return }
                                    model.selection = index
                                    model.press()
                                    action()
                                }
                        }
                        ForEach(page.notes, id: \.self) { note in
                            Text(note)
                                .font(RemoteFont.lcd(12.5, .medium))
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 4)
                                .padding(.top, 5)
                        }
                    }
                }
                .onChange(of: selected) { _, index in
                    guard let index, page.rows.indices.contains(index) else { return }
                    withAnimation(.linear(duration: 0.1)) { proxy.scrollTo(page.rows[index].id) }
                }
            }
        }
    }

    private func rowView(_ row: Row, selected: Bool) -> some View {
        HStack(spacing: 6) {
            Text(row.text).lineLimit(1)
            Spacer(minLength: 4)
            if !row.right.isEmpty {
                Text(row.right).lineLimit(1).layoutPriority(1)
            }
        }
        .font(RemoteFont.lcd(15, .semibold))
        .opacity(row.action == nil && !selected ? 0.7 : 1)
        .foregroundStyle(selected ? (model.lit ? RemoteColor.lcdTop : RemoteColor.lcdOffTop) : RemoteColor.ink)
        .padding(.horizontal, 4)
        .frame(minHeight: 36)
        .background(selected ? RemoteColor.ink : .clear)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(row.action == nil ? [] : .isButton)
    }

    private var searchLine: some View {
        HStack(spacing: 5) {
            Text("▸")
            TextField("", text: $model.searchText,
                      prompt: Text(tr("歌名、歌手或連結", "Song, artist or link")).foregroundStyle(RemoteColor.ink.opacity(0.38)))
                .focused($field, equals: .search)
                .textFieldStyle(.plain)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { submitSearch() }
                .onChange(of: model.searchText) { _, _ in model.selection = 0 }
                .accessibilityLabel(tr("搜尋歌曲", "Search songs"))
        }
        .font(RemoteFont.lcd(15, .semibold))
        .tint(RemoteColor.ink)
        .padding(.horizontal, 4)
        .frame(height: 36)
        .overlay(alignment: .bottom) { Rectangle().fill(RemoteColor.ink.opacity(0.5)).frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { field = .search }
    }

    private func flashView(_ flash: RemoteModel.Flash) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 5) {
                switch flash {
                case .level(let control, let value):
                    HStack {
                        Text(Self.name(control))
                        Spacer()
                        Text(Self.levelText(control, value))
                    }
                    .font(RemoteFont.lcd(17, .heavy))
                    HStack(spacing: 3) {
                        ForEach(0..<10, id: \.self) { index in
                            Rectangle()
                                .fill(RemoteColor.ink.opacity(Double(index) < (value * 10).rounded() ? 1 : 0.15))
                                .frame(height: 13)
                        }
                    }
                case .text(let title, let detail):
                    Text(title).font(RemoteFont.lcd(17, .heavy)).lineLimit(1)
                    if let detail { Text(detail).font(RemoteFont.lcd(13, .semibold)).lineLimit(1) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(model.lit ? RemoteColor.lcdBottom : RemoteColor.lcdOffBottom)
            .overlay(alignment: .top) { Rectangle().fill(RemoteColor.ink).frame(height: 2) }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Keys

    private var deviceKeys: some View {
        HStack(spacing: 12) {
            deviceKey("SEARCH", "搜尋", icon: "magnifyingglass", on: model.mode == .search, lamp: RemoteColor.amber) { setMode(.search) }
            deviceKey("SONGS", "點歌", icon: "book.closed.fill", on: model.mode == .songs, lamp: RemoteColor.pinkLamp) { setMode(.songs) }
            deviceKey("QUEUE", "待播", icon: "list.bullet", on: model.mode == .upNext, lamp: RemoteColor.cyanLamp) { setMode(.upNext) }
            deviceKey("MIC", "麥克風", icon: "mic.fill", on: client.state == .live, lamp: RemoteColor.led) {
                model.press()
                field = nil
                flip()
            }
        }
    }

    private func deviceKey(_ name: String, _ chinese: String, icon: String, on: Bool, lamp: Color,
                           action: @escaping () -> Void) -> some View {
        VStack(spacing: 4) {
            Circle()
                .fill(on ? lamp : Color.black.opacity(0.55))
                .frame(width: 5, height: 5)
                .shadow(color: on ? lamp : .clear, radius: 3)
            Button(action: action) {
                HStack(spacing: 3) {
                    Image(systemName: icon).font(.system(size: 9.5, weight: .heavy))
                    Text(tr(chinese, name)).font(RemoteFont.key(12)).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .buttonStyle(RubberKey(radius: 13))
            .frame(height: 42)
            .accessibilityLabel(tr(chinese, name))
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }

    private var navigation: some View {
        HStack(alignment: .bottom, spacing: 0) {
            smallKey("BACK", "返回") { back() }
            Spacer(minLength: 0)
            DPad(up: { move(-1) }, down: { move(1) }, left: { side(-1) }, right: { side(1) }, ok: { ok() })
                .frame(width: 168, height: 168)
            Spacer(minLength: 0)
            smallKey("CLEAR", "清除") { model.searchText = ""; setMode(.search) }
        }
        .frame(height: 168)
    }

    private func smallKey(_ name: String, _ chinese: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 4) {
            Button(action: action) { Text(tr(chinese, name)).font(RemoteFont.key(12)) }
                .buttonStyle(RubberKey(radius: 13))
                .frame(width: 72, height: 42)
                .accessibilityLabel(tr(chinese, name))
        }
    }

    private var rockers: some View {
        HStack(alignment: .top, spacing: 0) {
            rocker(.music, "音樂", "MUSIC")
            Spacer(minLength: 0)
            rocker(.mic, "麥克風", "MIC")
            Spacer(minLength: 0)
            nextKey
            Spacer(minLength: 0)
            rocker(.echo, "迴音", "ECHO")
            Spacer(minLength: 0)
            rocker(.reverb, "殘響", "REVERB")
        }
    }

    private func rocker(_ control: MixerControl, _ chinese: String, _ name: String) -> some View {
        VStack(spacing: 4) {
            Rocker(up: { change(control, by: 0.05) }, down: { change(control, by: -0.05) })
                .frame(width: 46, height: 108)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tr(chinese, name))
                .accessibilityValue(Self.levelText(control, client.mixer?.level(control) ?? control.defaultLevel))
                .accessibilityAdjustableAction { direction in
                    change(control, by: direction == .increment ? 0.05 : -0.05)
                }
            Text(tr(chinese, name)).font(RemoteFont.print(11)).foregroundStyle(RemoteColor.print)
            Text(Self.levelText(control, client.mixer?.level(control) ?? control.defaultLevel)).font(RemoteFont.lcd(12, .bold)).foregroundStyle(RemoteColor.print.opacity(0.75))
        }
    }

    private var nextKey: some View {
        let play = client.songs?.current == nil && client.songs?.upcoming.isEmpty == false
        return VStack(spacing: 6) {
            Button { next() } label: {
                Image(systemName: play ? "play.fill" : "forward.end.fill")
                    .font(.system(size: 22, weight: .bold))
            }
            .buttonStyle(RubberKey(color: RemoteColor.orange, radius: 37))
            .frame(width: 74, height: 74)
            .padding(.top, 14)
            .accessibilityLabel(play ? tr("播放第一首", "Play first song") : tr("下一首", "Next song"))
            Text(play ? tr("播放", "Play") : tr("切歌", "Skip")).font(RemoteFont.print(10.5)).foregroundStyle(RemoteColor.print)
        }
    }

    private var colorKeys: some View {
        HStack(spacing: 10) {
            colorKey(client.mixer?.muted == true ? "UNMUTE" : "MUTE MIC", client.mixer?.muted == true ? "解除靜音" : "麥克風靜音", RemoteColor.red) { toggleMute() }
            colorKey("SOUND", "音效", RemoteColor.green) { setMode(.sound) }
            colorKey("LEAVE", "離開", RemoteColor.blue) {
                model.press()
                field = nil
                if paired { model.confirmLeave = true }
            }
        }
    }

    private func colorKey(_ name: String, _ chinese: String, _ color: Color, action: @escaping () -> Void) -> some View {
        VStack(spacing: 4) {
            Button(action: action) {
                Text(tr(chinese, name)).font(RemoteFont.key(12))
            }
            .buttonStyle(RubberKey(color: color, radius: 10))
            .frame(height: 42)
            .accessibilityLabel(tr(chinese, name))
        }
    }

    // MARK: - What the keys do

    private func setMode(_ mode: RemoteModel.Mode) {
        model.press()
        field = nil
        model.confirmLeave = false
        model.choosing = nil
        model.page = nil
        model.mode = mode
        if mode == .search { field = .search }
    }

    private func move(_ step: Int) {
        model.press()
        let rows = page().rows
        let picks = rows.indices.filter { rows[$0].action != nil }
        guard !picks.isEmpty else { return }
        let at = picks.firstIndex(of: picked(rows) ?? picks[0]) ?? 0
        model.selection = picks[min(max(at + step, 0), picks.count - 1)]
    }

    private func side(_ step: Int) {
        model.press()
        guard paired, !model.confirmLeave else { return }
        if model.choosing != nil {
            if step < 0 { model.choosing = nil } else { ok() }
            return
        }
        switch model.mode {
        case .sound:
            switch page().rows[safe: picked(page().rows) ?? -1]?.id {
            case "sound": cycleSound(by: step)
            case "effect": change(.effect, by: 0.05 * Double(step))
            case "clean": change(.noiseReduction, by: 0.05 * Double(step))
            case "mute": toggleMute()
            default: break
            }
        case .songs:
            if step < 0, model.page != nil { model.page = nil }
            else if step > 0 { ok() }
        default:
            move(step * 5)
        }
    }

    private func ok() {
        model.press()
        let rows = page().rows
        if let index = picked(rows), let action = rows[index].action {
            action()
        } else if model.mode == .search, paired {
            field = .search
        }
    }

    private func back() {
        model.press()
        if field != nil {
            field = nil
        } else if model.confirmLeave {
            model.confirmLeave = false
        } else if model.choosing != nil {
            model.choosing = nil
        } else if model.mode == .songs, model.page != nil {
            model.page = nil
        } else if model.mode == .search, !model.searchText.isEmpty {
            model.searchText = ""
        } else if model.mode != .search {
            model.mode = .search
        }
    }

    private func next() {
        model.press()
        guard let queue = client.songs else { return model.show(.text(tr("未連線", "Not connected"), nil)) }
        guard let next = queue.upcoming.first else { return model.show(.text(tr("待播清單是空的", "Queue empty"), nil)) }
        guard !client.songEditPending else { return model.show(.text(tr("請稍等", "Please wait…"), nil)) }
        client.editSongs(.next(next.id))
        model.show(.text(queue.current == nil ? tr("播放", "Playing") : tr("下一首", "Next"), next.track.name))
    }

    private func change(_ control: MixerControl, by step: Double) {
        model.press()
        guard paired else { return model.show(.text(tr("未連線", "Not connected"), nil)) }
        let now = client.mixer?.level(control) ?? control.defaultLevel
        let value = min(max(((now + step) * 20).rounded() / 20, 0), 1)
        client.setMixerLevel(control, value)
        model.show(.level(control, value))
    }

    private func cycleSound(by step: Int = 1) {
        model.press()
        guard paired else { return model.show(.text(tr("未連線", "Not connected"), nil)) }
        let all = VoicePreset.allCases
        let now = all.firstIndex(of: client.mixer?.sound ?? .ktv) ?? 0
        let sound = all[(now + step + all.count) % all.count]
        client.selectSound(sound)
        model.show(.text(tr("音場", "Preset"), sound.title))
    }

    private func toggleMute() {
        model.press()
        guard paired else { return model.show(.text(tr("未連線", "Not connected"), nil)) }
        let muted = client.mixer?.muted ?? false
        client.setMixerLevel(.muteOutput, muted ? 0 : 1)
        model.show(.text(muted ? tr("已解除靜音", "Mic unmuted") : tr("麥克風已靜音", "Mic muted on Mac"), nil))
    }

    private func add(_ video: YouTubeVideo, title: String, channel: String?) {
        model.press()
        guard client.songs != nil else { return model.show(.text(tr("未連線", "Not connected"), nil)) }
        guard !client.songEditPending else { return model.show(.text(tr("請稍等", "Please wait…"), nil)) }
        client.editSongs(.add(video))
        history.note(video, title: title, channel: channel, bump: true)
        model.choosing = nil
        model.show(.text(tr("已加入待播 ♪", "Added to queue ♪"), title))
    }

    /// Picks a song from a list; the next screen asks 點播 or 插播.
    private func choose(_ video: YouTubeVideo, title: String, channel: String?) {
        model.press()
        field = nil
        model.choosing = .init(title: title, channel: channel, video: video, savedID: nil)
    }

    /// 插播: the Mac sings the song now.
    private func playNow(_ choice: RemoteModel.Choice) {
        model.press()
        guard client.songs != nil else { return model.show(.text(tr("未連線", "Not connected"), nil)) }
        guard !client.songEditPending else { return model.show(.text(tr("請稍等", "Please wait…"), nil)) }
        if let id = choice.savedID {
            client.editSongs(.playSaved(id))
        } else if let video = choice.video {
            client.editSongs(.play(video))
        } else {
            return
        }
        if let video = choice.video { history.note(video, title: choice.title, channel: choice.channel, bump: true) }
        model.choosing = nil
        model.show(.text(tr("立即播放 ♪", "Playing now ♪"), choice.title))
    }

    private func submitSearch() {
        field = nil
        let text = model.searchText
        if YouTubeVideo(link: text) != nil { return }
        if search.hasKey { search.search(text) }
        model.selection = 0
    }

    private func queued(_ video: YouTubeVideo) -> Bool {
        guard let queue = client.songs else { return false }
        return queue.current?.video == video || queue.upcoming.contains { $0.video == video }
    }

    private func join() {
        let code = model.codeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        field = nil
        scanError = nil
        client.join(code)
    }

    private func leave() {
        model.confirmLeave = false
        client.leave()
    }

    private func startScan() {
        model.press()
        field = nil
        scanError = nil
        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
            showingScanner = true
        } else {
            scanError = tr("無法使用相機，請貼上配對碼。", "Camera unavailable. Paste the pairing code instead.")
            field = .code
        }
    }

    private var scanner: some View {
        NavigationStack {
            CameraScanner(didScan: { value in
                showingScanner = false
                scanError = nil
                client.join(value)
            }, didFail: { message in
                showingScanner = false
                scanError = message
            })
            .background(Color.black)
            .navigationTitle(tr("掃描 Mac 配對碼", "Scan Mac room code"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("取消", "Cancel")) { showingScanner = false }
                }
            }
        }
    }

    // MARK: - Words on the screen

    static func name(_ control: MixerControl) -> String {
        control.title
    }

    static func levelText(_ control: MixerControl, _ value: Double) -> String {
        let percent = Int((value * 100).rounded())
        return percent == 0 && control.offAtZero ? tr("關", "OFF") : "\(percent)"
    }

    private static func message(_ failure: YouTubeSearch.Failure) -> String {
        switch failure {
        case .quota: tr("今天的搜尋額度已用完，請改用 YouTube。", "Daily limit reached. Open YouTube to search.")
        case .offline: tr("無法連上網路。", "No internet connection.")
        case .rejected(let reason): tr("YouTube 說明：\(reason)", "YouTube said no: \(reason)")
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

// MARK: - Parts of the remote

/// Five slanted color bars, like the logo on a 2000s KTV machine.
private struct RainbowStripe: View {
    private static let colors: [Color] = [
        Color(red: 0.92, green: 0.40, blue: 0.52), Color(red: 0.96, green: 0.58, blue: 0.30),
        Color(red: 0.95, green: 0.82, blue: 0.38), Color(red: 0.44, green: 0.76, blue: 0.54),
        Color(red: 0.40, green: 0.72, blue: 0.90),
    ]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(Self.colors.indices, id: \.self) { index in
                Rectangle().fill(Self.colors[index]).frame(width: 4, height: 12)
            }
        }
        .transformEffect(CGAffineTransform(a: 1, b: 0, c: -0.35, d: 1, tx: 3, ty: 0))
        .opacity(0.9)
        .accessibilityHidden(true)
    }
}

/// The room's colored lights caught along the remote's edge, slowly turning like KTV lights.
private struct PartyRim: View {
    let radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: still)) { context in
            let turn = still ? 0 : context.date.timeIntervalSinceReferenceDate * 14
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(AngularGradient(colors: [Color(red: 1, green: 0.45, blue: 0.66), .clear,
                                                       Color(red: 1, green: 0.72, blue: 0.35), .clear,
                                                       Color(red: 0.42, green: 0.85, blue: 0.95), .clear,
                                                       Color(red: 0.65, green: 0.45, blue: 1), .clear,
                                                       Color(red: 1, green: 0.45, blue: 0.66)],
                                              center: .center, angle: .degrees(turn)),
                              lineWidth: 3)
                .blur(radius: 1.5)
                .opacity(0.75)
        }
        .blendMode(.screen)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A line of text that scrolls right to left, like the song ticker on a KTV screen.
private struct Ticker: View {
    let text: String
    @State private var width: CGFloat = 0
    @State private var started = Date()
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { proxy in
            let line = Text(text).font(RemoteFont.lcd(12.5, .bold)).lineLimit(1).fixedSize()
            if still {
                line.frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            } else {
                TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                    let span = Double(width + 28)
                    let elapsed = max(0, context.date.timeIntervalSince(started) - 1.5)
                    let moved = width > proxy.size.width ? (elapsed * 33).truncatingRemainder(dividingBy: span) : 0
                    line
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
                        .overlay(alignment: .leading) {
                            if width > proxy.size.width { line.offset(x: width + 28) }
                        }
                        .offset(x: -moved)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
                }
            }
        }
        .clipped()
        .onChange(of: text) { started = .now }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

enum RemoteColor {
    static let body = Color(red: 0.135, green: 0.13, blue: 0.14)
    static let bodyTop = Color(red: 0.205, green: 0.198, blue: 0.21)
    static let bodyBottom = Color(red: 0.135, green: 0.13, blue: 0.14)
    static let print = Color(red: 0.86, green: 0.83, blue: 0.76)
    static let keyText = Color(red: 0.93, green: 0.91, blue: 0.86)
    static let rubber = Color(red: 0.30, green: 0.295, blue: 0.305)
    static let ink = Color(red: 0.055, green: 0.16, blue: 0.16)
    static let lcdTop = Color(red: 0.77, green: 0.85, blue: 0.68)
    static let lcdBottom = Color(red: 0.56, green: 0.74, blue: 0.61)
    static let lcdOffTop = Color(red: 0.53, green: 0.57, blue: 0.42)
    static let lcdOffBottom = Color(red: 0.46, green: 0.50, blue: 0.36)
    static let led = Color(red: 0.92, green: 0.32, blue: 0.24)
    static let amber = Color(red: 0.98, green: 0.68, blue: 0.32)
    static let pinkLamp = Color(red: 1, green: 0.45, blue: 0.66)
    static let cyanLamp = Color(red: 0.42, green: 0.88, blue: 0.95)
    static let orange = Color(red: 0.84, green: 0.50, blue: 0.27)
    static let red = Color(red: 0.76, green: 0.33, blue: 0.38)
    static let green = Color(red: 0.34, green: 0.60, blue: 0.46)
    static let yellow = Color(red: 0.86, green: 0.70, blue: 0.32)
    static let blue = Color(red: 0.33, green: 0.45, blue: 0.70)
}

enum RemoteFont {
    static func lcd(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func key(_ size: CGFloat) -> Font {
        KTVType.key(size)
    }

    static func print(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold)
    }
}

/// Matte charcoal plastic with a little speckle and soft edges.
private struct PlasticBody: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [RemoteColor.bodyTop, RemoteColor.bodyBottom], startPoint: .top, endPoint: .bottom)
            Canvas { context, size in
                var seed: UInt64 = 0x9E37_79B9
                func next() -> Double {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    return Double(seed >> 33) / Double(1 << 31)
                }
                for _ in 0..<2600 {
                    let rect = CGRect(x: next() * size.width, y: next() * size.height, width: 1, height: 1)
                    context.fill(Path(rect), with: .color(.white.opacity(0.035 + next() * 0.03)))
                }
            }
            LinearGradient(colors: [.white.opacity(0.06), .clear, .clear, .black.opacity(0.18)],
                           startPoint: .leading, endPoint: .trailing)
        }
    }
}

/// The glass over the green screen: a glare that moves as the phone tilts.
private struct LCDGlare: View {
    @ObservedObject private var tilt = Tilt.shared

    var body: some View {
        LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.03), .clear],
                       startPoint: UnitPoint(x: -0.1 - tilt.x * 0.3, y: -0.1 - tilt.y * 0.3),
                       endPoint: UnitPoint(x: 0.6 - tilt.x * 0.3, y: 0.5 - tilt.y * 0.3))
            .allowsHitTesting(false)
    }
}

/// The IR light behind its dark window: it blinks red when a key sends something.
private struct IRLight: View {
    let on: Bool

    var body: some View {
        ZStack {
            Capsule()
                .fill(Color(red: 0.06, green: 0.03, blue: 0.03))
                .frame(width: 30, height: 14)
                .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
            Circle()
                .fill(on ? RemoteColor.led : Color(red: 0.32, green: 0.08, blue: 0.07))
                .frame(width: 7, height: 7)
                .shadow(color: on ? RemoteColor.led : .clear, radius: 5)
        }
        .accessibilityHidden(true)
    }
}

/// Four little bars for how well the room is heard.
private struct SignalBars: View {
    let level: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(0..<4, id: \.self) { index in
                Rectangle()
                    .fill(RemoteColor.ink.opacity(index < level ? 1 : 0.18))
                    .frame(width: 3, height: CGFloat(4 + index * 2))
            }
        }
        .accessibilityLabel(level >= 4 ? tr("已連線", "Connected") : tr("未連線", "Not connected"))
    }
}

/// Tiny gaps between an LCD's dots.
private struct PixelGrid: View {
    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 2.6
            var x: CGFloat = 0
            while x < size.width {
                context.fill(Path(CGRect(x: x, y: 0, width: 0.55, height: size.height)), with: .color(.white.opacity(0.09)))
                x += step
            }
            var y: CGFloat = 0
            while y < size.height {
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.55)), with: .color(.white.opacity(0.09)))
                y += step
            }
        }
    }
}

/// A raised rubber key. You see its side below it; pressing pushes it down into the body.
struct RubberKey: ButtonStyle {
    var color = RemoteColor.rubber
    var radius: CGFloat = 10
    var depth: CGFloat = 4

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let sink = pressed ? depth * 0.75 : 0
        return configuration.label
            .foregroundStyle(RemoteColor.keyText)
            .shadow(color: .black.opacity(0.35), radius: 0, y: -0.6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                RaisedFace(color: color, radius: radius)
            }
            .offset(y: sink)
            .background {
                ZStack {
                    // The hole in the body the key sits in, and the key's own side.
                    RoundedRectangle(cornerRadius: radius + 1.5)
                        .fill(Color.black.opacity(0.55))
                        .padding(-1.5)
                        .offset(y: depth * 0.5)
                    RoundedRectangle(cornerRadius: radius)
                        .fill(color.mix(with: .black, by: 0.55))
                        .offset(y: depth)
                }
                .shadow(color: .black.opacity(pressed ? 0.25 : 0.55), radius: pressed ? 1 : 3, y: pressed ? 1 : 3)
            }
            .contentShape(RoundedRectangle(cornerRadius: radius))
            .animation(.easeOut(duration: 0.06), value: pressed)
            .onChange(of: pressed) { _, down in if down { KeyFeel.key() } }
    }
}

/// The top of a rubber key: domed, lit from above.
private struct RaisedFace: View {
    let color: Color
    let radius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(LinearGradient(colors: [color.mix(with: .white, by: 0.16), color, color.mix(with: .black, by: 0.12)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.02), .black.opacity(0.25)],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
            .overlay {
                // A soft round highlight, like light on a domed rubber top.
                RoundedRectangle(cornerRadius: radius)
                    .fill(RadialGradient(colors: [.white.opacity(0.12), .clear], center: UnitPoint(x: 0.4, y: 0.15),
                                         startRadius: 0, endRadius: 40))
            }
    }
}

/// A key that repeats while you hold it.
private struct HoldKey<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: (Bool) -> Label
    @State private var down = false
    @State private var repeating: Task<Void, Never>?

    var body: some View {
        label(down)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !down else { return }
                        down = true
                        KeyFeel.key()
                        action()
                        repeating = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(420))
                            while !Task.isCancelled {
                                action()
                                try? await Task.sleep(for: .milliseconds(110))
                            }
                        }
                    }
                    .onEnded { _ in
                        down = false
                        repeating?.cancel()
                        repeating = nil
                    }
            )
            .onDisappear { repeating?.cancel() }
    }
}

/// A tall VOL-style rocker: + on top, − below.
private struct Rocker: View {
    let up: () -> Void
    let down: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HoldKey(action: up) { pressed in half("plus", pressed: pressed, top: true) }
            HoldKey(action: down) { pressed in half("minus", pressed: pressed, top: false) }
        }
        .clipShape(Capsule())
        .background {
            ZStack {
                Capsule().fill(Color.black.opacity(0.55)).padding(-2).offset(y: 2)
                Capsule().fill(RemoteColor.rubber.mix(with: .black, by: 0.55)).offset(y: 4)
            }
            .shadow(color: .black.opacity(0.55), radius: 3, y: 3)
        }
        .overlay {
            Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.25), .clear, .black.opacity(0.3)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private func half(_ symbol: String, pressed: Bool, top: Bool) -> some View {
        ZStack {
            LinearGradient(colors: [RemoteColor.rubber.mix(with: .white, by: top ? 0.14 : 0.02),
                                    RemoteColor.rubber.mix(with: .black, by: top ? 0.05 : 0.2)],
                           startPoint: .top, endPoint: .bottom)
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .heavy))
                .foregroundStyle(RemoteColor.keyText)
        }
        .brightness(pressed ? -0.1 : 0)
        .offset(y: pressed ? 2.5 : 0)
        .overlay(alignment: top ? .bottom : .top) {
            Rectangle().fill(Color.black.opacity(0.45)).frame(height: 0.8)
        }
    }
}

/// The round arrow pad with OK in the middle.
private struct DPad: View {
    let up: () -> Void
    let down: () -> Void
    let left: () -> Void
    let right: () -> Void
    let ok: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size.width
            ZStack {
                Circle()
                    .fill(Color.black.opacity(0.55))
                    .padding(-3)
                    .offset(y: 3)
                Circle()
                    .fill(RemoteColor.rubber.mix(with: .black, by: 0.55))
                    .offset(y: 5)
                    .shadow(color: .black.opacity(0.6), radius: 4, y: 4)
                Circle()
                    .fill(RadialGradient(colors: [RemoteColor.rubber.mix(with: .white, by: 0.1), RemoteColor.rubber.mix(with: .black, by: 0.15)],
                                         center: UnitPoint(x: 0.4, y: 0.3), startRadius: 0, endRadius: size * 0.7))
                    .overlay(Circle().stroke(.white.opacity(0.12), lineWidth: 0.8))
                    .shadow(color: .black.opacity(0.6), radius: 2.5, y: 2.5)
                arrow("chevron.up", tr("上", "Up"), up).offset(y: -size * 0.34)
                arrow("chevron.down", tr("下", "Down"), down).offset(y: size * 0.34)
                arrow("chevron.left", tr("左", "Left"), left).offset(x: -size * 0.34)
                arrow("chevron.right", tr("右", "Right"), right).offset(x: size * 0.34)
                Button(action: ok) {
                    Text("OK").font(RemoteFont.key(15))
                }
                .buttonStyle(RubberKey(color: RemoteColor.rubber.mix(with: .white, by: 0.08), radius: size * 0.2))
                .frame(width: size * 0.4, height: size * 0.4)
                .accessibilityLabel("OK")
            }
        }
    }

    private func arrow(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .heavy))
        }
        .buttonStyle(ArrowPress())
        .frame(width: 54, height: 46)
        .accessibilityLabel(name)
    }
}

private struct ArrowPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(RemoteColor.keyText.opacity(configuration.isPressed ? 0.55 : 1))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .onChange(of: configuration.isPressed) { _, down in if down { KeyFeel.key() } }
    }
}
