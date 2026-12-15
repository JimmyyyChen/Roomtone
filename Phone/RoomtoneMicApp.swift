import AVFoundation
import SwiftUI
import UIKit
import VisionKit

@main
struct RoomtoneMicApp: App {
    @StateObject private var client = MicClient()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MicView(client: client)
                .preferredColorScheme(.dark)
                .onChange(of: client.state) { _, state in
                    UIApplication.shared.isIdleTimerDisabled = state == .live
                }
                .onChange(of: phase) { _, newPhase in
                    if newPhase == .background { client.mute() }
                }
        }
    }
}

private struct MicView: View {
    @ObservedObject var client: MicClient
    private final class JoinOptions: ObservableObject {
        @Published var code = ""
        @Published var showingScanner = false
        @Published var scannerError: String?
        @Published var songInput = ""
    }

    @StateObject private var options = JoinOptions()
    @StateObject private var search = YouTubeSearch()

    private var paired: Bool { client.state == .ready || client.state == .live }
    private var live: Bool { client.state == .live }
    private var searching: Bool { client.state == .searching || client.state == .connecting }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 28) {
                    HStack(spacing: 9) {
                        Image(systemName: "waveform")
                            .foregroundStyle(Palette.accent)
                        Text("Roomtone").font(.system(size: 22, weight: .semibold, design: .serif))
                        Spacer()
                        if paired {
                            Button("Leave room") { client.leave() }.buttonStyle(RoomButton())
                        }
                    }

                    if paired, let queue = client.songs { songControls(queue) }

                    VStack(spacing: 14) {
                        Image(systemName: live ? "mic.fill" : "mic")
                            .font(.system(size: paired ? 31 : 43, weight: .medium))
                            .foregroundStyle(live ? Palette.canvas : Palette.accent)
                            .frame(width: paired ? 76 : 108, height: paired ? 76 : 108)
                            .background(live ? Palette.accent : Palette.panel, in: Circle())
                            .accessibilityHidden(true)
                        Text(title)
                            .font(.system(size: paired ? 30 : 39, weight: .regular, design: .serif))
                            .multilineTextAlignment(.center)
                        Text(detail)
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.muted)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, paired ? 10 : 40)
                    .frame(maxWidth: .infinity)

                    if paired {
                        VStack(spacing: 22) {
                            LevelMeter(level: client.meter, live: live)
                                .accessibilityLabel("Microphone level")
                                .accessibilityValue("\(Int(client.meter * 100)) percent")
                            Button {
                                client.toggleMic()
                            } label: {
                                Label(live ? "Mute mic" : "Turn mic on", systemImage: live ? "mic.slash.fill" : "mic.fill")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                            }
                            .buttonStyle(RoomButton(filled: true))
                            .disabled(client.permissionPending)
                        }
                        if client.mixer != nil { mixerControls }
                    } else if searching {
                        ProgressView().tint(Palette.accent)
                        Button("Cancel") { client.leave() }.buttonStyle(RoomButton())
                    } else {
                        joinControls
                    }
                    Spacer(minLength: 24)
                }
                .padding(24)
                .frame(minHeight: geometry.size.height)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Palette.canvas.ignoresSafeArea())
        .foregroundStyle(Palette.ink)
        .sheet(isPresented: $options.showingScanner) {
            NavigationStack {
                CameraScanner(didScan: { value in
                    options.showingScanner = false
                    options.code = value
                    client.join(value)
                }, didFail: { message in
                    options.showingScanner = false
                    options.scannerError = message
                })
                .background(Palette.canvas)
                .navigationTitle("Scan Mac room code")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { options.showingScanner = false }
                    }
                }
            }
        }
    }

    private func songControls(_ queue: KaraokeQueue) -> some View {
        let video = YouTubeVideo(link: options.songInput)
        return VStack(alignment: .leading, spacing: 11) {
            Text("點歌").font(.system(size: 25, weight: .semibold, design: .serif))
                .accessibilityAddTraits(.isHeader)
            TextField("搜尋歌名、歌手，或貼 YouTube 連結", text: $options.songInput)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .onSubmit { if video == nil { search.search(options.songInput) } }
                .padding(11)
                .background(Palette.canvas, in: RoundedRectangle(cornerRadius: 9))

            if let video {
                Button {
                    client.editSongs(.add(video))
                } label: {
                    Label("加入待播", systemImage: "plus")
                }
                .buttonStyle(RoomButton())
                .disabled(client.songEditPending)
            } else {
                let tracks = KaraokeTrack.search(options.songInput)
                ForEach(tracks) { track in
                    Button {
                        client.editSongs(.add(track.video))
                    } label: {
                        HStack {
                            Text(track.name).fontWeight(.semibold)
                            Text(track.artist ?? "").foregroundStyle(Palette.muted)
                            Spacer()
                            Image(systemName: "plus")
                        }
                    }
                    .buttonStyle(RoomButton())
                    .accessibilityLabel("加入待播，\(track.name)")
                    .disabled(client.songEditPending)
                }
                if let url = KaraokeTrack.searchURL(options.songInput) {
                    if search.hasKey {
                        Button {
                            search.search(options.songInput)
                        } label: {
                            Label("搜尋 YouTube 伴奏", systemImage: "magnifyingglass")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(RoomButton())
                        .disabled(search.searching && search.shows(options.songInput))
                    }
                    if search.shows(options.songInput) { youtubeResults(queue) }
                    Link(destination: url) {
                        Label(search.hasKey ? "在 YouTube 開啟搜尋" : "在 YouTube 搜尋伴奏", systemImage: "arrow.up.right")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(Palette.accent)
                }
            }

            Divider()
            if let song = queue.current?.track {
                Text("Mac · " + song.name).font(.system(size: 14, weight: .semibold))
            }
            if let next = queue.upcoming.first {
                DisclosureGroup("待播 \(queue.upcoming.count) 首 · 下一首 \(next.track.name)") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(queue.upcoming) { entry in
                            Text(entry.track.name).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
                .font(.system(size: 13))
                .tint(Palette.accent)
                Button {
                    client.editSongs(.next(next.id))
                } label: {
                    Label(queue.current == nil ? "播放第一首" : "下一首",
                          systemImage: queue.current == nil ? "play.fill" : "forward.end.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(RoomButton(filled: true))
                .disabled(client.songEditPending)
            } else {
                Text("待播清單是空的").font(.system(size: 13)).foregroundStyle(Palette.muted)
            }
        }
        .padding(19)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private func youtubeResults(_ queue: KaraokeQueue) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if search.searching {
                ProgressView().tint(Palette.accent).frame(maxWidth: .infinity).padding(.vertical, 8)
            } else if let failure = search.failure {
                Text(Self.message(failure)).font(.system(size: 13)).foregroundStyle(Palette.accent)
            } else if search.results.isEmpty {
                Text("找不到能在 Roomtone 播放的伴奏，換個關鍵字試試。")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.muted)
            }
            ForEach(search.results) { result in
                let queued = queue.current?.video == result.video || queue.upcoming.contains { $0.video == result.video }
                Button {
                    client.editSongs(.add(result.video))
                } label: {
                    HStack(spacing: 8) {
                        YouTubeResultLabel(result: result)
                        Image(systemName: queued ? "checkmark" : "plus")
                            .foregroundStyle(queued ? Palette.green : Palette.accent)
                    }
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(client.songEditPending)
                .accessibilityLabel(queued ? "已在待播，\(result.title)" : "加入待播，\(result.title)")
            }
        }
    }

    private static func message(_ failure: YouTubeSearch.Failure) -> String {
        switch failure {
        case .quota: "今天的 100 次 YouTube 搜尋已用完。請改在 YouTube 開啟搜尋，或在美西時間午夜後再試。"
        case .offline: "連不上 YouTube，請檢查網路。"
        case .rejected(let reason): "YouTube 拒絕了這次搜尋：\(reason)"
        }
    }

    private var mixerControls: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("Mac mixer").font(.system(size: 22, weight: .semibold, design: .serif))
            ForEach(MixerControl.sliders, id: \.self) { control in
                MixerSlider(control: control, value: Binding(
                    get: { client.mixer?.level(control) ?? control.defaultLevel },
                    set: { client.setMixerLevel(control, $0) }
                ))
            }
            Toggle(MixerControl.muteOutput.title, isOn: Binding(
                get: { client.mixer?.muted ?? false },
                set: { client.setMixerLevel(.muteOutput, $0 ? 1 : 0) }
            ))
            .font(.system(size: 13, weight: .semibold))
            .tint(Palette.accent)
        }
        .padding(19)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private var joinControls: some View {
        VStack(spacing: 15) {
            if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                Button {
                    options.scannerError = nil
                    options.showingScanner = true
                } label: {
                    Label("Scan room code", systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(RoomButton(filled: true))
            }
            if let scannerError = options.scannerError {
                Text(scannerError)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.accent)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 10) {
                TextField("Pairing code", text: $options.code)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(11)
                    .background(Palette.panel, in: RoundedRectangle(cornerRadius: 9))
                    .onSubmit { if !options.code.isEmpty { client.join(options.code) } }
                Button("Join") { client.join(options.code) }
                    .buttonStyle(RoomButton())
                    .disabled(options.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var title: String {
        switch client.state {
        case .idle, .issue: "Join your room"
        case .searching, .connecting: "Finding the Mac"
        case .ready: "Mic is muted"
        case .live: "Mic is live"
        }
    }

    private var detail: String {
        switch client.state {
        case .idle: "Open Roomtone on your Mac. Connect both devices to the same Wi‑Fi."
        case .searching, .connecting: "Keep Roomtone open on the Mac."
        case .ready: "When it’s your turn, turn on the mic and sing into your iPhone."
        case .live: client.mixer?.muted == true
            ? "The Mac’s mic output is muted."
            : "Your voice is playing through the Mac’s selected speakers."
        case .issue(let message): message
        }
    }
}

private struct CameraScanner: UIViewControllerRepresentable {
    let didScan: (String) -> Void
    let didFail: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(didScan: didScan, didFail: didFail) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighlightingEnabled: true
        )
        controller.delegate = context.coordinator
        context.coordinator.start(controller)
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        coordinator.cancelled = true
        controller.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var cancelled = false
        private var delivered = false
        private let didScan: (String) -> Void
        private let didFail: (String) -> Void

        init(didScan: @escaping (String) -> Void, didFail: @escaping (String) -> Void) {
            self.didScan = didScan
            self.didFail = didFail
        }

        func start(_ controller: DataScannerViewController) {
            Task { @MainActor [weak self, weak controller] in
                let authorized = await AVCaptureDevice.requestAccess(for: .video)
                guard let self, !self.cancelled, let controller else { return }
                guard authorized else {
                    self.didFail("Allow camera access in Settings or paste the Mac’s pairing code.")
                    return
                }
                do {
                    try controller.startScanning()
                } catch {
                    self.didFail("The camera is unavailable. Paste the Mac’s pairing code.")
                }
            }
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !delivered else { return }
            for item in items {
                if case .barcode(let barcode) = item, let value = barcode.payloadStringValue,
                   RoomTicket(code: value) != nil {
                    delivered = true
                    scanner.stopScanning()
                    didScan(value)
                    return
                }
            }
        }
    }
}
