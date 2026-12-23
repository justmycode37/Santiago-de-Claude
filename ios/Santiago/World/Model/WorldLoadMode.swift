import Foundation

/// Switches between the fast loading path and the legacy one so both can be measured side by side in one build.
nonisolated enum WorldLoadMode {
    /// Set true only by benchmarks comparing against the legacy loading path.
    nonisolated(unsafe) static var legacy = false
}
