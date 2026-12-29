#if DEBUG
    import Metal
    import ObjectiveC
    import UIKit

    /// How long MapLibre waits, on the main thread, for the programs it has the graphics chip's compiler make when it first needs them:
    /// stands round the two calls of the device. For `map-meter` alone.
    enum ShaderTimes {
        private static var spent: [(what: String, ms: Double, at: Double)] = []
        private static let began = CACurrentMediaTime()

        static func watch() {
            guard ProcessInfo.processInfo.environment["SANTIAGO_SCENE"]?.hasPrefix("map-meter") == true, spent.isEmpty,
                  let device = MTLCreateSystemDefaultDevice() else { return }
            _ = began
            wrap(object_getClass(device), "newLibraryWithSource:options:error:", "library")
            wrap(object_getClass(device), "newRenderPipelineStateWithDescriptor:error:", "pipeline")
        }

        private typealias Raw = UnsafeMutableRawPointer
        private static func wrap(_ type: AnyClass?, _ name: String, _ what: String) {
            let selector = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(type, selector) else { return }
            let was = method_getImplementation(method)
            // (one argument more or less does no harm: both are passed on as they came)
            let call = unsafeBitCast(was, to: (@convention(c) (Raw, Selector, Raw?, Raw?, Raw?) -> Raw?).self)
            let block: @convention(block) (Raw, Raw?, Raw?, Raw?) -> Raw? = { me, a, b, c in
                let start = CACurrentMediaTime(), made = call(me, selector, a, b, c)
                if Thread.isMainThread { MainActor.assumeIsolated { spent.append((
                    what,
                    (CACurrentMediaTime() - start) * 1000,
                    start - began
                )) } }
                return made
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }

        static var report: String {
            ["library", "pipeline"].map { w in
                let all = spent.filter { $0.what == w }, worst = all.max { $0.ms < $1.ms }
                return String(
                    format: "%d %@: %.0f ms in all, longest %.0f at %.1f s",
                    all.count,
                    w,
                    all.reduce(0) { $0 + $1.ms },
                    worst?.ms ?? 0,
                    worst?.at ?? 0
                )
            }.joined(separator: "\n") + String(
                format: "\nafter the first 6 s: %.0f ms",
                spent.filter { $0.at > 6 }.reduce(0) { $0 + $1.ms }
            )
        }
    }
#endif
