import Foundation

/// Runtime switch for A/B performance comparisons between the original and optimised paths in one build.
/// Off in normal use; enabled via `SANTIAGO_OLD_PATH=1`, launch argument `-santiago.perf.old YES`, or directly in benchmarks.
nonisolated enum PerfFlags {
    nonisolated(unsafe) static var useOld: Bool = {
        ProcessInfo.processInfo.environment["SANTIAGO_OLD_PATH"] == "1"
            || UserDefaults.standard.bool(forKey: "santiago.perf.old")
    }()
}
