import CoreHaptics

/// What a touch says back, by what it means (docs/design.md, "Haptics"). How it feels is decided here and nowhere else; it is played by
/// `.haptic(_:trigger:)` and `Haptics.play(_:)` (Design/Haptics.swift).
nonisolated enum Haptic: Hashable, Sendable {
    /// Another choice, tab, row or chip.
    case select
    /// A switch of our own. (The system's switches are felt by themselves.)
    case toggle(Bool)
    /// Something opens: a page, a card, a sheet.
    case open
    /// Something the finger moves or has sent off comes to rest: a sheet, the side menu, the map, a refreshed list.
    case snap
    /// A long press takes hold.
    case lift
    /// From and to change places.
    case swap
    case success, warning, failure
    /// A trip starts.
    case start
    /// The next step of a trip is on.
    case next
    /// Get off soon: the strongest there is.
    case getOff
    case arrived
}

/// How it feels: one of the system's own, or a pattern.
nonisolated enum HapticFeel: Equatable, Sendable {
    enum Touch: Sendable { case light, medium, soft, rigid }
    enum Notice: Sendable { case success, warning, error }
    case selection
    case impact(Touch, Double)
    case notice(Notice)
    /// `instead` where Core Haptics does not play.
    case pattern([HapticPulse], instead: Notice)
}

/// A piece of a pattern: a tap, or a buzz of some length, in seconds.
nonisolated struct HapticPulse: Equatable, Sendable {
    var at: Double
    var length = 0.0
    /// 0…1: how strong, and from dull to crisp.
    var strength: Double, sharpness: Double
}

nonisolated extension Haptic {
    static let all: [Haptic] = [
        .select,
        .toggle(true),
        .toggle(false),
        .open,
        .snap,
        .lift,
        .swap,
        .success,
        .warning,
        .failure,
        .start,
        .next,
        .getOff,
        .arrived
    ]

    var feel: HapticFeel {
        switch self {
        case .select: .selection
        case .toggle(let on): on ? .impact(.light, 0.9) : .impact(.light, 0.5)
        case .open: .impact(.soft, 0.6)
        case .snap: .impact(.soft, 0.85)
        case .lift: .impact(.medium, 0.9)
        case .swap: .impact(.rigid, 0.6)
        case .success: .notice(.success)
        case .warning: .notice(.warning)
        case .failure: .notice(.error)
        case .start: .impact(.medium, 1)
        case .next: .impact(.light, 1)
        // three knocks, each with a buzz behind it
        case .getOff: .pattern([0, 0.4, 0.8].flatMap { t in
                [
                    HapticPulse(at: t, strength: 1, sharpness: 0.6),
                    HapticPulse(at: t + 0.03, length: 0.24, strength: 1, sharpness: 0.35)
                ]
            }, instead: .warning)
        // two quick steps up and a soft end
        case .arrived: .pattern([
                HapticPulse(at: 0, strength: 0.5, sharpness: 0.4), HapticPulse(at: 0.12, strength: 0.7, sharpness: 0.5),
                HapticPulse(at: 0.28, strength: 1, sharpness: 0.6), HapticPulse(
                    at: 0.3,
                    length: 0.25,
                    strength: 0.4,
                    sharpness: 0.2
                ),
            ], instead: .success)
        }
    }

    /// Settings › Haptic feedback silences all but the warning to get off, which has a switch of its own (`Settings.alightBuzz`).
    func plays(isOn: Bool) -> Bool {
        isOn || self == .getOff
    }

    /// Only what a hand on the app has done is felt: nothing while a call, the control centre or another app lies over it. The warning to get
    /// off is.
    func plays(isInFront: Bool) -> Bool {
        isInFront || self == .getOff
    }

    /// How long it takes, in seconds, and the pause after it. (Those of the system do not say: a notice is two or three taps, the others one.)
    var length: Double {
        switch feel {
        case .selection, .impact: 0.1
        case .notice: 0.3
        case .pattern(let pulses, _): pulses.map { $0.at + $0.length }.max() ?? 0
        }
    }

    /// Which of two at the same moment is felt.
    fileprivate var weight: Int {
        switch self {
        case .select: 0
        case .snap: 1
        case .toggle, .open, .lift, .swap, .next: 2
        case .success, .start: 3
        case .warning, .failure, .arrived: 4
        case .getOff: 5
        }
    }

    /// For Core Haptics; nil for what the system's generators play.
    func pattern() throws -> CHHapticPattern? {
        guard case .pattern(let pulses, _) = feel else { return nil }
        return try CHHapticPattern(events: pulses.map { p in
            let how = [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(p.strength)),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: Float(p.sharpness))
            ]
            return p.length > 0 ? CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: how,
                relativeTime: p.at,
                duration: p.length
            )
                : CHHapticEvent(eventType: .hapticTransient, parameters: how, relativeTime: p.at)
        }, parameters: [])
    }
}

/// Never two at once. Of all that is asked for in one go only the one that says most is played. While one is still felt, one that says
/// more waits for its end, and any other is left out.
nonisolated struct HapticGate {
    /// What was felt answers it.
    var touch = HapticTouch()
    private var asked: Haptic?
    private var last: (weight: Int, until: Double)?

    /// Whether it is the first of its go: `next(at:)` is to be called at the end of it.
    mutating func ask(_ h: Haptic) -> Bool {
        defer { if h.weight > asked?.weight ?? -1 { asked = h } }
        return asked == nil
    }

    /// What is played of this go, and in how many seconds.
    mutating func next(at now: Double) -> (haptic: Haptic, wait: Double)? {
        guard let h = asked else { return nil }
        asked = nil
        touch.answered() // (only now: all that is asked for in one go is weighed)
        let start = max(now, last?.until ?? now)
        if let last, start > now, h.weight <= last.weight { return nil }
        last = (h.weight, start + h.length)
        return (h, start - now)
    }
}

/// One touch, one answer: whether a finger waits for one. What the app does by itself finds none, and so does the second answer to the
/// same touch.
nonisolated struct HapticTouch {
    /// So long after the finger has gone something still comes of it.
    static let after = 0.7
    private var isDown = false, isAnswered = true
    private var lifted = -Double.infinity

    mutating func begins() {
        (isDown, isAnswered) = (true, false)
    }
    mutating func ends(at now: Double) {
        (isDown, lifted) = (false, now)
    }
    /// Something was felt.
    mutating func answered() {
        isAnswered = true
    }
    func waits(at now: Double) -> Bool {
        !isAnswered && (isDown || now - lifted < Self.after)
    }
}

/// A point that is felt once each time a finger passes it, and not again and again while it trembles there.
nonisolated struct HapticPoint {
    let at: Double, slack: Double
    private(set) var isPast: Bool

    init(_ at: Double, slack: Double, isPast: Bool) {
        (self.at, self.slack, self.isPast) = (at, slack, isPast)
    }

    /// The finger is at `x`: whether it has just passed.
    mutating func passes(_ x: Double) -> Bool {
        settles(isPast ? x > at - slack : x > at + slack)
    }

    /// The finger was lifted and it comes to rest there: whether that has not been felt yet (a flick).
    mutating func settles(_ past: Bool) -> Bool {
        defer { isPast = past }
        return past != isPast
    }
}
