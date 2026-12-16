enum MixerControl: UInt8, CaseIterable, Sendable {
    // Keep these IDs in this order for the room protocol. Add new controls at the end.
    // Effect amount scales the whole voice sound. Echo and Reverb are the sound's own mix,
    // heard in full at 100% Effect amount; choosing a sound resets them.
    case mic = 0, music, noiseReduction, echo, reverb, muteOutput, effect, sound

    var title: String {
        switch self {
        case .mic: tr("麥克風音量", "Mic level")
        case .music: tr("音樂音量", "Music level")
        case .noiseReduction: tr("呼吸與口水音", "Breath & clicks")
        case .echo: tr("迴音", "Echo")
        case .reverb: tr("殘響", "Reverb")
        case .muteOutput: tr("將 Mac 麥克風輸出靜音", "Mute Mac mic output")
        case .effect: tr("效果強度", "Effect amount")
        case .sound: tr("人聲音效", "Voice sound")
        }
    }

    var defaultPercent: UInt8 {
        switch self {
        case .mic: 28
        case .music: 60
        case .noiseReduction: 45
        case .echo: VoicePreset.ktv.echo
        case .reverb: VoicePreset.ktv.reverb
        case .muteOutput: 0
        case .effect: 50
        case .sound: VoicePreset.ktv.rawValue
        }
    }

    // At 0% these controls are off, not merely quiet.
    var offAtZero: Bool { self == .noiseReduction || self == .effect }

    var defaultLevel: Double { Double(defaultPercent) / 100 }
    var mask: UInt8 { 1 << rawValue }
    static let validMask = allCases.reduce(UInt8(0)) { $0 | $1.mask }

    // Use MixerLevels.select(_:) for the sound.
    func percent(_ value: Double) -> UInt8? {
        guard value.isFinite, self != .sound else { return nil }
        if self == .muteOutput { return value >= 0.5 ? 100 : 0 }
        return UInt8((min(max(value, 0), 1) * 100).rounded())
    }
}

// The kind of room the voice is in. The Mac maps each sound to echo timing, a reverb type,
// and tone. Both apps show the title, and choosing a sound sets Echo and Reverb to its mix.
enum VoicePreset: UInt8, CaseIterable, Identifiable, Sendable {
    case ktv = 0, studio, concert, shower, church

    var id: Self { self }

    var title: String {
        switch self {
        case .ktv: tr("KTV 包廂", "KTV room")
        case .studio: tr("錄音室", "Studio")
        case .concert: tr("演唱會", "Concert")
        case .shower: tr("浴室", "Shower")
        case .church: tr("教堂", "Church")
        }
    }

    var summary: String {
        switch self {
        case .ktv: tr("溫暖的包廂音場，帶有節奏感的迴音。", "Warm hall with a rhythmic echo, like a karaoke room.")
        case .studio: tr("清晰貼近的人聲，搭配短促的迴音。", "Close, clear voice with a short plate and a light slap.")
        case .concert: tr("寬廣的舞台音場，迴音較長。", "Big hall, longer echo, and a wider voice.")
        case .shower: tr("明亮的小空間，反射快速。", "Small bright room with quick reflections.")
        case .church: tr("空曠的教堂，殘響綿長。", "Long, spacious cathedral tail.")
        }
    }

    // Echo and Reverb percentages this sound starts with.
    var echo: UInt8 {
        switch self {
        case .ktv: 80
        case .studio: 35
        case .concert: 85
        case .shower: 30
        case .church: 50
        }
    }

    var reverb: UInt8 {
        switch self {
        case .ktv: 55
        case .studio: 40
        case .concert: 70
        case .shower: 90
        case .church: 75
        }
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
        guard mute == 0 || mute == 100,
              VoicePreset(rawValue: bytes[Int(MixerControl.sound.rawValue)]) != nil else { return nil }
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
    var sound: VoicePreset { VoicePreset(rawValue: self[.sound]) ?? .ktv }

    // Chooses a sound and resets Echo and Reverb to its mix. Choosing the current sound
    // again undoes any fine-tuning.
    mutating func select(_ sound: VoicePreset) {
        self[.sound] = sound.rawValue
        self[.echo] = sound.echo
        self[.reverb] = sound.reverb
    }

    static let soundMask = MixerControl.sound.mask | MixerControl.echo.mask | MixerControl.reverb.mask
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
        commit(next, mask: control.mask)
        return true
    }

    // Sends the sound with the Echo and Reverb it resets, so the Mac applies all three together.
    mutating func select(_ sound: VoicePreset) -> Bool {
        guard var next = levels else { return false }
        next.select(sound)
        guard next != levels else { return false }
        commit(next, mask: MixerLevels.soundMask)
        return true
    }

    private mutating func commit(_ next: MixerLevels, mask: UInt8) {
        pending = MixerPatch(levels: next, mask: (pending?.mask ?? 0) | mask)
        editSequence &+= 1
        // Zero acknowledges a session that has not sent a mixer edit yet.
        if editSequence == 0 { editSequence = 1 }
        levels = next
    }

    mutating func receive(_ snapshot: MixerSnapshot, revision: UInt32) {
        if let receivedRevision, Int32(bitPattern: revision &- receivedRevision) < 0 { return }
        receivedRevision = revision
        if snapshot.acknowledgedEdit == editSequence { pending = nil }
        levels = pending?.applying(to: snapshot.levels) ?? snapshot.levels
    }
}
