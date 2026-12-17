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
            PhoneRoot(client: client)
                .preferredColorScheme(.dark)
                .onChange(of: client.state) { _, state in
                    UIApplication.shared.isIdleTimerDisabled = state == .live
                }
                // Lock the phone or switch apps and it lets the room go; come back and it joins the same room again.
                .onChange(of: phase, initial: true) { _, newPhase in
                    switch newPhase {
                    case .background: client.suspend()
                    case .active: client.resume()
                    default: break
                    }
                }
        }
    }
}

/// The phone is a remote, and flips over into a mic.
private struct PhoneRoot: View {
    @ObservedObject var client: MicClient
    @StateObject private var model = RemoteModel()
    @StateObject private var history = SongHistory()
    @State private var mic = false
    @ObservedObject private var cheers = CheersCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    var body: some View {
        FlipCard(angle: mic ? 180 : 0) {
            RemoteView(client: client, model: model, history: history, flip: flip)
        } back: {
            CordedMicView(client: client, flip: flip)
        }
        .overlay {
            if cheers.raising {
                CheersPhoneView(client: client).transition(.opacity)
            }
        }
        .overlay { FilmGrain() }
        .background(Color.black.ignoresSafeArea())
        .onAppear {
            if !reduceMotion { Tilt.shared.start() }
            #if targetEnvironment(simulator)
            // Testing a second mic: the simulator has no camera, so a test can leave the room code here.
            if let code = UserDefaults.standard.string(forKey: "RoomtoneTestJoin") {
                UserDefaults.standard.removeObject(forKey: "RoomtoneTestJoin")
                client.join(code)
            }
            #endif
            #if ROOMTONE_DEMO
            if UserDefaults.standard.bool(forKey: "RoomtoneDemo") {
                client.showDemo()
                history.addDemoSongs()
            }
            #endif
        }
        .onChange(of: phase) { _, now in
            if now == .active && (!reduceMotion || cheers.raising) { Tilt.shared.start() } else { Tilt.shared.stop() }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if phase == .active && (!reduced || cheers.raising) { Tilt.shared.start() } else { Tilt.shared.stop() }
        }
        .onChange(of: client.state) { _, state in
            if state != .ready && state != .live { mic = false }
        }
        // Songs seen in the room go in the phonebook, once their names are known.
        .onChange(of: queueNames, initial: true) { _, _ in history.note(client.songs) }
    }

    private var queueNames: [String] {
        guard let queue = client.songs else { return [] }
        return ([queue.current].compactMap { $0 } + queue.upcoming).map { $0.id.uuidString + ($0.track?.name ?? "") }
    }

    private func flip() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.34)) { mic.toggle() }
    }
}

/// Two faces of one card that turns over end over end, like the phone turned over to sing.
private struct FlipCard<Front: View, Back: View>: View, Animatable {
    var angle: Double
    @ViewBuilder let front: () -> Front
    @ViewBuilder let back: () -> Back

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        let showingBack = angle >= 90
        ZStack {
            front()
                .opacity(showingBack ? 0 : 1)
                .allowsHitTesting(!showingBack)
                .accessibilityHidden(showingBack)
            back()
                .rotation3DEffect(.degrees(180), axis: (x: 1, y: 0, z: 0))
                .opacity(showingBack ? 1 : 0)
                .allowsHitTesting(showingBack)
                .accessibilityHidden(!showingBack)
        }
        .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), perspective: 0.35)
    }
}

/// Reads the room's QR code from the Mac's screen.
struct CameraScanner: UIViewControllerRepresentable {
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
                    self.didFail(tr("請在「設定」中允許取用相機，或貼上 Mac 的配對碼。", "Allow camera access in Settings or paste the Mac’s pairing code."))
                    return
                }
                do {
                    try controller.startScanning()
                } catch {
                    self.didFail(tr("無法使用相機，請貼上 Mac 的配對碼。", "The camera is unavailable. Paste the Mac’s pairing code."))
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
