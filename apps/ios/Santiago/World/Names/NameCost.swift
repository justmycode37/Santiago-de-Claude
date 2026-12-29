import QuartzCore

/// What the names of the ground cost the main thread, from each frame to the next: all of it, what comes from the feed and the map's signs too. Nothing in a release.
enum NameCost {
    @inline(__always)
    static func time<T>(_ work: () -> T) -> T {
        #if DEBUG
            let start = busy, since = CACurrentMediaTime()
            defer { now.busy += busy - start; now.wall += CACurrentMediaTime() - since }
        #endif
        return work()
    }

    #if DEBUG
        /// Seconds of the processor, and by the clock, with what was waited for.
        struct Took { var busy = 0.0, wall = 0.0 }
        private static var now = Took()
        private static var busy: Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
        /// Each frame's, while it is measured (`WorldScenes`).
        private static var frames: [Took]?
        static func begin() {
            (frames, now) = ([], Took()); frames?.reserveCapacity(4000)
        }
        static func end() -> [Took] {
            defer { frames = nil }; return frames ?? []
        }
        static func frame() {
            frames?.append(now); now = Took()
        }
    #endif
}
