import Foundation
import os
import QuartzCore

/// When what the world needs to be seen was there, in seconds since the app was started: a line in the log for each, the first time only. In debug builds; nothing of it
/// is in the app people get.
enum WorldStages {
    #if DEBUG
        private static var reached: Set<String> = []
        private static let log = Logger(subsystem: "app.omniroute.santiago", category: "Stages")
        private static let began: Double = {
            var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [
                CTL_KERN,
                KERN_PROC,
                KERN_PROC_PID,
                getpid()
            ]
            guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return Date().timeIntervalSince1970 }
            let t = info.kp_proc.p_starttime
            return Double(t.tv_sec) + Double(t.tv_usec) / 1e6
        }()

        static func reach(_ stage: String, _ isThere: Bool = true) {
            guard isThere, reached.insert(stage).inserted else { return }
            let seconds = Date().timeIntervalSince1970 - began
            log.notice("\(seconds, format: .fixed(precision: 3), privacy: .public) \(stage, privacy: .public)")
        }
        /// What the main thread stood still for, 30 ms or more: a line each time.
        static func took(_ what: String, since: CFTimeInterval) {
            let took = CACurrentMediaTime() - since
            guard took >= 0.03 else { return }
            log
                .notice(
                    "\(Date().timeIntervalSince1970 - began, format: .fixed(precision: 3), privacy: .public) main thread: \(Int(took * 1000)) ms \(what, privacy: .public)"
                )
        }
        /// How late a timer of 50 ms is on Swift's own threads in the next 5 s, at most: they are shared by the decodes, the ground's pages and all meshes, and while each of them has one
        /// of those, whoever waits comes late. (As urgent as the decodes: others have threads of their own.)
        static func timers(after stage: String) {
            guard reached.insert("timers after \(stage)").inserted else { return }
            Task.detached(priority: .userInitiated) { [log, began] in
                let clock = ContinuousClock(), start = clock.now
                var latest = Duration.zero, at = Duration.zero, late = 0, count = 0
                while clock.now - start < .seconds(5) {
                    let due = clock.now + .milliseconds(50)
                    try? await Task.sleep(until: due, tolerance: .zero, clock: clock)
                    let by = clock.now - due
                    if by > latest { (latest, at) = (by, due - start) }
                    if by > .milliseconds(16) { late += 1 }
                    count += 1
                }
                let seconds = Date().timeIntervalSince1970 - began, ms: Double = latest / .milliseconds(1),
                    when: Double = at / .seconds(1), often = "\(late) of \(count)"
                log
                    .notice(
                        "\(seconds, format: .fixed(precision: 3), privacy: .public) timers after \(stage, privacy: .public): latest \(Int(ms)) ms at \(when, format: .fixed(precision: 3), privacy: .public) s, \(often, privacy: .public) more than 16 ms"
                    )
            }
        }
    #else
        @inline(__always) static func timers(after: @autoclosure () -> String) {}
        @inline(__always) static func took(_ what: @autoclosure () -> String,
                                           since: @autoclosure () -> CFTimeInterval) {}
        @inline(__always) static func reach(
            _ stage: @autoclosure () -> String,
            _ isThere: @autoclosure () -> Bool = true
        ) {}
    #endif
}
