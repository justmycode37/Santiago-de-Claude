import Foundation

/// How long what the search says stays ("“Gym” removed · Undo"), and how VoiceOver says it. `isAssisted`: VoiceOver or Switch Control runs,
/// with which the way to "Undo" takes longer than a tap.
nonisolated enum NoticeRules {
    static func seconds(hasUndo: Bool, isAssisted: Bool) -> Double {
        !hasUndo ? 3 : isAssisted ? 30 : 6
    }

    /// It stays so long that it needs a button to put it away.
    static func canClose(hasUndo: Bool, isAssisted: Bool) -> Bool {
        hasUndo && isAssisted
    }

    /// "“Gym” removed. Undo available"
    static func spoken(_ text: String, hasUndo: Bool, isAssisted: Bool) -> String {
        guard hasUndo, isAssisted else { return text }
        return text + (text.last.map { ".!?…".contains($0) } == true ? " " : ". ") + String(localized: "Undo available")
    }
}
