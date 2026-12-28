import QuartzCore

/// What the map's own work on the main thread took since `MapMeter` last asked, by part. Nothing in a release.
enum MapCost {
    @inline(__always)
    static func time<T>(_ part: @autoclosure () -> String, _ work: () -> T) -> T {
        #if DEBUG
            let start = busy
            defer { spent[part(), default: 0] += busy - start }
        #endif
        return work()
    }

    #if DEBUG
        /// Seconds the processor has worked for the thread: what it waits for on a busy Mac does not count.
        private static var busy: Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
        static func add(_ part: String, _ seconds: Double) {
            spent[part, default: 0] += seconds
        }
        /// When MapLibre began to draw the frame it is at.
        static var drawingSince: Double?
        private static var spent: [String: Double] = [:]
        static func take() -> [String: Double] {
            defer { spent = [:] }; return spent
        }
    #endif
}
