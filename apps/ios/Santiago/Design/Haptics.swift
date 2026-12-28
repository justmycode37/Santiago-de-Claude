import CoreHaptics
import os
import SwiftUI

extension View {
    /// Is felt when a finger changes `trigger` (`Haptics.answer`).
    /// - Parameter always: also when it changes by itself, or more than once under the same finger
    func haptic<T: Equatable>(
        _ h: Haptic,
        trigger: T,
        always: Bool = false,
        when condition: ((_ old: T, _ new: T) -> Bool)? = nil
    ) -> some View {
        haptic(trigger: trigger, always: always) { old, new in condition?(old, new) ?? true ? h : nil }
    }

    /// Which one depends on the change: `.haptic(trigger: isOn) { _, on in .toggle(on) }`.
    func haptic<T: Equatable>(trigger: T, always: Bool = false,
                              _ which: @escaping (_ old: T, _ new: T) -> Haptic?) -> some View
    {
        onChange(of: trigger) { old, new in
            guard let h = which(old, new) else { return }
            if always { Haptics.play(h) } else { Haptics.answer(h) }
        }
    }
}

extension PrimitiveButtonStyleConfiguration {
    /// The button of a style of ours: it answers the finger, with what its action plays if that says more. nil: what comes of the tap is
    /// felt, a moment later.
    /// While a finger moves the list or row it lies in it does nothing (`softEdges`, `knowsItsDrag`).
    func felt(_ h: Haptic? = .select) -> some View {
        FeltButton(configuration: self, haptic: h)
    }
}

private struct FeltButton: View {
    let configuration: PrimitiveButtonStyleConfiguration
    let haptic: Haptic?
    @Environment(\.listDrag) private var list

    var body: some View {
        Button(role: configuration.role) {
            // (iOS can leave a slow finger on the button though the list goes along with it: lifted, it would open what they only scrolled by)
            guard list?.isDragged != true else { return }
            configuration.trigger()
            if let haptic { Haptics.answer(haptic) }
        } label: { configuration.label }
    }
}

/// The system's styles, for a button that answers the finger (`.feltPlain` for `.plain`).
struct FeltStyle<Look: PrimitiveButtonStyle>: PrimitiveButtonStyle {
    let look: Look
    func makeBody(configuration: Configuration) -> some View {
        configuration.felt().buttonStyle(look)
    }
}

extension PrimitiveButtonStyle where Self == FeltStyle<PlainButtonStyle> {
    static var feltPlain: Self { FeltStyle(look: .plain) }
}
extension PrimitiveButtonStyle where Self == FeltStyle<GlassButtonStyle> {
    static var feltGlass: Self { FeltStyle(look: .glass) }
}
extension PrimitiveButtonStyle where Self == FeltStyle<BorderedButtonStyle> {
    static var feltBordered: Self { FeltStyle(look: .bordered) }
}
extension PrimitiveButtonStyle where Self == FeltStyle<BorderedProminentButtonStyle> {
    static var feltBorderedProminent: Self { FeltStyle(look: .borderedProminent) }
}
extension PrimitiveButtonStyle where Self == FeltStyle<GlassProminentButtonStyle> {
    static var feltProminent: Self { FeltStyle(look: .glassProminent) }
}

/// What the hand feels, by its meaning (`Haptic`; docs/design.md). The only file that knows the system's generators and Core Haptics.
/// Without the hardware, and while the system forbids it (the microphone is recording), all of it is silent.
enum Haptics {
    /// Settings › Haptic feedback (`SettingsStore`, handed on by `SantiagoApp`).
    static var isOn = true

    private static var gate = HapticGate()
    private static let selection = UISelectionFeedbackGenerator()
    private static let notice = UINotificationFeedbackGenerator()
    private static var impacts: [HapticFeel.Touch: UIImpactFeedbackGenerator] = [:]

    /// The answer to a touch: only when a finger is on the screen or has just left it, and nothing was felt for that touch yet
    /// (`HapticTouch`). For all that can also happen without one.
    @discardableResult
    static func answer(_ h: Haptic) -> Bool {
        isTouched && play(h)
    }

    /// A finger waits for an answer.
    static var isTouched: Bool { gate.touch.waits(at: ProcessInfo.processInfo.systemUptime) }
    static func touchBegins() {
        gate.touch.begins()
    }
    static func touchEnds() {
        gate.touch.ends(at: ProcessInfo.processInfo.systemUptime)
    }

    /// A list pulled down has its answer.
    static func refreshed(_ isFine: Bool = true) {
        if !Task.isCancelled { play(isFine ? .snap : .warning) }
    }

    /// Not at once but at the end of this turn of the main actor: of several only the one that says most is felt (`HapticGate`).
    /// - Returns: whether it is felt, but for what says more in the same turn
    @discardableResult
    static func play(_ h: Haptic, state: UIApplication.State = UIApplication.shared.applicationState) -> Bool {
        if h == .start { prepare(.getOff) } // (a trip begins: its engine is there when it is needed)
        // (in the background the system plays nothing: a notification says it there)
        guard h.plays(isOn: isOn), h.plays(isInFront: state == .active), state != .background else { return false }
        guard gate.ask(h) else { return true }
        Task {
            guard let (h, wait) = gate.next(at: ProcessInfo.processInfo.systemUptime) else { return }
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            give(h)
        }
        return true
    }

    private static func give(_ h: Haptic) {
        #if DEBUG
            log.debug("\(String(describing: h), privacy: .public)")
            write(h)
        #endif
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
        let style: UIImpactFeedbackGenerator
            .FeedbackStyle = switch touch
        {
        case .light: .light; case .medium: .medium; case .soft: .soft; case .rigid: .rigid
        }
        let g = UIImpactFeedbackGenerator(style: style)
        impacts[touch] = g
        return g
    }

    #if DEBUG
        /// A line each in the file SANTIAGO_HAPTICS names, for the UI tests.
        private static func write(_ h: Haptic) {
            guard let path = ProcessInfo.processInfo.environment["SANTIAGO_HAPTICS"],
                  let file = FileHandle(forWritingAtPath: path) else { return }
            file.seekToEndOfFile()
            file.write(Data("\(h)\n".utf8))
            try? file.close()
        }
        /// The simulator has no haptics: `xcrun simctl spawn booted log stream --level debug --predicate 'category == "haptics"'` says what would be felt.
        private static let log = Logger(subsystem: "app.omniroute.santiago", category: "haptics")
    #endif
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
        Task {
            for _ in 0 ..< 2 where await plays(h) { return } // (the second time with a new engine)
            Haptics.play(instead)
        }
    }

    /// (starting the engine takes a moment, which the screen does not wait for)
    private func plays(_ h: Haptic) async -> Bool {
        do {
            guard let pattern = try h.pattern() else { return true }
            let engine = try ready()
            try await engine.start()
            try engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
            return true
        } catch {
            engine = nil
            return false
        }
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
