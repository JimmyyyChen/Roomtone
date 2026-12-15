enum MixerControl: UInt8, CaseIterable, Sendable {
    // Keep these IDs in this order for the room protocol.
    case mic = 0, music, noiseReduction, echo, reverb, muteOutput

    static let sliders: [Self] = [.mic, .music, .noiseReduction, .echo, .reverb]

    var title: String {
        switch self {
        case .mic: "Mic level"
        case .music: "Music level"
        case .noiseReduction: "Breath & clicks"
        case .echo: "Echo"
        case .reverb: "Room reverb"
        case .muteOutput: "Mute Mac mic output"
        }
    }

    var defaultPercent: UInt8 {
        switch self {
        case .mic: 28
        case .music: 60
        case .noiseReduction: 45
        case .echo: 55
        case .reverb: 40
        case .muteOutput: 0
        }
    }

    var defaultLevel: Double { Double(defaultPercent) / 100 }
    var mask: UInt8 { 1 << rawValue }
    static let validMask = allCases.reduce(UInt8(0)) { $0 | $1.mask }

    func percent(_ value: Double) -> UInt8? {
        guard value.isFinite else { return nil }
        if self == .muteOutput { return value >= 0.5 ? 100 : 0 }
        return UInt8((min(max(value, 0), 1) * 100).rounded())
    }
}

struct MixerLevels: Equatable, Sendable {
    private(set) var bytes: [UInt8]

    init() {
        bytes = MixerControl.allCases.map(\.defaultPercent)
    }

    init?(bytes: [UInt8]) {
        guard bytes.count == MixerControl.allCases.count, bytes.allSatisfy({ $0 <= 100 }) else { return nil }
        let mute = bytes[Int(MixerControl.muteOutput.rawValue)]
        guard mute == 0 || mute == 100 else { return nil }
        self.bytes = bytes
    }

    subscript(control: MixerControl) -> UInt8 {
        get { bytes[Int(control.rawValue)] }
        set { bytes[Int(control.rawValue)] = newValue }
    }

    func level(_ control: MixerControl) -> Double {
        Double(self[control]) / 100
    }

    var muted: Bool { self[.muteOutput] == 100 }
}

struct MixerPatch: Equatable, Sendable {
    let levels: MixerLevels
    let mask: UInt8

    init?(levels: MixerLevels, mask: UInt8) {
        guard mask != 0, mask & ~MixerControl.validMask == 0 else { return nil }
        self.levels = levels
        self.mask = mask
    }

    func applying(to current: MixerLevels) -> MixerLevels {
        var result = current
        for control in MixerControl.allCases where mask & control.mask != 0 {
            result[control] = levels[control]
        }
        return result
    }
}

struct MixerSnapshot: Equatable, Sendable {
    let levels: MixerLevels
    let acknowledgedEdit: UInt32
}

// Mixes unacknowledged phone edits over the latest Mac snapshot. A new patch carries
// every pending control, so a dropped or reordered UDP packet cannot lose a slider edit.
struct RemoteMixer {
    private(set) var levels: MixerLevels?
    private(set) var pending: MixerPatch?
    private(set) var editSequence: UInt32 = 0
    private var receivedRevision: UInt32?

    mutating func edit(_ control: MixerControl, level: Double) -> Bool {
        guard var next = levels, let percent = control.percent(level), next[control] != percent else { return false }
        next[control] = percent
        let mask = (pending?.mask ?? 0) | control.mask
        pending = MixerPatch(levels: next, mask: mask)
        editSequence &+= 1
        // Zero acknowledges a session that has not sent a mixer edit yet.
        if editSequence == 0 { editSequence = 1 }
        levels = next
        return true
    }

    mutating func receive(_ snapshot: MixerSnapshot, revision: UInt32) {
        if let receivedRevision, Int32(bitPattern: revision &- receivedRevision) < 0 { return }
        receivedRevision = revision
        if snapshot.acknowledgedEdit == editSequence { pending = nil }
        levels = pending?.applying(to: snapshot.levels) ?? snapshot.levels
    }
}
