import SwiftUI
import UIKit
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
    /// This friend's own Apple Music and Spotify songs.
    @ObservedObject private var music = PhoneMusic.shared
    @FocusState private var field: Field?
    @State private var showingScanner = false
    @State private var autoScanned = false
    @State private var manualOpen = false
    /// The line just tapped, lit for a moment so you can see the tap landed.
    @State private var tappedRow: String?
    /// The 歌詞 key was held down to open 歌詞對時, so letting go doesn't also switch the lyrics.
    @State private var lyricsHeld = false
    @State private var scanError: String?
    @State private var pendingAddition: PendingAddition?

    private struct PendingAddition {
        let video: YouTubeVideo?
        let savedID: String?
        let title: String
    }
    @Environment(\.openURL) private var openURL

    private enum Field { case search, code }

    private var paired: Bool { client.state == .ready || client.state == .live }

    var body: some View {
        Group {
            if paired { remote } else { pairing }
        }
        .background(RoomBokeh())
        .toolbar {
            // A plain way to put the keyboard away, since it covers the remote's keys.
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button {
                    field = nil
                } label: {
                    Label(tr("收起鍵盤", "Hide keyboard"), systemImage: "keyboard.chevron.compact.down")
                        .labelStyle(.titleAndIcon)
                }
            }
        }
        .sheet(isPresented: $showingScanner) { scanner }
        .overlay {
            if manualOpen {
                ManualBook { manualOpen = false }
            }
        }
        .onChange(of: paired) { _, linked in
            field = nil
            model.confirmLeave = false
            model.choosing = nil
            model.page = nil
            model.selection = 0
            model.mode = .search
            if linked { model.codeText = "" } else { pendingAddition = nil }
        }
        .onChange(of: client.micNumber) { old, number in
            // Say which mic this is when it joins, and when a friend's joining changes nothing for us.
            guard let number, old != number else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            model.show(.text(tr("你是麥克風 \(number)", "You're mic \(number)"),
                             client.micsInRoom > 1 ? tr("包廂裡有 \(client.micsInRoom) 支麥克風", "\(client.micsInRoom) mics in the room") : nil),
                       seconds: 2.6)
        }
        .onAppear {
            // First time, nothing remembered: go straight to the camera.
            guard !autoScanned, !paired, client.state == .idle, RoomMemory.code == nil else { return }
            autoScanned = true
            showingScanner = true
        }
        .onChange(of: client.songEditPending) { _, pending in
            guard !pending, let addition = pendingAddition else { return }
            pendingAddition = nil
            let status = queuePosition(video: addition.video, savedID: addition.savedID)
                ?? tr("未能加入待播", "Couldn’t add to the queue")
            model.show(.text(status, addition.title))
        }
    }

    /// The remote fills the whole phone screen, edge to edge: the phone is the remote.
    private var remote: some View {
        GeometryReader { safe in
            let insets = safe.safeAreaInsets
            GeometryReader { proxy in
                // Laid out at 390 points wide, then scaled to fit any iPhone. On an iPad the remote
                // keeps a remote's shape, as big as fits, standing in the middle of the room.
                let scale = Self.scale(for: proxy.size)
                let height = proxy.size.height / scale
                face(height: height, top: insets.top / scale, bottom: insets.bottom / scale)
                    .frame(width: 390, height: height)
                    .scaleEffect(scale)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .ignoresSafeArea()
        }
    }

    /// Before pairing, the phone is the same remote: the metal plate and green screen say how to pair,
    /// and one big key opens the camera. The code can also be typed on the screen.
    private var pairing: some View {
        GeometryReader { safe in
            let insets = safe.safeAreaInsets
            GeometryReader { proxy in
                let scale = Self.scale(for: proxy.size)
                let height = proxy.size.height / scale
                pairingFace(height: height, top: insets.top / scale, bottom: insets.bottom / scale)
                    .frame(width: 390, height: height)
                    .scaleEffect(scale)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .ignoresSafeArea()
        }
    }

    private var finding: Bool { client.state == .searching || client.state == .connecting }

    /// Phones: full width. Wider screens (iPad): no taller than a tall phone's shape allows.
    static func scale(for size: CGSize) -> CGFloat {
        let wide = size.width / 390
        return size.width / max(size.height, 1) > 0.56 ? min(wide, size.height / 800) : wide
    }

    private func pairingFace(height: CGFloat, top: CGFloat, bottom: CGFloat) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                topCap.frame(height: 46)
                pairingScreen.frame(maxHeight: .infinity)
            }
            .padding(.top, max(top - 6, 8))
            .padding(.horizontal, 14)
            .padding(.bottom, 16)
            .background(BrushedPlate())
            .overlay(alignment: .bottomLeading) { Screw().padding(.leading, 5).padding(.bottom, 4) }
            .overlay(alignment: .bottomTrailing) { Screw().padding(.trailing, 5).padding(.bottom, 4) }
            .overlay(alignment: .bottom) { PlateSeam() }
            VStack(spacing: 14) {
                if finding {
                    Button {
                        model.press()
                        client.leave()
                    } label: {
                        Label(tr("取消", "Cancel"), systemImage: "xmark")
                            .font(RemoteFont.key(17))
                    }
                    .buttonStyle(RubberKey(color: RemoteColor.keyGrey, radius: 12, depth: 7))
                    .frame(height: 64)
                } else {
                    HStack(spacing: 12) {
                        Button(action: startScan) {
                            Label(tr("掃描配對碼", "Scan room code"), systemImage: "qrcode.viewfinder")
                                .font(RemoteFont.key(19))
                        }
                        .buttonStyle(RubberKey(color: RemoteColor.keyAmber, radius: 12, depth: 7))
                        .frame(height: 72)
                        // The manual: how to connect, in a little book.
                        Button {
                            model.press()
                            field = nil
                            manualOpen = true
                        } label: {
                            VStack(spacing: 2) {
                                Image(systemName: "book.closed.fill").font(.system(size: 19, weight: .bold))
                                Text(tr("說明", "HELP")).font(RemoteFont.key(12))
                            }
                        }
                        .buttonStyle(RubberKey(color: RemoteColor.keyGrey, radius: 12, depth: 7))
                        .frame(width: 72, height: 72)
                        .accessibilityLabel(tr("使用說明書", "Manual"))
                    }
                }
                Text(tr("配對一次就好。之後鎖定手機或關掉 App，回來時會自動連回同一個包廂。",
                        "You only pair once. Lock the phone or close the app, and it finds the same room again when you come back."))
                    .font(RemoteFont.print(12))
                    .foregroundStyle(RemoteColor.print.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 22)
            .padding(.top, 26)
            .padding(.bottom, max(bottom, 16) + 8)
        }
        .frame(height: height)
        .background(PlasticBody())
        .overlay { Sheen(strength: 0.1) }
        .overlay { ScreenRim() }
    }

    /// The green screen while not paired: what to do, step by step, and how it's going.
    private var pairingScreen: some View {
        let ink = RemoteColor.ink
        return ZStack(alignment: .topLeading) {
            LinearGradient(colors: [RemoteColor.lcdTop, RemoteColor.lcdBottom], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    Text(tr("配對", "PAIR"))
                        .font(RemoteFont.lcd(11, .heavy))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .foregroundStyle(RemoteColor.lcdTop)
                        .background(ink)
                    Spacer(minLength: 4)
                    SignalBars(level: finding ? 1 : 0)
                }
                .font(RemoteFont.lcd(11, .bold))
                Rectangle().fill(ink.opacity(0.55)).frame(height: 1).padding(.vertical, 4)
                Text(tr("連接包廂", "JOIN THE ROOM"))
                    .font(RemoteFont.lcd(22, .heavy))
                    .padding(.top, 4)
                VStack(alignment: .leading, spacing: 9) {
                    pairingStep(1, tr("手機和 Mac 連上同一個 Wi-Fi", "Put the phone and Mac on the same Wi‑Fi"))
                    pairingStep(2, tr("在 Mac 上打開 Roomtone", "Open Roomtone on the Mac"))
                    pairingStep(3, tr("按下方「掃描配對碼」，對準桌上或電視旁的 QR Code",
                                      "Tap Scan room code below and point it at the QR stand on the table or by the TV"))
                }
                .padding(.top, 12)
                Spacer(minLength: 10)
                // A big QR glyph in the screen's ink: what to look for on the Mac.
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 96, weight: .light))
                    .opacity(finding ? 0.5 : 0.3)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                Spacer(minLength: 10)
                pairingStatus
                Rectangle().fill(ink.opacity(0.55)).frame(height: 1).padding(.vertical, 6)
                HStack(spacing: 6) {
                    Text(tr("配對碼", "CODE")).font(RemoteFont.lcd(11, .heavy))
                    TextField("", text: $model.codeText,
                              prompt: Text(tr("或貼上配對碼", "or paste a code")).foregroundStyle(ink.opacity(0.45)))
                        .font(RemoteFont.lcd(13, .bold))
                        .focused($field, equals: .code)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.join).onSubmit(join)
                        .tint(ink)
                    if !model.codeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button(tr("連線", "JOIN"), action: join)
                            .font(RemoteFont.lcd(11, .bold))
                            .padding(.horizontal, 6)
                            .frame(minHeight: 30)
                            .foregroundStyle(RemoteColor.lcdTop)
                            .background(ink, in: RoundedRectangle(cornerRadius: 4))
                            .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .shadow(color: ink.opacity(0.22), radius: 0, x: 1, y: 1)  // LCD ghosting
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
    }

    private func pairingStep(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)")
                .font(RemoteFont.lcd(12, .heavy))
                .frame(width: 18, height: 18)
                .foregroundStyle(RemoteColor.lcdTop)
                .background(RemoteColor.ink, in: RoundedRectangle(cornerRadius: 3))
            Text(text)
                .font(RemoteFont.lcd(14, .bold))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One line at the bottom of the screen: connecting, or what went wrong, in the screen's own ink.
    @ViewBuilder private var pairingStatus: some View {
        if finding {
            HStack(spacing: 6) {
                ProgressView().tint(RemoteColor.ink).controlSize(.small)
                Text(client.reconnecting ? tr("正在連回上次的包廂…", "Finding your last room…") : tr("正在連線…", "Connecting…"))
                    .font(RemoteFont.lcd(13, .heavy))
            }
        } else if let message = scanError ?? issueMessage {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(RemoteFont.lcd(12, .bold))
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(tr("連上後，按「麥克風」就能開始唱。", "Once paired, tap MIC to start singing."))
                .font(RemoteFont.lcd(12, .bold))
                .opacity(0.75)
        }
    }

    private var issueMessage: String? {
        if case .issue(let message) = client.state { return message }
        return nil
    }

    // MARK: - The remote's face

    /// The top is a brushed-metal plate with the green screen, like the song machine's front;
    /// below it the keys sit in matte plastic.
    private func face(height: CGFloat, top: CGFloat, bottom: CGFloat) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                topCap.frame(height: 46)
                lcd.frame(maxHeight: .infinity)
            }
            .padding(.top, max(top - 6, 8))
            .padding(.horizontal, 14)
            .padding(.bottom, 16)
            .background(BrushedPlate())
            .overlay(alignment: .bottomLeading) { Screw().padding(.leading, 5).padding(.bottom, 4) }
            .overlay(alignment: .bottomTrailing) { Screw().padding(.trailing, 5).padding(.bottom, 4) }
            .overlay(alignment: .bottom) { PlateSeam() }
            VStack(spacing: 0) {
                deviceKeys.padding(.top, 22)
                playbackKeys.padding(.top, 16)
                auxiliaryKeys.padding(.top, 16)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, max(bottom, 12))
        }
        .frame(height: height)
        .background(PlasticBody())
        .overlay { Sheen(strength: 0.1) }
        .overlay { ScreenRim() }
    }

    private var topCap: some View {
        ZStack {
            HStack(alignment: .center) {
                // Printed like the song machine: ROOMTONE · KTV-2000 · 遙控器.
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("ROOMTONE").font(.system(size: 14, weight: .black)).tracking(2)
                        Text("KTV-2000").font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    }
                    HStack(spacing: 5) {
                        RainbowStripe()
                        Text(tr("點歌遙控器", "KARAOKE REMOTE")).font(.system(size: 8.5, weight: .heavy)).tracking(1)
                    }
                }
                .foregroundStyle(RemoteColor.silver)
                .shadow(color: .black.opacity(0.6), radius: 0, y: -0.7)
                .accessibilityElement(children: .combine)
                Spacer()
                if paired { leaveKey }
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
                if model.lyricsTiming, model.mode == .player, model.choosing == nil, !model.confirmLeave {
                    LyricsTimingScreen(client: client)
                } else {
                    pageView(page)
                }
                if paired {
                    Rectangle().fill(RemoteColor.ink.opacity(0.55)).frame(height: 1).padding(.top, 4)
                    queueReadout.padding(.top, 5)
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
                if let number = client.micNumber {
                    Text(tr("麥\(number)", "MIC\(number)"))
                        .padding(.horizontal, 3)
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(lineWidth: 1))
                }
                Text(client.state == .live ? tr("收音中", "Mic on") : tr("未開麥", "Mic off"))
                if client.mixer?.muted == true { Text(tr("Mac 靜音", "Mac muted")) }
            }
            SignalBars(level: paired ? 4 : (client.state == .searching || client.state == .connecting ? 1 : 0))
        }
        .font(RemoteFont.lcd(11, .bold))
    }

    private var queueReadout: some View {
        let queue = client.songs
        let current = client.player?.title ?? queue?.current.map(songTitle)
        let nextEntry = queue?.upcoming.first
        return VStack(spacing: 3) {
            readoutLine(tr("正在唱", "NOW"), title: current ?? tr("請點歌", "Pick a song"))
            HStack(spacing: 6) {
                readoutLine(tr("下一首", "NEXT"), title: nextEntry.map(songTitle) ?? tr("待播清單是空的", "Queue empty"))
                if let nextEntry {
                    Button { next(expected: nextEntry.id) } label: {
                        Label(current == nil ? tr("播放", "Play") : tr("切歌", "Skip"),
                              systemImage: current == nil ? "play.fill" : "forward.end.fill")
                            .font(RemoteFont.lcd(11, .bold))
                            .padding(.horizontal, 6)
                            .frame(minHeight: 32)
                            .foregroundStyle(RemoteColor.lcdTop)
                            .background(RemoteColor.ink, in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(songTitle(nextEntry))
                    .disabled(client.songEditPending)
                }
            }
        }
    }

    private func readoutLine(_ label: String, title: String) -> some View {
        HStack(spacing: 6) {
            Text(label).font(RemoteFont.lcd(10, .heavy)).frame(width: 44, alignment: .leading)
            Text(title).font(RemoteFont.lcd(12, .bold)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func songTitle(_ entry: KaraokeQueue.Entry) -> String {
        entry.title(in: client.library ?? [])
    }

    private var modeName: String {
        if model.confirmLeave { return tr("離開", "Leave") }
        switch model.mode {
        case .search: return tr("點歌", "Songs")
        case .upNext: return tr("待播", "Queue")
        case .sound: return tr("音效", "Sound")
        case .player: return tr("播放", "Playback")
        }
    }

    // MARK: - Pages

    private struct Row: Identifiable {
        let id: String
        var text: String
        var right = ""
        /// A second, smaller line: the channel, or where the song comes from.
        var detail: String?
        /// Shows the video's picture beside the line.
        var thumb: YouTubeVideo?
        var action: (() -> Void)?
        var addToQueue: (() -> Void)?
        /// For a level or setting: tap − or + on the line (or press ◀ ▶) to change it.
        var adjust: ((Int) -> Void)?
    }

    private struct Page {
        var title = ""
        var right = ""
        /// A bigger picture of the song under the title, on the page that asks what to do with it.
        var thumb: YouTubeVideo?
        var subtitle: String?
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
        case .search: return model.page.map(songBookPage) ?? songsPage()
        case .upNext: return upNextPage()
        case .sound: return soundPage()
        case .player: return playerPage()
        }
    }

    /// 點歌: one page to find a song. Type to search My songs, the catalog and YouTube at once;
    /// with nothing typed, the song book is right below the search line.
    private func songsPage() -> Page {
        var page = Page(title: tr("點歌", "Pick a song"), field: .search)
        let text = model.searchText
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if let library = client.library, !library.isEmpty {
                page.rows.append(contentsOf: library.prefix(3).map(savedRow))
                page.rows.append(Row(id: "mac", text: tr("▣ 我的歌曲", "▣ My songs"), right: "\(library.count) ▸",
                                     action: { model.page = RemoteModel.macPage }))
            }
            // Your own Apple Music and Spotify, on this phone. Picking a song searches YouTube for its MV.
            page.rows.append(Row(id: "my-a", text: tr("♥ 我的 Apple Music", "♥ My Apple Music"),
                                 right: music.appleConnected ? "\(music.apple.count) ▸" : tr("連接 ▸", "Connect ▸"),
                                 action: { model.page = Self.myMusicPage(.appleMusic) }))
            if client.spotifyClientID != nil || music.spotifyLinked {
                page.rows.append(Row(id: "my-s", text: tr("♥ 我的 Spotify", "♥ My Spotify"),
                                     right: music.spotifyLinked ? "\(music.spotify.count) ▸" : tr("連接 ▸", "Connect ▸"),
                                     action: { model.page = Self.myMusicPage(.spotify) }))
            }
            // The favorites of whoever runs the room, from the Mac.
            for (source, name) in [(FavoriteSong.Source.appleMusic, "Apple Music"), (.spotify, "Spotify")] {
                let count = (client.favorites ?? []).filter { $0.source == source }.count
                if count > 0 {
                    page.rows.append(Row(id: "fav-" + source.rawValue, text: "▣ Mac · " + name, right: "\(count) ▸",
                                         action: { model.page = Self.favoritesPage(source) }))
                }
            }
            if !history.songs.isEmpty {
                page.rows.append(Row(id: "recent", text: tr("★ 最近唱過", "★ Recent"), right: "\(history.recent.count) ▸",
                                     action: { model.page = RemoteModel.recentPage }))
            }
            for singer in history.singers {
                page.rows.append(Row(id: "s-" + singer.name, text: "♪ " + singer.name, right: "\(singer.count) ▸",
                                     action: { model.page = singer.name }))
            }
            page.notes = [tr("點上面的搜尋列，輸入歌名、歌手或歌號，也能貼 YouTube 連結。",
                             "Tap the search line to type a song, artist or number, or paste a YouTube link.")]
            if page.rows.isEmpty {
                page.notes.append(tr("想唱歌就按中間的「麥克風」。", "To sing, tap the big MIC key."))
            }
            return page
        }
        if SongNumber.isNumber(trimmed) {
            // A 歌號 from the TV or the song book.
            if let song = client.library?.first(where: { $0.number == trimmed }) {
                page.rows = [savedRow(song)]
            } else {
                page.notes = [tr("查無此歌號", "No song with that number")]
            }
            return page
        }
        if let video = YouTubeVideo(link: text) {
            let track = KaraokeTrack(video: video)
            page.rows = [videoRow("link", video: video, title: track.name, channel: track.artist,
                                  detail: tr("YouTube 連結", "YouTube link"))]
            return page
        }
        // Songs on the Mac first, since they play at once with karaoke; then the catalog and YouTube.
        var seen = Set<String>()
        let lower = trimmed.lowercased()
        for song in (client.library ?? []).filter({ $0.title.lowercased().contains(lower) }).prefix(8) {
            page.rows.append(savedRow(song))
            if let video = song.video { seen.insert(video.id) }
        }
        for track in KaraokeTrack.search(text) where seen.insert(track.video.id).inserted {
            page.rows.append(videoRow("c-" + track.id, video: track.video, title: track.name, channel: track.artist))
        }
        if search.hasKey {
            if search.shows(text) {
                if search.searching {
                    page.notes.append(tr("搜尋 YouTube 中…", "Searching YouTube…"))
                } else if let failure = search.failure {
                    page.notes.append(Self.message(failure))
                } else if search.results.isEmpty {
                    page.notes.append(tr("YouTube 找不到影片，換個字試試。", "No videos found. Try another search."))
                }
                for result in search.results where seen.insert(result.video.id).inserted {
                    page.rows.append(videoRow("y-" + result.id, video: result.video, title: result.title, channel: result.channel))
                }
            } else {
                page.rows.append(Row(id: "search", text: tr("🔍 搜尋 YouTube", "🔍 Search YouTube"), right: "▸",
                                     action: { submitSearch() }))
            }
        }
        if let url = KaraokeTrack.searchURL(text) {
            page.rows.append(Row(id: "open", text: tr("在 YouTube App 開啟 ↗", "Open in YouTube ↗"), action: { openURL(url) }))
        }
        page.right = counter(page.rows)
        return page
    }

    /// A song saved on the Mac: its picture, 歌號, and whether it's ready to sing without the singer.
    private func savedRow(_ song: LibrarySong) -> Row {
        let ready = song.backing ? tr("伴唱可用", "karaoke ready") : tr("原唱", "with vocals")
        let position = queuePosition(video: song.video, savedID: song.id)
        return Row(id: "m-" + song.id, text: song.title, right: position ?? "",
                   detail: song.number + " · " + ready, thumb: song.video,
                   action: {
                       field = nil
                       model.choosing = .init(title: song.title, channel: nil, video: song.video, savedID: song.id)
                   },
                   addToQueue: position == nil ? { addSaved(song.id, title: song.title, video: song.video) } : nil)
    }

    private func videoRow(_ id: String, video: YouTubeVideo, title: String, channel: String?, detail: String? = nil) -> Row {
        let position = queuePosition(video: video)
        return Row(id: id, text: title, right: position ?? "", detail: detail ?? channel, thumb: video,
                   action: { choose(video, title: title, channel: channel) },
                   addToQueue: position == nil ? { add(video, title: title, channel: channel) } : nil)
    }

    private static func favoritesPage(_ source: FavoriteSong.Source) -> String { "\u{1}fav-" + source.rawValue }
    private static func myMusicPage(_ source: FavoriteSong.Source) -> String { "\u{1}my-" + source.rawValue }

    /// Your own Apple Music or Spotify songs: connect first, then tap a song to find its MV.
    private func myMusicPage(_ source: FavoriteSong.Source) -> Page {
        let apple = source == .appleMusic
        var page = Page(title: "◀ ♥ " + (apple ? tr("我的 Apple Music", "My Apple Music") : tr("我的 Spotify", "My Spotify")))
        let status = apple ? music.appleStatus : music.spotifyStatus
        let connected = apple ? music.appleConnected : music.spotifyLinked
        let songs = apple ? music.apple : music.spotify
        if case .failed(let problem) = status { page.notes.append("⚠︎ " + problem) }
        if status == .loading { page.notes.append(tr("載入中…", "Loading…")) }
        if !connected || songs.isEmpty {
            if apple {
                page.rows.append(Row(id: "connect-a", text: tr("連接我的 Apple Music", "Connect Apple Music"), right: "▸",
                                     action: { music.refreshApple() }))
                page.notes.append(tr("會讀「喜好項目」和最常聽的歌。要包含 Apple Music 的歌，請在「音樂」打開「同步資料庫」。",
                                     "Reads Favorite Songs and your most played songs. To include Apple Music songs, turn on Sync Library in Music."))
            } else {
                page.rows.append(Row(id: "connect-s", text: tr("用 Spotify 登入", "Sign in with Spotify"), right: "▸",
                                     action: { music.setSpotifyClientID(client.spotifyClientID); music.connectSpotify() }))
                page.notes.append(tr("房主要先把你的 Spotify 帳號 email 加進他的 Spotify App 名單（最多 5 人）。",
                                     "The host must first add your Spotify email to their Spotify app's list (5 people at most)."))
            }
            return page
        }
        page.rows = songs.map { song in
            Row(id: "f-" + song.id, text: song.title, right: "🔍", detail: song.artist, action: { findMV(song) })
        }
        page.right = counter(page.rows)
        page.rows.append(Row(id: "refresh", text: tr("↻ 重新整理", "↻ Refresh"),
                             action: { apple ? music.refreshApple() : music.refreshSpotify() }))
        page.rows.append(Row(id: "disconnect", text: tr("中斷連接", "Disconnect"),
                             action: { apple ? music.disconnectApple() : music.disconnectSpotify() }))
        page.notes.insert(tr("點一首歌找它的 MV，再按 ＋ 加入待播。", "Tap a song to find its MV, then tap ＋ to queue it."), at: 0)
        return page
    }

    /// A shelf of the song book: My songs, Apple Music or Spotify favorites, Recent, or one singer's songs.
    private func songBookPage(_ open: String) -> Page {
        if open == Self.myMusicPage(.appleMusic) { return myMusicPage(.appleMusic) }
        if open == Self.myMusicPage(.spotify) { return myMusicPage(.spotify) }
        for (source, name) in [(FavoriteSong.Source.appleMusic, "Apple Music"), (.spotify, "Spotify")]
        where open == Self.favoritesPage(source) {
            var page = Page(title: "◀ ▣ Mac · " + name)
            page.rows = (client.favorites ?? []).filter { $0.source == source }.map { song in
                Row(id: "f-" + song.id, text: song.title, right: "🔍", detail: song.artist,
                    action: { findMV(song) })
            }
            page.right = counter(page.rows)
            page.notes = [page.rows.isEmpty ? tr("這裡還沒有歌。", "No songs here yet.")
                                            : tr("點一首歌，找它的 MV。", "Tap a song to find its MV.")]
            return page
        }
        if open == RemoteModel.macPage {
            var page = Page(title: tr("◀ 我的歌曲", "◀ My songs"))
            let songs = client.library ?? []
            page.rows = songs.map(savedRow)
            page.right = counter(page.rows)
            if client.library == nil {
                page.notes = [tr("正在載入 Mac 的歌曲…", "Loading songs from Mac…")]
            } else if songs.isEmpty {
                page.notes = [tr("Mac 上還沒有歌。", "No songs saved on the Mac yet.")]
            }
            return page
        }
        let recent = open == RemoteModel.recentPage
        let songs = recent ? history.recent : history.songs(by: open)
        var page = Page(title: "◀ " + (recent ? tr("最近唱過", "Recent") : open))
        page.rows = songs.map { song in
            videoRow(song.id, video: song.video, title: song.title, channel: nil)
        }
        page.right = counter(page.rows)
        if songs.isEmpty { page.notes = [tr("這裡還沒有歌。", "No songs here yet.")] }
        return page
    }

    private func upNextPage() -> Page {
        var page = Page(title: tr("待播清單", "Queue"))
        guard let queue = client.songs else { return page }
        if let current = queue.current {
            page.rows.append(Row(id: "now", text: songTitle(current), right: tr("現在", "NOW"),
                                 detail: tr("▶ 正在唱", "▶ Now singing"), thumb: current.video))
        }
        for (index, entry) in queue.upcoming.enumerated() {
            let right = index == 0 ? (queue.current == nil ? tr("播放", "PLAY") : tr("下一首", "NEXT")) : "▸"
            page.rows.append(Row(id: entry.id.uuidString, text: songTitle(entry), right: right,
                                 detail: tr("第 \(index + 1) 首", "No. \(index + 1)"), thumb: entry.video,
                                 action: { model.press()
                                           model.choosing = .init(title: songTitle(entry), channel: nil, video: entry.video,
                                                                  savedID: nil, entry: entry.id, place: index) }))
        }
        page.right = "\(queue.upcoming.count)"
        if queue.upcoming.isEmpty {
            page.notes = [tr("待播清單是空的。", "Your queue is empty.")]
        }
        return page
    }

    /// A picked song: 點播 puts it in line, 插播 sings it now.
    private func choicePage(_ choice: RemoteModel.Choice) -> Page {
        var page = Page(title: "◀ " + choice.title, thumb: choice.video, subtitle: choice.channel)
        if let entry = choice.entry {
            // A song already waiting in line.
            let place = client.songs?.upcoming.firstIndex(where: { $0.id == entry })
            if place == 0 {
                let first = client.songs?.current == nil
                page.rows.append(Row(id: "now", text: first ? tr("開始播放", "Play") : tr("切歌，現在唱", "Skip to it now"),
                                     right: "▶", action: { model.choosing = nil; next(expected: entry) }))
            } else if place != nil {
                page.rows.append(Row(id: "front", text: tr("插播（下一首唱）", "Play next"), right: "⇡",
                                     action: { send(.moveToFront(entry), tr("已插播 ⇡", "Moved up ⇡"), choice.title) }))
            }
            page.rows.append(Row(id: "remove", text: tr("刪除", "Remove"), right: "✕",
                                 action: { send(.remove(entry), tr("已刪除", "Removed"), choice.title) }))
            return page
        }
        let position = queuePosition(video: choice.video, savedID: choice.savedID)
        if position == nil {
            if let id = choice.savedID {
                page.rows.append(Row(id: "add", text: tr("加入待播", "Add to queue"),
                                     action: { addSaved(id, title: choice.title, video: choice.video) }))
                page.rows.append(Row(id: "next", text: tr("插播（下一首唱）", "Play next"), right: "⇡",
                                     action: { send(.addSavedNext(id), tr("已插播 ⇡", "Plays next ⇡"), choice.title) }))
            } else if let video = choice.video {
                page.rows.append(Row(id: "add", text: tr("加入待播", "Add to queue"),
                                     action: { add(video, title: choice.title, channel: choice.channel) }))
                page.rows.append(Row(id: "next", text: tr("插播（下一首唱）", "Play next"), right: "⇡",
                                     action: { addNext(video, title: choice.title, channel: choice.channel) }))
            }
        } else {
            page.rows.append(Row(id: "add", text: position ?? ""))
        }
        page.rows.append(Row(id: "now", text: tr("立即播放", "Play now"), right: "▶", action: { playNow(choice) }))
        page.notes = [tr("立即播放會取代現在的歌曲。", "Play now replaces the current song.")]
        return page
    }

    /// The song on stage: pause, seek, key, vocals, lyrics and the big video, without walking to the Mac.
    /// 更多 (⋯): what has no key of its own on the remote. Pause, lyrics, 原唱/伴唱 and skip are keys outside.
    private func playerPage() -> Page {
        guard let state = client.player, let title = state.title else {
            var page = Page(title: tr("更多", "More"))
            page.notes = [paired ? tr("現在沒有在播歌。", "Nothing is playing.") : tr("未連線", "Not connected")]
            return page
        }
        var page = Page(title: title)
        if state.saved {
            page.right = PlayerState.time(state.position) + "/" + PlayerState.time(state.duration)
            page.rows.append(Row(id: "seek", text: tr("倒退/快轉", "Rewind/FF"), right: tr("10秒", "10 s"),
                                 action: { control(.forward10) },
                                 adjust: { control($0 < 0 ? .back10 : .forward10) }))
            page.rows.append(Row(id: "replay", text: tr("重唱", "Start over"), right: "⟲", action: { control(.replay) }))
            page.rows.append(Row(id: "key", text: tr("音調", "Key"),
                                 right: state.semitones == 0 ? tr("原調", "0") : String(format: "%+d", state.semitones),
                                 action: { control(.keyReset) },
                                 adjust: { control($0 < 0 ? .keyDown : .keyUp) }))
            if state.lyricsAvailable {
                page.rows.append(Row(id: "ltime", text: tr("歌詞對時", "Line up lyrics"),
                                     right: abs(state.lyricsOffset) < 0.05 ? "▸" : LyricsLines.label(state.lyricsOffset) + " ▸",
                                     action: openLyricsTiming))
                page.rows.append(Row(id: "lsize", text: tr("歌詞大小", "Lyrics size"),
                                     right: "\(Int((state.lyricsSize * 100).rounded()))%", action: { control(.lyricsBigger) },
                                     adjust: { control($0 < 0 ? .lyricsSmaller : .lyricsBigger) }))
            }
        }
        page.rows.append(Row(id: "big", text: state.bigVideo ? tr("回到電視", "Back to TV") : tr("全螢幕播放", "Fill the screen"),
                             right: "⛶", action: { control(.bigVideo) }))
        page.notes = state.saved ? [tr("點一下就能用，按 − ＋ 調整", "Tap a line to use it. Tap − or + to change.")]
                                 : [tr("YouTube 直播只能切歌或全螢幕。", "YouTube streams can only skip or fill the screen.")]
        return page
    }

    private func soundPage() -> Page {
        let mixer = client.mixer ?? MixerLevels()
        var page = Page(title: tr("音效", "Voice settings"))
        page.rows = [
            Row(id: "music", text: tr("音樂", "Music"), right: Self.levelText(.music, mixer.level(.music)),
                adjust: { change(.music, by: 0.05 * Double($0)) }),
            Row(id: "mic", text: tr("麥克風", "Mic"), right: Self.levelText(.mic, mixer.level(.mic)),
                adjust: { change(.mic, by: 0.05 * Double($0)) }),
            Row(id: "echo", text: tr("迴音", "Echo"), right: Self.levelText(.echo, mixer.level(.echo)),
                action: { change(.echo, by: 0.05) }, adjust: { change(.echo, by: 0.05 * Double($0)) }),
            Row(id: "reverb", text: tr("殘響", "Reverb"), right: Self.levelText(.reverb, mixer.level(.reverb)),
                action: { change(.reverb, by: 0.05) }, adjust: { change(.reverb, by: 0.05 * Double($0)) }),
            Row(id: "sound", text: tr("音場", "Preset"), right: mixer.sound.title, action: { cycleSound() },
                adjust: { cycleSound(by: $0) }),
            Row(id: "effect", text: tr("效果強度", "Effect"), right: Self.levelText(.effect, mixer.level(.effect)),
                action: { change(.effect, by: 0.05) }, adjust: { change(.effect, by: 0.05 * Double($0)) }),
            Row(id: "clean", text: tr("降噪", "Cleanup"), right: Self.levelText(.noiseReduction, mixer.level(.noiseReduction)),
                action: { change(.noiseReduction, by: 0.05) }, adjust: { change(.noiseReduction, by: 0.05 * Double($0)) }),
            Row(id: "mute", text: tr("Mac 人聲靜音", "Mute voice on Mac"), right: mixer.muted ? tr("開", "ON") : tr("關", "OFF"), action: { toggleMute() }),
        ]
        page.notes = [tr("按 − ＋ 調整", "Tap − or + to change")]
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
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(page.title).lineLimit(1)
                Spacer(minLength: 4)
                Text(page.right)
            }
            .font(RemoteFont.lcd(13, .heavy))
            if let thumb = page.thumb {
                HStack(alignment: .top, spacing: 8) {
                    VideoThumb(video: thumb, width: 112)
                    if let subtitle = page.subtitle {
                        Text(subtitle).font(RemoteFont.lcd(12, .medium)).lineLimit(3)
                    }
                }
                .padding(.vertical, 3)
            }
            if page.field == .search { searchLine }
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(page.rows.enumerated()), id: \.element.id) { index, row in
                            rowView(row, selected: tappedRow == row.id) {
                                guard let action = row.action else { return }
                                model.selection = index
                                model.press()
                                KeyFeel.key()
                                tappedRow = row.id
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                    if tappedRow == row.id { tappedRow = nil }
                                }
                                action()
                            }
                            .id(row.id)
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
            }
        }
    }

    private func rowView(_ row: Row, selected: Bool, open: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            if row.action != nil {
                Button(action: open) { rowTitle(row) }.buttonStyle(.plain)
            } else {
                rowTitle(row)
            }
            if let add = row.addToQueue {
                Button(action: add) {
                    Text(tr("加入待播", "Add to queue"))
                        .font(RemoteFont.lcd(11, .heavy))
                        .padding(.horizontal, 7)
                        .frame(minHeight: 38)
                        .foregroundStyle(RemoteColor.lcdTop)
                        .background(RemoteColor.ink, in: RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .opacity(client.songEditPending ? 0.55 : 1)
                .disabled(client.songEditPending)
                .accessibilityHint(row.text)
            } else if let adjust = row.adjust {
                stepButton("−") { model.press(); adjust(-1) }
                Text(row.right).lineLimit(1).layoutPriority(1).frame(minWidth: 44)
                stepButton("+") { model.press(); adjust(1) }
            } else if !row.right.isEmpty {
                Text(row.right).font(RemoteFont.lcd(11, .heavy)).lineLimit(1).layoutPriority(1)
            }
        }
        .font(RemoteFont.lcd(15, .semibold))
        .foregroundStyle(selected ? (model.lit ? RemoteColor.lcdTop : RemoteColor.lcdOffTop) : RemoteColor.ink)
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .frame(minHeight: 36)
        .background(selected ? RemoteColor.ink : .clear)
        .overlay(alignment: .bottom) {
            Rectangle().fill(RemoteColor.ink.opacity(0.18)).frame(height: 1)
        }
    }

    private func rowTitle(_ row: Row) -> some View {
        HStack(spacing: 7) {
            if let thumb = row.thumb { VideoThumb(video: thumb, width: 52) }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.text).lineLimit(row.thumb == nil ? 1 : 2)
                    .font(RemoteFont.lcd(row.thumb == nil ? 15 : 13, .semibold))
                if let detail = row.detail {
                    Text(detail).font(RemoteFont.lcd(10.5, .medium)).opacity(0.78).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Text(symbol)
            .font(RemoteFont.lcd(17, .heavy))
            .frame(width: 30, height: 26)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(lineWidth: 1.2))
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(symbol == "+" ? tr("增加", "More") : tr("減少", "Less"))
    }

    private var searchLine: some View {
        HStack(spacing: 5) {
            Text("▸")
            TextField("", text: $model.searchText,
                      prompt: Text(tr("搜尋歌名、歌手、歌號", "Search song, artist, number")).foregroundStyle(RemoteColor.ink.opacity(0.38)))
                .focused($field, equals: .search)
                .textFieldStyle(.plain)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { submitSearch() }
                .onChange(of: model.searchText) { _, _ in model.selection = 0 }
                .accessibilityLabel(tr("搜尋歌曲", "Search songs"))
            if !model.searchText.isEmpty {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 17))
                    .opacity(0.7)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
                    .onTapGesture { model.press(); model.searchText = ""; model.page = nil }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(tr("清除", "Clear"))
            } else {
                Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .bold)).opacity(0.55)
            }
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
                    flashText(title, detail, icon: nil)
                case .hint(let title, let detail):
                    flashText(title, detail, icon: "exclamationmark.triangle.fill")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Lit letters on dark ink, the screen's own reverse video, so a message stands out from the list.
            .foregroundStyle(model.lit ? RemoteColor.lcdTop : RemoteColor.lcdOffTop)
            .background(RemoteColor.ink.opacity(0.94), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(RemoteColor.lcdTop.opacity(0.35), lineWidth: 1).padding(2))
            .padding(.horizontal, 2)
            .padding(.bottom, 4)
            .transition(.opacity)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    private func flashText(_ title: String, _ detail: String?, icon: String?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if let icon { Image(systemName: icon).font(.system(size: 15, weight: .heavy)).padding(.top, 2) }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(RemoteFont.lcd(17, .heavy)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail).font(RemoteFont.lcd(13, .semibold)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        .opacity(0.9)
                }
            }
        }
    }

    // MARK: - Keys

    private var deviceKeys: some View {
        HStack(spacing: 9) {
            deviceKey("Songs", "點歌", icon: "magnifyingglass", on: model.mode == .search, color: RemoteColor.keyAmber) { setMode(.search) }
            deviceKey("Queue", "待播", icon: "list.bullet", on: model.mode == .upNext, color: RemoteColor.keyAmber) { setMode(.upNext) }
            deviceKey("Playback", "播放", icon: "play.rectangle", on: model.mode == .player, color: RemoteColor.keyGrey) { setMode(.player) }
            deviceKey("Sound", "音效", icon: "slider.vertical.3", on: model.mode == .sound, color: RemoteColor.keyGrey) { setMode(.sound) }
        }
    }

    /// The MIC key is the biggest key, in the middle: a deep red round key in a chrome ring, with an ON AIR light.
    /// One tap turns the mic on and turns the phone into the mic; on and off are on the mic itself.
    private var micKey: some View {
        let live = client.state == .live
        let macMuted = client.mixer?.muted == true
        let side: CGFloat = 74
        let status = macMuted ? tr("Mac 已靜音", "Mac muted")
            : live ? tr("收音中", "On air") : tr("未開麥", "Mic off")
        return VStack(spacing: 7) {
            Label(status, systemImage: "circle.fill")
                .font(RemoteFont.print(12))
                .foregroundStyle(macMuted ? RemoteColor.amber : live ? RemoteColor.led : RemoteColor.print)
            Button {
                model.press()
                field = nil
                guard paired else { return model.show(.text(tr("請先連上 Mac", "Pair with the Mac first"), nil)) }
                if client.state == .ready { client.toggleMic() }
                flip()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: live ? "mic.fill" : "mic").font(.system(size: 22, weight: .bold))
                    Text(client.micNumber.map { tr("麥克風 \($0)", "MIC \($0)") } ?? tr("麥克風", "MIC"))
                        .font(RemoteFont.key(11)).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            .buttonStyle(RubberKey(color: live ? Color(red: 0.80, green: 0.24, blue: 0.20) : RemoteColor.keyRed,
                                   radius: side / 2, depth: 7))
            .frame(width: side, height: side)
            .background {
                // A chrome ring, like the head of a KTV mic.
                Circle()
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.8), Color(white: 0.42), .white.opacity(0.55)],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 2.5)
                    .padding(-5)
                    .shadow(color: live ? RemoteColor.led.opacity(0.8) : .clear, radius: 10)
            }
            .accessibilityLabel(tr("麥克風", "Microphone"))
            .accessibilityValue(status)
            .accessibilityHint(tr("打開麥克風並切換到麥克風畫面", "Turns the mic on and shows the mic"))
        }
    }

    private func deviceKey(_ name: String, _ chinese: String, icon: String, on: Bool, color: Color,
                           action: @escaping () -> Void) -> some View {
        VStack(spacing: 5) {
            Circle()
                .fill(on ? RemoteColor.lampRed : Color(red: 0.22, green: 0.05, blue: 0.04))
                .overlay(Circle().strokeBorder(.black.opacity(0.5), lineWidth: 0.5))
                .frame(width: 6, height: 6)
                .shadow(color: on ? RemoteColor.lampRed : .clear, radius: 4)
            Button(action: action) {
                VStack(spacing: 2) {
                    Image(systemName: icon).font(.system(size: 13, weight: .heavy))
                    Text(tr(chinese, name)).font(RemoteFont.key(13)).lineLimit(1).minimumScaleFactor(0.75)
                }
            }
            .buttonStyle(RubberKey(color: color, radius: 10))
            .frame(height: 50)
            .accessibilityLabel(tr(chinese, name))
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }

    private var playbackKeys: some View {
        HStack(alignment: .bottom, spacing: 10) {
            pauseKey
            micKey.frame(maxWidth: .infinity)
            lyricsKey
        }
    }

    private var auxiliaryKeys: some View {
        HStack(alignment: .bottom, spacing: 8) {
            smallKey("‹ Back", "‹ 返回") { back() }
            Spacer(minLength: 0)
            vocalsKey
            Spacer(minLength: 0)
            Button {
                model.press()
                field = nil
                withAnimation(.easeOut(duration: 0.2)) { CheersCenter.shared.raising = true }
            } label: {
                Label(tr("乾杯", "Cheers"), systemImage: "mug.fill")
                    .font(RemoteFont.key(13))
            }
            .buttonStyle(RubberKey(color: RemoteColor.keyAmber, radius: 10))
            .frame(width: 96, height: 44)
        }
        .padding(.top, 4)
    }

    /// 原唱/伴唱, like the key on a KTV remote. The lit word is what's heard now;
    /// the small print above says whether karaoke is ready, being made, or can't be made.
    private var vocalsKey: some View {
        let state = client.player ?? PlayerState()
        let singer = state.singerOn
        let lamp = state.vocals == .karaoke ? RemoteColor.amber : state.vocals == .making ? RemoteColor.cyanLamp : Color.black.opacity(0.55)
        let off = [.backing, .youtube, .unavailable, .none].contains(state.vocals)
        return Button { vocals() } label: {
            HStack(spacing: 6) {
                Text(tr("原唱", "VOX")).opacity(singer ? 1 : 0.4)
                Rectangle().frame(width: 1.2, height: 15).opacity(0.45)
                Text(tr("伴唱", "KTV")).opacity(singer ? 0.4 : 1)
            }
            .font(RemoteFont.key(13))
        }
        .buttonStyle(RubberKey(color: RemoteColor.keyGreen, radius: 10))
        .frame(width: 104, height: 46)
        .opacity(off ? 0.7 : 1)
        .overlay(alignment: .top) {
            HStack(spacing: 4) {
                Circle().fill(lamp).frame(width: 5, height: 5).shadow(color: lamp, radius: state.vocals == .karaoke ? 3 : 0)
                Text(state.vocalsCaption)
                    .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                    .foregroundStyle(state.vocals == .karaoke ? RemoteColor.amber : RemoteColor.print.opacity(0.7))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(width: 110)
            .offset(y: -18)
            .allowsHitTesting(false)
        }
        .accessibilityLabel(tr("原唱/伴唱", "Vocals or karaoke"))
        .accessibilityValue(state.vocalsCaption)
    }

    /// A small key on the top of the remote to leave the room.
    private var leaveKey: some View {
        Button {
            model.press()
            field = nil
            model.confirmLeave = true
        } label: {
            Image(systemName: "power").font(.system(size: 12, weight: .heavy))
        }
        .buttonStyle(RubberKey(color: RemoteColor.keyBlue, radius: 15, depth: 4))
        .frame(width: 34, height: 30)
        .padding(.trailing, 8)
        .accessibilityLabel(tr("離開包廂", "Leave the room"))
    }

    private func smallKey(_ name: String, _ chinese: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(tr(chinese, name)).font(RemoteFont.key(14)) }
            .buttonStyle(RubberKey(color: RemoteColor.keyGrey, radius: 10))
            .frame(width: 96, height: 44)
            .accessibilityLabel(tr(chinese, name))
    }

    /// Pause and play the song on the Mac. Only saved songs can pause from here.
    private var pauseKey: some View {
        let state = client.player
        let playing = state?.playing ?? false
        return Button { control(.playPause) } label: {
            HStack(spacing: 5) {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 12, weight: .heavy))
                Text(playing ? tr("暫停", "PAUSE") : tr("播放", "PLAY")).font(RemoteFont.key(13))
            }
        }
        .buttonStyle(RubberKey(color: RemoteColor.keyYellow, radius: 11, ink: RemoteColor.darkInk))
        .frame(width: 104, height: 52)
        .opacity(state?.saved == true ? 1 : 0.55)
        .accessibilityLabel(playing ? tr("暫停", "Pause") : tr("播放", "Play"))
    }

    /// Lyrics on and off, with a lamp that's lit while they show.
    /// Opens 歌詞對時, where the lyrics can be dragged into line with the singing.
    private func openLyricsTiming() {
        model.press()
        guard client.player?.saved == true, client.player?.lyricsAvailable == true else {
            return model.show(.text(tr("這首沒有歌詞", "No lyrics for this song"), nil))
        }
        field = nil
        model.choosing = nil
        model.confirmLeave = false
        model.mode = .player
        model.lyricsTiming = true
    }

    private var lyricsKey: some View {
        let state = client.player
        let shown = state?.lyricsShown == true
        return Button {
            // A long press opens 歌詞對時 instead.
            if lyricsHeld { lyricsHeld = false; return }
            control(.lyrics)
        } label: {
            HStack(spacing: 6) {
                Circle().fill(shown ? RemoteColor.amber : Color.black.opacity(0.55)).frame(width: 6, height: 6)
                    .shadow(color: shown ? RemoteColor.amber : .clear, radius: 3)
                Text(tr("歌詞", "LYRICS")).font(RemoteFont.key(13))
                Text(shown ? tr("開", "ON") : tr("關", "OFF")).font(RemoteFont.key(11)).opacity(0.75)
            }
        }
        .buttonStyle(RubberKey(color: RemoteColor.keyGrey, radius: 11))
        .frame(width: 104, height: 52)
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
            lyricsHeld = true
            KeyFeel.switchClick()
            openLyricsTiming()
        })
        .accessibilityAction(named: tr("歌詞對時", "Line up lyrics")) { openLyricsTiming() }
        .opacity(state?.lyricsAvailable == true ? 1 : 0.55)
        .accessibilityLabel(tr("歌詞", "Lyrics"))
        .accessibilityValue(shown ? tr("開", "On") : tr("關", "Off"))
    }

    // MARK: - What the keys do

    private func setMode(_ mode: RemoteModel.Mode) {
        model.press()
        field = nil
        model.confirmLeave = false
        model.choosing = nil
        model.page = nil
        let changed = model.mode != mode
        model.mode = mode
        guard changed else { return }
        switch mode {
        case .search: model.teach("search", tr("點歌", "SONGS"), tr("輸入歌名、歌手或歌號，選一首就能點播或插播", "Type a song, artist or number, then pick one to queue or sing now"))
        case .upNext: model.teach("upNext", tr("待播", "QUEUE"), tr("排隊中的歌。選一首可以插播或刪除", "Songs waiting their turn. Pick one to move it up or remove it"))
        case .player: model.teach("player", tr("播放", "PLAYBACK"), tr("暫停、快轉、音調和歌詞大小", "Pause, skip ahead, key and lyric size"))
        case .sound: model.teach("sound", tr("音效", "SOUND"), tr("上下選一項，左右調大小：音樂、麥克風、回音", "Up and down to pick, left and right to adjust: music, mic, echo"))
        default: break
        }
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
            case "echo": change(.echo, by: 0.05 * Double(step))
            case "reverb": change(.reverb, by: 0.05 * Double(step))
            case "effect": change(.effect, by: 0.05 * Double(step))
            case "clean": change(.noiseReduction, by: 0.05 * Double(step))
            case "mute": toggleMute()
            default: break
            }
        case .player:
            switch page().rows[safe: picked(page().rows) ?? -1]?.id {
            case "seek": control(step < 0 ? .back10 : .forward10)
            case "key": control(step < 0 ? .keyDown : .keyUp)
            case "lsize": control(step < 0 ? .lyricsSmaller : .lyricsBigger)
            case "play", "vocals", "lyrics": ok()
            default: break
            }
        case .search:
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
        } else if model.mode == .search, model.page != nil {
            model.page = nil
        } else if model.mode == .search, !model.searchText.isEmpty {
            model.searchText = ""
        } else if model.lyricsTiming {
            model.lyricsTiming = false
        } else if model.mode != .search {
            model.mode = .search
        }
    }

    private func next(expected: KaraokeQueue.Entry.ID) {
        model.press()
        guard let queue = client.songs else { return model.show(.text(tr("未連線", "Not connected"), nil)) }
        guard let next = queue.upcoming.first, next.id == expected else {
            return model.show(.text(tr("下一首已更改", "The next song changed"), nil))
        }
        guard !client.songEditPending else { return model.show(.text(tr("請稍等", "Please wait…"), nil)) }
        client.editSongs(.next(next.id))
        model.show(.text(queue.current == nil ? tr("播放", "Playing") : tr("下一首", "Next"), songTitle(next)))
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
        if enqueue(.add(video), addition: PendingAddition(video: video, savedID: nil, title: title)) {
            history.note(video, title: title, channel: channel, bump: false)
        }
    }

    private func addSaved(_ id: String, title: String, video: YouTubeVideo?) {
        enqueue(.addSaved(id), addition: PendingAddition(video: video, savedID: id, title: title))
    }

    @discardableResult
    private func enqueue(_ command: SongCommand, addition: PendingAddition) -> Bool {
        model.press()
        guard client.songs != nil, !client.songEditPending else { return false }
        KeyFeel.key()
        field = nil
        model.choosing = nil
        pendingAddition = addition
        client.editSongs(command)
        return true
    }

    /// 插播: a new song goes first in line.
    private func addNext(_ video: YouTubeVideo, title: String, channel: String?) {
        guard send(.addNext(video), tr("已插播 ⇡", "Plays next ⇡"), title) else { return }
        history.note(video, title: title, channel: channel, bump: true)
    }

    /// Sends a song command and says so on the screen. False when it couldn't be sent.
    @discardableResult
    private func send(_ command: SongCommand, _ done: String, _ detail: String?) -> Bool {
        model.press()
        guard client.songs != nil else { model.show(.text(tr("未連線", "Not connected"), nil)); return false }
        guard !client.songEditPending else { model.show(.text(tr("請稍等", "Please wait…"), nil)); return false }
        client.editSongs(command)
        model.choosing = nil
        model.show(.text(done, detail))
        return true
    }

    /// A key on the player page.
    private func control(_ control: PlayerControl) {
        model.press()
        guard client.songs != nil else { return model.show(.text(tr("未連線", "Not connected"), nil)) }
        guard !client.songEditPending else { return }
        let player = client.player
        // Keys that can't work right now only say why, and nothing changes on the Mac.
        guard player?.title != nil else {
            return model.show(.hint(tr("現在沒有在播歌", "Nothing is playing"), tr("先按「點歌」選一首", "Press SONGS to pick one")), seconds: 3)
        }
        switch control {
        case .playPause, .replay, .back10, .forward10, .keyUp, .keyDown, .keyReset:
            guard player?.saved == true else {
                return model.show(.hint(tr("YouTube 直播不能調整", "Can't change a stream"),
                                        tr("暫停、快轉和音調要等歌下載好", "Pause, seek and key work once the song has downloaded")), seconds: 3.2)
            }
        case .lyrics, .lyricsBigger, .lyricsSmaller:
            guard player?.lyricsAvailable == true else {
                return model.show(.hint(tr("這首沒有歌詞", "No lyrics for this song"),
                                        tr("Mac 找不到這首的歌詞，可在 Mac 的歌曲旁放同名的 .lrc 檔", "The Mac found none. Put a .lrc file with the same name next to the song on the Mac")),
                                  seconds: 3.6)
            }
        default: break
        }
        client.control(control)
        switch control {
        case .playPause:
            model.show(.text(client.player?.playing == true ? tr("❚❚ 暫停", "❚❚ Paused") : tr("▶ 播放", "▶ Playing"), nil))
        case .lyrics:
            model.show(.text(client.player?.lyricsShown == true ? tr("歌詞 關", "Lyrics off") : tr("歌詞 開", "Lyrics on"),
                             client.player?.lyricsShown == true ? nil : tr("對不上拍子？長按「歌詞」拖動對時", "Off the beat? Hold LYRICS to line them up")))
        case .back10: model.show(.text(tr("倒退 10 秒", "Back 10 s"), nil))
        case .forward10: model.show(.text(tr("快轉 10 秒", "Ahead 10 s"), nil))
        case .keyUp, .keyDown, .keyReset:
            let now = client.player?.semitones ?? 0
            let key = control == .keyReset ? 0 : min(6, max(-6, now + (control == .keyUp ? 1 : -1)))
            model.show(.text(tr("音調", "Key"), key == 0 ? tr("原調", "0") : String(format: "%+d", key)))
        default: break
        }
    }

    /// 原唱/伴唱: switches when karaoke is ready; otherwise says why not, and how long it will take.
    private func vocals() {
        model.press()
        field = nil
        guard client.songs != nil else { return model.show(.text(tr("未連線", "Not connected"), nil)) }
        let state = client.player ?? PlayerState()
        let said = state.vocalsPress
        switch state.vocals {
        case .vocals, .karaoke:
            // Both versions are there: switch. The Mac also says it on the TV, so everyone in the room knows.
            guard !client.songEditPending else { return }
            client.control(.vocals)
            model.show(.text(said.title, said.detail), seconds: 1.8)
        case .notMade:
            model.show(.hint(tr("伴唱還沒做好", "Karaoke isn't ready"),
                             tr("先唱原唱。Mac 做好伴唱後，這裡會亮「伴唱已備好」", "Sing with vocals for now. This key says KARAOKE READY once the Mac has made it")), seconds: 3.6)
        case .failed:
            model.show(.hint(tr("伴唱製作失敗", "Making karaoke failed"), tr("請在 Mac 的「我的歌曲」重試", "Try again from My songs on the Mac")), seconds: 3.6)
        default:
            // No other version to switch to: say why, and change nothing.
            model.show(.hint(said.title, said.detail), seconds: 3.6)
        }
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

    /// Searches YouTube for a favorite's MV on the 點歌 page, like typing its name.
    private func findMV(_ song: FavoriteSong) {
        model.press()
        model.page = nil
        model.searchText = song.searchText
        submitSearch()
    }

    private func submitSearch() {
        field = nil
        let text = model.searchText
        if YouTubeVideo(link: text) != nil { return }
        if search.hasKey { search.search(text) }
        model.selection = 0
    }

    private func queuePosition(video: YouTubeVideo?, savedID: String? = nil) -> String? {
        guard let queue = client.songs else { return nil }
        func matches(_ entry: KaraokeQueue.Entry) -> Bool {
            (video != nil && entry.video == video) || (savedID != nil && entry.savedID == savedID)
        }
        if let current = queue.current, matches(current) { return tr("正在唱", "Now") }
        guard let index = queue.upcoming.firstIndex(where: matches) else { return nil }
        return tr("待播第 \(index + 1) 首", "No. \(index + 1) in queue")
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
    /// The song machine's key colors, muted like old plastic.
    static let keyGrey = Color(white: 0.31)
    static let keyAmber = Color(red: 0.69, green: 0.46, blue: 0.27)
    static let keyRed = Color(red: 0.55, green: 0.2, blue: 0.17)
    static let keyYellow = Color(red: 0.76, green: 0.65, blue: 0.38)
    static let keyGreen = Color(red: 0.3, green: 0.44, blue: 0.3)
    static let keyBlue = Color(red: 0.28, green: 0.36, blue: 0.53)
    static let darkInk = Color(white: 0.1)
    static let lampRed = Color(red: 1, green: 0.25, blue: 0.15)
    static let silver = Color(red: 0.8, green: 0.79, blue: 0.75)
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

/// Matte charcoal plastic with a little speckle, for the keypad.
private struct PlasticBody: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.16), Color(white: 0.12), Color(white: 0.09)], startPoint: .top, endPoint: .bottom)
            Canvas { context, size in
                var seed: UInt64 = 0x9E37_79B9
                func next() -> Double {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    return Double(seed >> 33) / Double(1 << 31)
                }
                for _ in 0..<3200 {
                    let rect = CGRect(x: next() * size.width, y: next() * size.height, width: 1, height: 1)
                    context.fill(Path(rect), with: .color(.white.opacity(0.03 + next() * 0.03)))
                }
            }
        }
    }
}

/// Brushed dark metal, like the song machine's faceplate: fine horizontal lines and a soft band of light
/// that slides as the phone tilts.
private struct BrushedPlate: View {
    @ObservedObject private var tilt = Tilt.shared

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.27), Color(white: 0.18), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
            Canvas { context, size in
                var seed: UInt64 = 7
                var y: CGFloat = 0
                while y < size.height {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    let alpha = Double((seed >> 33) % 100) / 100 * 0.07
                    let light = (seed >> 40) % 2 == 0
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.6)),
                                 with: .color((light ? Color.white : Color.black).opacity(alpha)))
                    y += 0.9
                }
            }
            // The brushed lines catch light in a wide band, like real brushed aluminum.
            LinearGradient(stops: [.init(color: .clear, location: 0),
                                   .init(color: .white.opacity(0.09), location: 0.5),
                                   .init(color: .clear, location: 1)],
                           startPoint: UnitPoint(x: 0.1 - tilt.x * 0.6, y: 0), endPoint: UnitPoint(x: 0.9 - tilt.x * 0.6, y: 0))
                .blendMode(.screen)
        }
    }
}

/// Where the metal plate meets the plastic: a dark groove with a bright lip under it.
private struct PlateSeam: View {
    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.black.opacity(0.75)).frame(height: 1.5)
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
        }
        .shadow(color: .black.opacity(0.5), radius: 2, y: 2)
        .allowsHitTesting(false)
    }
}

/// A small Phillips screw.
private struct Screw: View {
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color(white: 0.7), Color(white: 0.28)], center: UnitPoint(x: 0.35, y: 0.3),
                                         startRadius: 0, endRadius: 6))
            Rectangle().fill(Color.black.opacity(0.6)).frame(width: 5.5, height: 1.1)
            Rectangle().fill(Color.black.opacity(0.6)).frame(width: 1.1, height: 5.5)
        }
        .frame(width: 8, height: 8)
        .rotationEffect(.degrees(28))
        .shadow(color: .black.opacity(0.6), radius: 0.5, y: 0.6)
        .accessibilityHidden(true)
    }
}

/// The remote's molded edge, following the phone's own rounded corners: lit along the top, dark at the bottom.
private struct ScreenRim: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 54, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.04), .black.opacity(0.5)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
            RoundedRectangle(cornerRadius: 54, style: .continuous)
                .stroke(Color.black.opacity(0.55), lineWidth: 10)
                .blur(radius: 6)
        }
        .clipShape(RoundedRectangle(cornerRadius: 54, style: .continuous))
        .ignoresSafeArea()
        .allowsHitTesting(false)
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

/// A chunky plastic key, like the song machine's: it stands up off the body, so you see its side wall,
/// and pressing pushes it down into its hole. Tilting the phone moves the light and the side you see.
struct RubberKey: ButtonStyle {
    var color = RemoteColor.rubber
    var radius: CGFloat = 10
    var depth: CGFloat = 6
    var ink = RemoteColor.keyText

    func makeBody(configuration: Configuration) -> some View {
        KeyBody(configuration: configuration, color: color, radius: radius, depth: depth, ink: ink)
    }

    private struct KeyBody: View {
        let configuration: Configuration
        let color: Color
        let radius: CGFloat
        let depth: CGFloat
        let ink: Color
        @ObservedObject private var tilt = Tilt.shared

        var body: some View {
            let pressed = configuration.isPressed
            let sink = pressed ? depth * 0.8 : 0
            let lean = CGFloat(tilt.x) * 1.6
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            let layers = Int(depth.rounded())
            return configuration.label
                .foregroundStyle(ink)
                // Printed on: a faint dark line above the letters, like ink sitting in the plastic.
                .shadow(color: .black.opacity(ink == RemoteColor.keyText ? 0.45 : 0.12), radius: 0, y: -0.7)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { RaisedFace(color: color, radius: radius, pressed: pressed) }
                .offset(x: pressed ? -lean * 0.5 : 0, y: sink)
                .background {
                    ZStack {
                        // The hole in the body the key sits in.
                        shape.fill(Color.black.opacity(0.7))
                            .padding(-2.5)
                            .offset(y: depth * 0.6)
                            .blur(radius: 0.6)
                        // The key's side wall, built up layer by layer so it looks solid.
                        ForEach(1...max(1, layers), id: \.self) { index in
                            let t = CGFloat(index) / CGFloat(max(1, layers))
                            shape.fill(color.mix(with: .black, by: 0.42 + 0.2 * Double(t)))
                                .offset(x: -lean * t, y: depth * t)
                        }
                    }
                    .shadow(color: .black.opacity(pressed ? 0.3 : 0.65), radius: pressed ? 1.5 : 5,
                            x: -lean * 2, y: pressed ? 1.5 : depth + 2)
                }
                .contentShape(shape)
                .animation(.easeOut(duration: 0.06), value: pressed)
                .onChange(of: pressed) { _, down in if down { KeyFeel.key() } }
        }
    }
}

/// The top of a key: glossy molded plastic, lit from above, with a shine across its upper half.
private struct RaisedFace: View {
    let color: Color
    let radius: CGFloat
    var pressed = false
    @ObservedObject private var tilt = Tilt.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return shape
            .fill(LinearGradient(colors: [color.mix(with: .white, by: 0.2), color, color.mix(with: .black, by: 0.2)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                // The glossy upper half, like the machine's keys.
                shape.fill(LinearGradient(stops: [.init(color: .white.opacity(pressed ? 0.12 : 0.24), location: 0),
                                                  .init(color: .white.opacity(0.05), location: 0.46),
                                                  .init(color: .clear, location: 0.48)],
                                          startPoint: .top, endPoint: .bottom))
                    .padding(1.5)
            }
            .overlay {
                // A soft highlight that follows the light as the phone tilts.
                shape.fill(RadialGradient(colors: [.white.opacity(0.16), .clear],
                                          center: UnitPoint(x: 0.35 - tilt.x * 0.4, y: 0.12 - tilt.y * 0.2),
                                          startRadius: 0, endRadius: 46))
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.34), .white.opacity(0.03), .black.opacity(0.4)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
            .overlay(shape.strokeBorder(.black.opacity(0.55), lineWidth: 0.5).padding(-0.5))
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

/// YouTube's own pictures for videos, fetched once and kept while the app runs.
@MainActor
final class VideoThumbnails: ObservableObject {
    static let shared = VideoThumbnails()
    @Published private(set) var images: [String: UIImage] = [:]
    private var asked: Set<String> = []

    func image(for video: YouTubeVideo) -> UIImage? {
        if let image = images[video.id] { return image }
        guard !asked.contains(video.id),
              let url = URL(string: "https://i.ytimg.com/vi/\(video.id)/mqdefault.jpg") else { return nil }
        asked.insert(video.id)
        Task {
            // A video that's gone gets YouTube's small grey stand-in; the plain icon says that better.
            guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data),
                  image.size.width >= 200 else {
                asked.remove(video.id)
                return
            }
            images[video.id] = image
        }
        return nil
    }
}

/// A video's picture on the green screen, framed like a little TV.
struct VideoThumb: View {
    let video: YouTubeVideo
    var width: CGFloat = 60
    @ObservedObject private var pictures = VideoThumbnails.shared

    var body: some View {
        ZStack {
            RemoteColor.ink.opacity(0.16)
            if let image = pictures.image(for: video) {
                Image(uiImage: image).resizable().scaledToFill().saturation(0.85)
            } else {
                Image(systemName: "play.rectangle").font(.system(size: width * 0.26, weight: .semibold)).opacity(0.45)
            }
        }
        .frame(width: width, height: width * 9 / 16)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(RemoteColor.ink.opacity(0.65), lineWidth: 1))
        .accessibilityHidden(true)
    }
}


/// 歌詞對時 on the green screen. The lyrics scroll along with the song, and the line between ▶ ◀ is the one
/// the Mac shows as sung now. Drag them until the line being sung sits there and let go: the Mac shows them
/// that way from then on, for this song. 提早 and 延後 fine-tune; 回到原本時間 undoes it.
struct LyricsTimingScreen: View {
    @ObservedObject var client: MicClient

    /// How far the lyrics are being dragged, in lines (positive brings later lines onto the marks).
    @State private var dragged: Double?
    @State private var startOffset = 0.0
    @State private var lastLine: Int?
    /// The timing just set here, shown until the Mac says it has it.
    @State private var sent: Double?
    @State private var sentClear: Task<Void, Never>?

    private let rowHeight: CGFloat = 28
    private var ink: Color { RemoteColor.ink }

    /// The shift showing now: the one just set here, until the Mac has it.
    private var offset: Double { sent ?? client.player?.lyricsOffset ?? 0 }

    var body: some View {
        let state = client.player
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(tr("歌詞對時", "Line up lyrics")).lineLimit(1)
                Spacer(minLength: 4)
                Text(LyricsLines.label(dragged == nil ? offset : previewOffset ?? offset)).lineLimit(1)
            }
            .font(RemoteFont.lcd(13, .heavy))
            if let state, state.saved, let sheet = client.lyrics, sheet.id == state.lyricsID, !sheet.lines.isEmpty {
                wheel(sheet)
                fineTune
                Text(dragged == nil ? tr("把正在唱的那句拖到 ▶ ◀ 中間，放手就對好了", "Drag the line being sung between ▶ ◀ and let go")
                                    : tr("放手就對好了", "Let go to set it"))
                    .font(RemoteFont.lcd(12, .medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            } else {
                Spacer(minLength: 0)
                Text(state?.saved == true && state?.lyricsAvailable == true
                     ? tr("歌詞載入中…", "Getting the lyrics…") : tr("這首沒有歌詞", "No lyrics for this song"))
                    .font(RemoteFont.lcd(14, .semibold))
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            }
        }
        .onChange(of: client.player?.lyricsOffset) { _, now in
            if let sent, let now, abs(sent - now) < 0.05 { self.sent = nil }
        }
        .onChange(of: client.player?.lyricsID) { sent = nil; dragged = nil }
    }

    // MARK: The lyrics

    /// The song's time now, moved along since the Mac last said.
    private func songTime(at date: Date) -> Double {
        guard let state = client.player else { return 0 }
        let since = state.playing ? min(2, max(0, date.timeIntervalSince(client.playerAt))) : 0
        return state.exactPosition + since
    }

    private func wheel(_ sheet: LyricsSheet) -> some View {
        let starts = sheet.lines.map(\.start)
        return TimelineView(.animation) { context in
            let now = songTime(at: context.date)
            let at = LyricsLines.position(of: now - (dragged == nil ? offset : startOffset), in: starts) + (dragged ?? 0)
            GeometryReader { geo in
                let middle = geo.size.height / 2
                let reach = Int((geo.size.height / rowHeight / 2).rounded(.up)) + 1
                let center = Int(at.rounded())
                let low = max(-1, center - reach)
                let high = min(sheet.lines.count - 1, center + reach)
                ZStack(alignment: .topLeading) {
                    // The marks: the line between them is the one sung now.
                    HStack {
                        Text("▶")
                        Spacer()
                        Text("◀")
                    }
                    .font(RemoteFont.lcd(13, .heavy))
                    .padding(.horizontal, 4)
                    .frame(width: geo.size.width, height: rowHeight)
                    .background(ink.opacity(dragged == nil ? 0.12 : 0.2))
                    .offset(y: middle - rowHeight / 2)
                    if low <= high {
                        ForEach(low...high, id: \.self) { index in
                            let distance = Double(index) - at
                            let near = abs(distance) < 0.5
                            Text(index < 0 ? tr("♪ 前奏 ♪", "♪ intro ♪") : sheet.lines[index].text)
                                .font(RemoteFont.lcd(near ? 16 : 14, near ? .heavy : .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .opacity(index < 0 ? 0.45 : max(0.28, 1 - abs(distance) * 0.24))
                                .frame(width: max(0, geo.size.width - 40), height: rowHeight)
                                .offset(x: 20, y: middle - rowHeight / 2 + CGFloat(distance) * rowHeight)
                        }
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .clipped()
            }
        }
        .frame(minHeight: rowHeight * 3, maxHeight: .infinity)
        .overlay(alignment: .top) { Rectangle().fill(ink.opacity(0.3)).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(ink.opacity(0.3)).frame(height: 1) }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged { value in drag(value.translation.height, starts: starts) }
            .onEnded { _ in release(starts: starts) })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("歌詞對時", "Line up lyrics"))
        .accessibilityValue(LyricsLines.label(offset))
        .accessibilityAdjustableAction { direction in nudge(direction == .increment ? 0.2 : -0.2) }
    }

    /// What the timing would be if the drag ended now.
    private var previewOffset: Double? {
        guard let dragged, let sheet = client.lyrics else { return nil }
        let starts = sheet.lines.map(\.start)
        let now = songTime(at: Date())
        return LyricsLines.offset(placing: LyricsLines.position(of: now - startOffset, in: starts) + dragged,
                                  at: now, starts: starts)
    }

    private func drag(_ points: CGFloat, starts: [Double]) {
        if dragged == nil {
            startOffset = offset
            lastLine = nil
        }
        // The lines follow the finger: dragging up brings later lines onto the marks.
        dragged = Double(-points / rowHeight)
        let line = Int((LyricsLines.position(of: songTime(at: Date()) - startOffset, in: starts) + (dragged ?? 0)).rounded())
        if lastLine != nil, line != lastLine { KeyFeel.tick() }
        lastLine = line
    }

    private func release(starts: [Double]) {
        guard let dragged else { return }
        let now = songTime(at: Date())
        let target = LyricsLines.position(of: now - startOffset, in: starts) + dragged
        let value = LyricsLines.offset(placing: target, at: now, starts: starts)
        self.dragged = nil
        set(value)
    }

    // MARK: Fine-tuning

    private var fineTune: some View {
        HStack(spacing: 6) {
            screenKey(tr("▲ 提早", "▲ Sooner")) { nudge(-0.2) }
            Text(tr("0.2 秒", "0.2 s")).font(RemoteFont.lcd(12, .medium)).frame(maxWidth: .infinity)
            screenKey(tr("延後 ▼", "Later ▼")) { nudge(0.2) }
            if abs(offset) >= 0.05 {
                screenKey(tr("↺ 原本", "↺ Reset")) { set(0) }
            }
        }
        .padding(.top, 2)
    }

    private func screenKey(_ label: String, action: @escaping () -> Void) -> some View {
        Text(label)
            .font(RemoteFont.lcd(13, .heavy))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 30)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(lineWidth: 1.2))
            .contentShape(Rectangle())
            .onTapGesture {
                KeyFeel.key()
                action()
            }
            .accessibilityAddTraits(.isButton)
    }

    private func nudge(_ seconds: Double) {
        set(((offset + seconds) * 10).rounded() / 10)
    }

    private func set(_ value: Double) {
        guard abs(value - offset) >= 0.05 else { return }
        KeyFeel.switchClick()
        sent = value
        client.setLyricsTiming(value)
        sentClear?.cancel()
        sentClear = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { sent = nil }
        }
    }
}
