import CryptoKit
import Foundation

struct RoomTicket {
    static let serviceType = "_roomtone._udp"
    private static let prefix = "roomtone:v1:"

    let roomID: String
    let key: SymmetricKey

    init() {
        roomID = String(UUID().uuidString.prefix(8))
        key = SymmetricKey(size: .bits256)
    }

    init?(code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let ticket: String
        if trimmed.hasPrefix(Self.prefix) {
            ticket = trimmed
        } else {
            guard let link = URLComponents(string: trimmed), link.scheme == "http",
                  link.host?.isEmpty == false, let fragment = link.fragment,
                  fragment.hasPrefix(Self.prefix) else { return nil }
            ticket = fragment
        }
        let parts = ticket.dropFirst(Self.prefix.count).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 8,
              parts[0].allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let bytes = Data(base64Encoded: String(parts[1])), bytes.count == 32 else { return nil }
        roomID = String(parts[0]).uppercased()
        key = SymmetricKey(data: bytes)
    }

    var serviceName: String { "Roomtone \(roomID)" }
    var code: String {
        Self.prefix + roomID + ":" + key.withUnsafeBytes { Data($0).base64EncodedString() }
    }

    /// The app reads the ticket locally. Browsers omit the fragment from HTTP requests.
    func qrPayload(webRemoteURL: URL?) -> String {
        guard let webRemoteURL, var link = URLComponents(url: webRemoteURL, resolvingAgainstBaseURL: false)
        else { return code }
        link.fragment = code
        return link.string ?? code
    }
}

/// What a phone or iPad says when it joins: which device it is, so it gets the same mic number back.
struct RoomHello: Codable, Equatable {
    /// Made once on the device and kept.
    let device: String
    /// "iPhone" or "iPad".
    let name: String
}

/// The Mac's answer to a hello and to every heartbeat: which mic this device is, and how many are in the room.
struct RoomWelcome: Codable, Equatable {
    /// 1 to `maxMics`.
    let mic: Int
    let mics: Int
    static let maxMics = 4
}

struct RoomPacket {
    enum Kind: UInt8 {
        case hello = 1, welcome, busy, heartbeat, voice, leave, mixerSnapshot, mixerPatch, songCommand, songQueuePage,
             songLibraryPage, playerState,
             /// 乾杯 from the phone. No body.
             cheers,
             /// Part of the lyrics on stage, for lining them up from the phone.
             lyricsPage,
             /// Part of the Mac's Apple Music and Spotify favorites, for the phone's song book.
             favoritesPage,
             /// The host's participant count and start cue for a raised glass.
             cheersState
    }

    static let sampleRate = 48_000.0
    /// The most samples one packet carries (10 ms). Voice goes out in 5 ms packets, which old Macs also accept.
    static let samplesPerPacket = 480
    /// Samples in one voice packet the phone sends now: 5 ms, for less delay.
    static let voiceSamples = 240
    private static let headerSize = 13

    let kind: Kind
    let session: UInt64
    let sequence: UInt32
    let samples: [Int16]
    let snapshot: MixerSnapshot?
    let patch: MixerPatch?
    let songPayload: Data?

    init(_ kind: Kind, session: UInt64, sequence: UInt32 = 0, samples: [Int16] = []) {
        self.init(kind, session: session, sequence: sequence, samples: samples, snapshot: nil, patch: nil)
    }

    init(snapshot: MixerSnapshot, session: UInt64, revision: UInt32) {
        self.init(.mixerSnapshot, session: session, sequence: revision, samples: [], snapshot: snapshot, patch: nil)
    }

    init(patch: MixerPatch, session: UInt64, sequence: UInt32) {
        self.init(.mixerPatch, session: session, sequence: sequence, samples: [], snapshot: nil, patch: patch)
    }

    init(_ kind: Kind, session: UInt64, sequence: UInt32, songPayload: Data) {
        self.init(kind, session: session, sequence: sequence, samples: [], snapshot: nil, patch: nil,
                  songPayload: songPayload)
    }

    private init(_ kind: Kind, session: UInt64, sequence: UInt32, samples: [Int16],
                 snapshot: MixerSnapshot?, patch: MixerPatch?, songPayload: Data? = nil) {
        self.kind = kind
        self.session = session
        self.sequence = sequence
        self.samples = samples
        self.snapshot = snapshot
        self.patch = patch
        self.songPayload = songPayload
    }

    func seal(with key: SymmetricKey) -> Data? {
        var bytes = Data([kind.rawValue])
        Self.append(session, to: &bytes)
        Self.append(sequence, to: &bytes)
        switch kind {
        case .mixerSnapshot:
            guard let snapshot else { return nil }
            Self.append(snapshot.acknowledgedEdit, to: &bytes)
            bytes.append(contentsOf: snapshot.levels.bytes)
        case .mixerPatch:
            guard let patch else { return nil }
            bytes.append(patch.mask)
            bytes.append(contentsOf: patch.levels.bytes)
        case .hello, .welcome, .songCommand, .songQueuePage, .songLibraryPage, .playerState, .lyricsPage, .favoritesPage, .cheersState:
            guard let songPayload, !songPayload.isEmpty, songPayload.count <= Self.samplesPerPacket * 2 else { return nil }
            bytes.append(songPayload)
        default:
            for sample in samples { Self.append(sample, to: &bytes) }
        }
        return try? ChaChaPoly.seal(bytes, using: key).combined
    }

    static func open(_ bytes: Data, with key: SymmetricKey) -> RoomPacket? {
        guard bytes.count <= headerSize + samplesPerPacket * 2 + 28,
              let box = try? ChaChaPoly.SealedBox(combined: bytes),
              let payload = try? ChaChaPoly.open(box, using: key),
              payload.count >= headerSize, let kind = Kind(rawValue: payload[0]) else { return nil }
        let mixerSize = MixerControl.allCases.count
        let bodySize: Int
        switch kind {
        case .voice:
            // Any whole number of samples up to 10 ms, so 5 ms packets and older 10 ms ones both work.
            bodySize = payload.count - headerSize
            guard bodySize > 0, bodySize % 2 == 0, bodySize <= samplesPerPacket * 2 else { return nil }
        case .mixerSnapshot: bodySize = 4 + mixerSize
        case .mixerPatch: bodySize = 1 + mixerSize
        case .hello, .welcome, .songCommand, .songQueuePage, .songLibraryPage, .playerState, .lyricsPage, .favoritesPage, .cheersState:
            bodySize = payload.count - headerSize
            guard bodySize > 0 else { return nil }
        default: bodySize = 0
        }
        guard payload.count == headerSize + bodySize else { return nil }

        return payload.withUnsafeBytes { raw in
            let session = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 1, as: UInt64.self))
            let sequence = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 9, as: UInt32.self))
            switch kind {
            case .mixerSnapshot:
                let acknowledgment = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: headerSize, as: UInt32.self))
                guard let levels = MixerLevels(bytes: Array(raw.suffix(mixerSize))) else { return nil }
                return RoomPacket(snapshot: MixerSnapshot(levels: levels, acknowledgedEdit: acknowledgment),
                                  session: session, revision: sequence)
            case .mixerPatch:
                guard sequence != 0, let levels = MixerLevels(bytes: Array(raw.suffix(mixerSize))),
                      let patch = MixerPatch(levels: levels, mask: raw[headerSize]) else { return nil }
                return RoomPacket(patch: patch, session: session, sequence: sequence)
            case .hello, .welcome, .songCommand, .songQueuePage, .songLibraryPage, .playerState, .lyricsPage, .favoritesPage, .cheersState:
                return RoomPacket(kind, session: session, sequence: sequence,
                                  songPayload: Data(raw.dropFirst(headerSize)))
            default:
                let samples = stride(from: headerSize, to: raw.count, by: 2).map { offset in
                    Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: Int16.self))
                }
                return RoomPacket(kind, session: session, sequence: sequence, samples: samples)
            }
        }
    }

    private static func append<T: FixedWidthInteger>(_ number: T, to data: inout Data) {
        var value = number.littleEndian
        withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
    }
}
