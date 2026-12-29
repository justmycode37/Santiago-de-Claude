import Foundation
import os

/// Photos are decoded one after the other, on a thread of their own. Ten at once is what a page of them asks for, and that is more memory than
/// any phone should give; and the system's decoder makes its caller wait: on Swift's own threads, of which there are only as many as the
/// processor has cores, everything else in the app would wait with it. (The simulator's gave some up, or never came back at all.)
nonisolated final class PhotoLine: Sendable {
    private let line = DispatchQueue(label: "explore-photos", qos: .userInitiated)

    /// `work` when its turn comes; nil without it where nobody waits for it any more.
    func turn<T: Sendable>(_ work: @escaping @Sendable () -> T?) async -> T? {
        let isLeft = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { next in
                line.async { next.resume(returning: isLeft.withLock { $0 } ? nil : autoreleasepool(invoking: work)) }
            }
        } onCancel: { isLeft.withLock { $0 = true } }
    }
}
