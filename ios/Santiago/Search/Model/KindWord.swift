import Foundation

/// The name of a kind of place inside a sentence: "Finding the best cafés here…", "No pharmacies found here."
nonisolated enum KindWord {
    /// How the app writes it: in its language, small except in German (set in `SearchStore.attach`).
    nonisolated(unsafe) static var inSentence: @Sendable (_ label: String) -> String = { $0.lowercased() }
}
