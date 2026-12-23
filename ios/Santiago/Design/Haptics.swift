import CoreHaptics
import os
import SwiftUI

extension View {
    /// Is felt when `trigger` changes. Only for what a touch changes: where it can change by itself too, `Haptics.play` in the button's action.
    func haptic<T: Equatable>(_ h: Haptic, trigger: T, when condition: ((_ old: T, _ new: T) -> Bool)? = nil) -> some View {
        haptic(trigger: trigger) { old, new in condition?(old, new) ?? true ? h : nil }
    }

    /// Which one depends on the change: `.haptic(trigger: isOn) { _, on in .toggle(on) }`.
    func haptic<T: Equatable>(trigger: T, _ which: @escaping (_ old: T, _ new: T) -> Haptic?) -> some View {
        sensoryFeedback(trigger: trigger) { old, new in
            guard let h = which(old, new), Haptics.lets(h) else { return nil }
            if case .pattern = h.feel { HapticPlayer.shared.play(h) }
            return h.feel.sensory
        }
    }
}

/// What the hand feels, by its meaning (`Haptic`; docs/design.md). The only file that knows the system's generators and Core Haptics.
/// Without the hardware, and while the system forbids it (the microphone is recording, Low Power Mode), all of it is silent.
enum Haptics {
    /// Settings › Haptic feedback (`SettingsStore`, handed on by `SantiagoApp`).
    static var isOn = true

    private static var gate = HapticGate()
    private static let selection = UISelectionFeedbackGenerator()
    private static let notice = UINotificationFeedbackGenerator()
    private static var impacts: [HapticFeel.Touch: UIImpactFeedbackGenerator] = [:]

    /// For code without a view.
    static func play(_ h: Haptic) {
        guard lets(h) else { return }
        switch h.feel {
        case .selection: selection.selectionChanged()
        case .impact(let touch, let strength): impact(touch).impactOccurred(intensity: strength)
        case .notice(let n): play(n)
        case .pattern: HapticPlayer.shared.play(h)
        }
    }

    /// Shortly before it may be needed (a finger begins to pull), so that it comes at once.
    static func prepare(_ h: Haptic) {
        guard h.plays(isOn: isOn) else { return }
        switch h.feel {
        case .selection: selection.prepare()
        case .impact(let touch, _): impact(touch).prepare()
        case .notice: notice.prepare()
        case .pattern: HapticPlayer.shared.prepare()
        }
    }

    fileprivate static func play(_ n: HapticFeel.Notice) {
        notice.notificationOccurred(n == .success ? .success : n == .warning ? .warning : .error)
    }

    private static func impact(_ touch: HapticFeel.Touch) -> UIImpactFeedbackGenerator {
        if let g = impacts[touch] { return g }
        let style: UIImpactFeedbackGenerator.FeedbackStyle = switch touch { case .light: .light; case .medium: .medium; case .soft: .soft; case .rigid: .rigid }
        let g = UIImpactFeedbackGenerator(style: style)
        impacts[touch] = g
        return g
    }

    /// Whether `h` is to be felt now.
    fileprivate static func lets(_ h: Haptic) -> Bool {
        guard h.plays(isOn: isOn), UIApplication.shared.applicationState != .background, gate.lets(h, at: ProcessInfo.processInfo.systemUptime) else { return false }
        #if DEBUG
        log.debug("\(String(describing: h), privacy: .public)")
        #endif
        return true
    }

    #if DEBUG
    /// The simulator has no haptics: `xcrun simctl spawn booted log stream --level debug --predicate 'category == "haptics"'` says what would be felt.
    private static let log = Logger(subsystem: "app.omniroute.santiago", category: "haptics")
    #endif
}

private extension HapticFeel {
    /// nil for a pattern, which SwiftUI has no word for.
    var sensory: SensoryFeedback? {
        switch self {
        case .selection: .selection
        case .impact(.light, let s): .impact(weight: .light, intensity: s)
        case .impact(.medium, let s): .impact(weight: .medium, intensity: s)
        case .impact(.soft, let s): .impact(flexibility: .soft, intensity: s)
        case .impact(.rigid, let s): .impact(flexibility: .rigid, intensity: s)
        case .notice(.success): .success
        case .notice(.warning): .warning
        case .notice(.error): .error
        case .pattern: nil
        }
    }
}

/// Plays the patterns. The engine starts when one is needed, stops itself when idle, and is made anew after the system took it away.
private final class HapticPlayer {
    static let shared = HapticPlayer()
    private let isSupported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var engine: CHHapticEngine?

    func prepare() {
        guard isSupported else { return }
        try? ready().start { _ in }
    }

    func play(_ h: Haptic) {
        guard isSupported, case .pattern(_, let instead) = h.feel else { return }
        for _ in 0..<2 { // (the second time with a new engine)
            do {
                guard let pattern = try h.pattern() else { return }
                let engine = try ready()
                try engine.start()
                try engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
                return
            } catch { engine = nil }
        }
        Haptics.play(instead)
    }

    private func ready() throws -> CHHapticEngine {
        if let engine { return engine }
        let new = try CHHapticEngine(), id = ObjectIdentifier(new)
        new.playsHapticsOnly = true
        new.isAutoShutdownEnabled = true
        // (both are called on a thread of the engine's)
        new.stoppedHandler = { @Sendable [weak self] reason in
            if reason != .idleTimeout { Task { @MainActor [weak self] in self?.drop(id) } }
        }
        new.resetHandler = { @Sendable [weak self] in Task { @MainActor [weak self] in self?.drop(id) } }
        engine = new
        return new
    }

    private func drop(_ id: ObjectIdentifier) {
        if let engine, ObjectIdentifier(engine) == id { self.engine = nil }
    }
}
