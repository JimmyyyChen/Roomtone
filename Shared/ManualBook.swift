import SwiftUI

/// The room's printed manual, like the booklet that came in the box with a KTV machine.
/// It lies closed at first; open it and turn its pages. The pages themselves sit flat and face you, so
/// they read like paper: only the cover and the turning leaf move in 3D.
/// Same book on the Mac, iPhone and iPad; a spread of two pages where there's room, one page where there isn't.
struct ManualBook: View {
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var opened = false
    /// The cover is swinging open or shut.
    @State private var opening = false
    @State private var shown = false
    #if os(macOS)
    @FocusState private var focused: Bool
    #endif
    /// The page showing: the right page of a spread (its left is one before), or the only page.
    @State private var first = 0
    @State private var turn: Turn?
    @State private var turnAngle = 0.0

    private struct Turn: Equatable {
        let forward: Bool
        let from: Int
        let to: Int
    }

    var body: some View {
        GeometryReader { proxy in
            let spread = proxy.size.width > 760
            let size = pageSize(in: proxy.size, spread: spread)
            ZStack {
                Color.black.opacity(shown ? 0.72 : 0)
                    .ignoresSafeArea()
                    .onTapGesture(perform: dismiss)
                VStack(spacing: 18) {
                    book(size: size, spread: spread)
                        .rotation3DEffect(.degrees(shown ? (opened ? 4 : 12) : 50), axis: (1, 0, 0),
                                          anchor: .bottom, perspective: 0.45)
                        .scaleEffect(shown ? 1 : 0.82)
                        .offset(y: shown ? 0 : proxy.size.height * 0.4)
                        .opacity(shown ? 1 : 0)
                    controls(spread: spread, compact: proxy.size.width < 500)
                        .opacity(shown ? 1 : 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .onAppear {
                #if os(macOS)
                focused = true
                #endif
                withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.55, dampingFraction: 0.86)) {
                    shown = true
                }
            }
            #if os(macOS)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.rightArrow) { next(spread: spread); return .handled }
            .onKeyPress(.leftArrow) { back(spread: spread); return .handled }
            .onKeyPress(.space) { next(spread: spread); return .handled }
            .onKeyPress(.escape) { dismiss(); return .handled }
            #endif
            .gesture(
                DragGesture(minimumDistance: 24).onEnded { value in
                    if value.translation.width < -40 { next(spread: spread) }
                    if value.translation.width > 40 { back(spread: spread) }
                }
            )
        }
    }

    // MARK: The book

    @ViewBuilder
    private func book(size: CGSize, spread: Bool) -> some View {
        let pages = ManualPage.all
        if spread {
            // Left page, right page, and the leaf that's turning over the spine.
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    leftSlot(size: size)
                    rightSlot(size: size, pages: pages)
                }
                .overlay {
                    // The fold down the middle.
                    LinearGradient(colors: [.clear, .black.opacity(0.16), .black.opacity(0.28), .black.opacity(0.16), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 34)
                        .opacity(opened && !opening ? 1 : 0)
                        .allowsHitTesting(false)
                }
                if !opened || opening || turn != nil {
                    leaf(size: size, spread: true)
                        .offset(x: size.width)
                }
            }
            .frame(width: size.width * 2, height: size.height)
            .background(alignment: .center) { boardBehind(size: size, spread: true) }
            .offset(x: opened ? 0 : -size.width / 2)
        } else {
            ZStack(alignment: .leading) {
                if opened {
                    let under = turn.map { $0.forward ? $0.to : $0.from } ?? first
                    ManualSheet(page: under, size: size)
                }
                if !opened || opening || turn != nil { leaf(size: size, spread: false) }
            }
            .frame(width: size.width, height: size.height)
            .background { boardBehind(size: size, spread: false) }
        }
    }

    /// The left side of an open spread: what's under the leaf on that side.
    @ViewBuilder
    private func leftSlot(size: CGSize) -> some View {
        if opened && !opening {
            let left = turn.map { $0.forward ? $0.from : $0.to } ?? first
            ManualSheet(page: left - 1, size: size)
        } else {
            Color.clear.frame(width: size.width, height: size.height)
        }
    }

    @ViewBuilder
    private func rightSlot(size: CGSize, pages: [ManualPage]) -> some View {
        if opened {
            let right = turn.map { $0.forward ? $0.to : $0.from } ?? first
            ManualSheet(page: right, size: size)
        } else {
            // Under the closed cover: the first page waits.
            ManualSheet(page: 0, size: size)
        }
    }

    /// The leaf over the spine: the cover while closed, or the page being turned.
    private func leaf(size: CGSize, spread: Bool) -> some View {
        let front: AnyView
        let backSide: AnyView
        if !opened || opening || turn == nil {
            front = AnyView(ManualCover(size: size, open: openBook))
            backSide = AnyView(ManualSheet(page: -1, size: size))
        } else if let turn, spread {
            // Forward: the old right page, backed by the new left one. Back: the other way round.
            front = AnyView(ManualSheet(page: turn.forward ? turn.from : turn.to, size: size))
            backSide = AnyView(ManualSheet(page: (turn.forward ? turn.to : turn.from) - 1, size: size))
        } else if let turn {
            front = AnyView(ManualSheet(page: turn.forward ? turn.from : turn.to, size: size))
            backSide = AnyView(ManualPaperBack(size: size))
        } else {
            front = AnyView(EmptyView())
            backSide = AnyView(EmptyView())
        }
        return ManualLeaf(angle: turnAngle, front: front, back: backSide)
            .frame(width: size.width, height: size.height)
            .opacity(!spread && turnAngle < -150 ? max(0, (turnAngle + 180) / 30) : 1)
            .allowsHitTesting(!opened && !opening)
    }

    /// The cardboard and the stack of pages under everything, so the book has an edge and a shadow.
    private func boardBehind(size: CGSize, spread: Bool) -> some View {
        let width = opened && spread ? size.width * 2 : size.width
        return RoundedRectangle(cornerRadius: 6)
            .fill(Color(red: 0.44, green: 0.10, blue: 0.09))
            .frame(width: width + 14, height: size.height + 12)
            .offset(x: spread && !opened ? size.width / 2 : 0, y: 4)
            .shadow(color: .black.opacity(0.5), radius: 18, y: 12)
    }

    // MARK: Keys under the book

    @ViewBuilder
    private func controls(spread: Bool, compact: Bool) -> some View {
        let count = ManualPage.all.count
        let step = spread ? 2 : 1
        let atStart = !opened
        let atEnd = opened && first + step > (spread ? count : count - 1)
        let label = Text(opened ? pageLabel(spread: spread, count: count) : tr("點封面打開", "Tap the cover to open"))
            .font(.system(size: 14, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.85))
        let backKey = ManualKey(title: tr("上一頁", "Back"), symbol: "chevron.left", enabled: !atStart) { back(spread: spread) }
        let nextKey = ManualKey(title: atStart ? tr("打開", "Open") : tr("下一頁", "Next"), symbol: "chevron.right",
                                enabled: !atEnd) { next(spread: spread) }
        let closeKey = ManualKey(title: tr("闔上", "Close"), symbol: "xmark", enabled: true, action: dismiss)
        if compact {
            // A phone: the page number on its own line, the keys under it.
            VStack(spacing: 10) {
                label
                HStack(spacing: 10) { backKey; nextKey; closeKey }
            }
        } else {
            HStack(spacing: 14) {
                backKey
                label.frame(minWidth: 120)
                nextKey
                closeKey
            }
        }
    }

    private func pageLabel(spread: Bool, count: Int) -> String {
        if spread {
            let shown = [first - 1, first].filter { $0 >= 1 && $0 <= count - 1 }.map(String.init)
            return shown.isEmpty ? tr("目錄", "Contents") : tr("第 \(shown.joined(separator: "–")) 頁", "Page \(shown.joined(separator: "–"))")
        }
        return first == 0 ? tr("目錄", "Contents") : tr("第 \(first) / \(count - 1) 頁", "Page \(first) of \(count - 1)")
    }

    // MARK: Turning

    private func openBook() {
        guard !opened, !opening, turn == nil else { return }
        first = 0
        opening = true
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .easeInOut(duration: 0.75)) {
            turnAngle = -180
            opened = true
        } completion: {
            opening = false
            turnAngle = 0
        }
    }

    private func next(spread: Bool) {
        guard turn == nil else { return }
        guard opened else { return openBook() }
        let step = spread ? 2 : 1
        let to = first + step
        guard to <= (spread ? ManualPage.all.count : ManualPage.all.count - 1) else { return }
        flip(Turn(forward: true, from: first, to: to))
    }

    private func back(spread: Bool) {
        guard turn == nil, opened, !opening else { return }
        let step = spread ? 2 : 1
        guard first > 0 else { return closeBook() }
        flip(Turn(forward: false, from: first, to: max(0, first - step)))
    }

    private func flip(_ next: Turn) {
        turn = next
        turnAngle = next.forward ? 0 : -180
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.55)) {
            turnAngle = next.forward ? -180 : 0
        } completion: {
            first = next.to
            turn = nil
            turnAngle = 0
        }
    }

    private func closeBook() {
        opening = true
        turnAngle = -180
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .easeInOut(duration: 0.6)) {
            opened = false
            turnAngle = 0
        } completion: {
            opening = false
        }
    }

    private func dismiss() {
        withAnimation(reduceMotion ? .easeIn(duration: 0.15) : .easeIn(duration: 0.3)) {
            shown = false
        } completion: {
            close()
        }
    }

    private func pageSize(in space: CGSize, spread: Bool) -> CGSize {
        // A5-ish paper: 1 wide by 1.38 tall. Leave room for the keys under it.
        let height = min(space.height - 150, (spread ? space.width * 0.9 / 2 : space.width * 0.86) * 1.38, 640)
        return CGSize(width: max(200, height / 1.38), height: max(276, height))
    }
}

// MARK: - Pieces of the book

/// A page that turns over the spine: its front, then after 90°, its back.
private struct ManualLeaf: View, Animatable {
    var angle: Double
    let front: AnyView
    let back: AnyView
    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        let showingFront = angle > -90
        ZStack {
            front.opacity(showingFront ? 1 : 0)
            back.scaleEffect(x: -1, y: 1).opacity(showingFront ? 0 : 1)
        }
        // The page darkens as it lifts, like paper turning away from the light.
        .overlay(Color.black.opacity(0.18 * sin(-angle * .pi / 180)).allowsHitTesting(false))
        .rotation3DEffect(.degrees(angle), axis: (0, 1, 0), anchor: .leading, perspective: 0.35)
    }
}

/// The front cover: deep red cloth with gold print, like an appliance manual from the 90s.
private struct ManualCover: View {
    let size: CGSize
    let open: () -> Void

    var body: some View {
        let gold = Color(red: 0.96, green: 0.80, blue: 0.40)
        Button(action: open) {
            ZStack {
                LinearGradient(colors: [Color(red: 0.62, green: 0.13, blue: 0.11), Color(red: 0.46, green: 0.08, blue: 0.07)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RoundedRectangle(cornerRadius: 4).strokeBorder(gold.opacity(0.7), lineWidth: 1.5).padding(14)
                VStack(spacing: size.height * 0.035) {
                    Spacer()
                    Text("ROOMTONE").font(.system(size: size.width * 0.085, weight: .heavy)).kerning(4)
                    Text("KTV-2000").font(.system(size: size.width * 0.05, weight: .semibold, design: .monospaced))
                    Rectangle().fill(gold).frame(width: size.width * 0.5, height: 2)
                    Image(systemName: "music.mic")
                        .font(.system(size: size.width * 0.2, weight: .regular))
                        .padding(.vertical, size.height * 0.03)
                    Text(tr("使用說明書", "Owner’s Manual")).font(.system(size: size.width * 0.095, weight: .bold))
                    Text(tr("怎麼連上麥克風", "How to connect a mic")).font(.system(size: size.width * 0.05, weight: .medium))
                        .opacity(0.85)
                    Spacer()
                    Text(tr("▶ 點一下打開", "▶ Tap to open")).font(.system(size: size.width * 0.045, weight: .semibold))
                        .padding(.bottom, size.height * 0.05)
                }
                .foregroundStyle(gold)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("使用說明書，打開", "Owner’s manual, open"))
    }
}

/// The back of a page in one-page mode: plain paper.
private struct ManualPaperBack: View {
    let size: CGSize
    var body: some View {
        ManualPaper().frame(width: size.width, height: size.height)
    }
}

private struct ManualPaper: View {
    var body: some View {
        ZStack {
            Color(red: 0.95, green: 0.92, blue: 0.84)
            LinearGradient(colors: [.black.opacity(0.06), .clear, .clear, .black.opacity(0.03)],
                           startPoint: .leading, endPoint: .trailing)
        }
    }
}

/// One printed page. Page -1 is the inside of the cover; past the last page is the inside of the back cover.
struct ManualSheet: View {
    let page: Int
    let size: CGSize

    var body: some View {
        let pages = ManualPage.all
        let ink = Color(red: 0.16, green: 0.14, blue: 0.12)
        let red = Color(red: 0.62, green: 0.13, blue: 0.11)
        let unit = size.width / 300
        ZStack(alignment: .topLeading) {
            ManualPaper()
            if page < 0 || page >= pages.count {
                // Inside the covers: endpaper.
                Color(red: 0.86, green: 0.80, blue: 0.68)
                if page < 0 {
                    Text(tr("ROOMTONE\n使用說明書", "ROOMTONE\nOWNER’S MANUAL"))
                        .font(.system(size: 13 * unit, weight: .bold)).foregroundStyle(red.opacity(0.5))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                let item = pages[page]
                VStack(alignment: .leading, spacing: 10 * unit) {
                    HStack {
                        Text("ROOMTONE KTV-2000").font(.system(size: 8.5 * unit, weight: .bold, design: .monospaced))
                        Spacer()
                        Text(tr("使用說明書", "MANUAL")).font(.system(size: 8.5 * unit, weight: .bold))
                    }
                    .foregroundStyle(red)
                    Rectangle().fill(red).frame(height: 1.2 * unit)
                    HStack(alignment: .center, spacing: 10 * unit) {
                        if let step = item.step {
                            Text("\(step)")
                                .font(.system(size: 20 * unit, weight: .heavy))
                                .foregroundStyle(.white)
                                .frame(width: 34 * unit, height: 34 * unit)
                                .background(red, in: Circle())
                        }
                        Text(item.title)
                            .font(.system(size: 19 * unit, weight: .heavy))
                            .foregroundStyle(ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 4 * unit)
                    Image(systemName: item.symbol)
                        .font(.system(size: 46 * unit, weight: .light))
                        .foregroundStyle(ink.opacity(0.75))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8 * unit)
                    VStack(alignment: .leading, spacing: 7 * unit) {
                        ForEach(Array(item.lines.enumerated()), id: \.offset) { _, line in
                            HStack(alignment: .firstTextBaseline, spacing: 6 * unit) {
                                if item.lines.count > 1 { Text("•").foregroundStyle(red) }
                                Text(line).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .font(.system(size: 12.5 * unit, weight: .medium))
                    .foregroundStyle(ink)
                    .lineSpacing(3 * unit)
                    Spacer(minLength: 0)
                    if let note = item.note {
                        Text(note)
                            .font(.system(size: 10.5 * unit, weight: .semibold))
                            .foregroundStyle(red)
                            .padding(8 * unit)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(red.opacity(0.6), lineWidth: 1))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if page > 0 {
                        Text("— \(page) —")
                            .font(.system(size: 9 * unit, weight: .semibold, design: .monospaced))
                            .foregroundStyle(ink.opacity(0.6))
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 22 * unit)
                .padding(.vertical, 18 * unit)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .accessibilityElement(children: .combine)
    }
}

private struct ManualKey: View {
    let title: String
    let symbol: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 14, weight: .bold))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(height: 38)
                .foregroundStyle(.white)
                .background(.white.opacity(0.14), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.22)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }
}

/// What the manual says, in the language the app is showing.
struct ManualPage {
    let step: Int?
    let title: String
    let symbol: String
    let lines: [String]
    let note: String?

    private static var turning: String {
        #if os(macOS)
        tr("翻頁：點下一頁、左右滑動，或按鍵盤 ← →。", "Turn pages with Next, a swipe, or the ← → keys.")
        #else
        tr("翻頁：點下一頁，或左右滑動。", "Turn pages with Next, or swipe.")
        #endif
    }

    static var all: [ManualPage] {
        [
            ManualPage(step: nil, title: tr("目錄", "Contents"), symbol: "book.pages", lines: [
                tr("1–3　連上包廂：裝 App、同一個 Wi‑Fi、掃 QR Code", "1–3  Join: install, same Wi‑Fi, scan the QR"),
                tr("4　開始唱：最多 4 支麥克風", "4  Sing: up to 4 mics"),
                tr("5　鎖定手機後自動連回", "5  Coming back after locking"),
                tr("6　連不上的時候", "6  When it won’t connect"),
                tr("7　離開包廂、網頁遙控器", "7  Leaving, and the web remote"),
            ], note: turning),
            ManualPage(step: 1, title: tr("裝好 Roomtone Mic", "Install Roomtone Mic"), symbol: "iphone.gen3", lines: [
                tr("每支要當麥克風的 iPhone 或 iPad，都要裝 Roomtone Mic（iOS 18 以上）。",
                   "Every iPhone or iPad that will be a mic needs Roomtone Mic (iOS 18 or later)."),
                tr("朋友的手機：用傳輸線接上這台 Mac 來安裝（步驟在專案的 docs/幫朋友加入.md）。",
                   "A friend’s phone: plug it into this Mac to install (steps in the project’s docs/幫朋友加入.md)."),
            ], note: tr("免費帳號裝的 App 7 天後會停，到時再接線裝一次就好。",
                        "Apps installed with a free account stop after 7 days. Plug in and install again.")),
            ManualPage(step: 2, title: tr("連上同一個 Wi‑Fi", "Join the same Wi‑Fi"), symbol: "wifi", lines: [
                tr("手機和 Mac 連同一個 Wi‑Fi。", "Put the phone and the Mac on the same Wi‑Fi."),
                tr("不要用訪客網路或手機熱點，它們常常不讓裝置互相連線。", "Avoid guest networks and hotspots: they often keep devices apart."),
                tr("有開 VPN 的話先關掉。", "Turn off any VPN."),
            ], note: nil),
            ManualPage(step: 3, title: tr("掃 QR Code", "Scan the QR code"), symbol: "qrcode.viewfinder", lines: [
                tr("第一次打開 App 會直接開相機。", "The first time, the app opens straight to the camera."),
                tr("對準桌上或電視旁的 QR 立牌。", "Point it at the QR stand on the table or by the TV."),
                tr("手機震一下、螢幕寫「你是麥克風 1」，就連好了。", "A buzz and “You’re mic 1” means you’re in."),
            ], note: tr("第一次會問「區域網路」和「麥克風」權限，都要按允許。",
                        "Allow Local Network and Microphone when the app asks.")),
            ManualPage(step: 4, title: tr("開始唱", "Sing"), symbol: "music.mic", lines: [
                tr("按中間的紅色「麥克風」鍵，手機會翻成麥克風。", "Tap the red MIC key and the phone turns into a mic."),
                tr("對著手機底部唱（▲ 對著這端唱）。", "Sing into the bottom end (▲ SING INTO THIS END)."),
                tr("最多 4 支一起唱，各有號碼。沒在唱的那支會自動壓低，比較不會有回音。",
                   "Up to 4 mics at once, each numbered. The ones not singing are turned down to keep echo away."),
            ], note: nil),
            ManualPage(step: 5, title: tr("自動連回", "Coming back"), symbol: "arrow.triangle.2.circlepath", lines: [
                tr("鎖定手機或切到別的 App，麥克風會先放開，讓 Mac 空出位置。",
                   "Lock the phone or switch apps and it lets the mic go, freeing its place."),
                tr("回到 App 就會自動連回同一個包廂，拿回原本的號碼，不用再掃。",
                   "Come back and it rejoins the same room with the same number. No scanning again."),
            ], note: nil),
            ManualPage(step: 6, title: tr("連不上的時候", "When it won’t connect"), symbol: "exclamationmark.triangle", lines: [
                tr("一直「正在連線」：到 設定 › Roomtone Mic，打開「區域網路」。",
                   "Stuck on Connecting: Settings › Roomtone Mic › turn on Local Network."),
                tr("找不到包廂：確認同一個 Wi‑Fi，關掉 VPN 和 iCloud 私密轉送。",
                   "No room found: check the Wi‑Fi, turn off VPN and iCloud Private Relay."),
                tr("麥克風已滿：在 Mac 的「配對與混音」中斷一支。",
                   "All mics in use: drop one from Pairing & Mix on the Mac."),
            ], note: nil),
            ManualPage(step: 7, title: tr("離開與網頁遙控器", "Leaving, and the web"), symbol: "power", lines: [
                tr("按遙控器上方的電源鍵 ⏻ 離開包廂。之後要再掃一次 QR Code。",
                   "Press ⏻ at the top of the remote to leave. You’ll scan again next time."),
                tr("沒裝 App 的朋友：用相機掃 QR Code 會打開網頁遙控器，可以點歌、切歌、調音效。",
                   "Friends without the app: scanning with the Camera opens the web remote to pick songs and change sound."),
                tr("網頁版不能當麥克風，要唱歌請裝 App。", "The web remote can’t be a mic; install the app to sing."),
            ], note: tr("祝唱得開心！", "Have a great night!")),
        ]
    }
}
