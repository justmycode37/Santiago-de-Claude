#if DEBUG && canImport(KanteEngine) && (targetEnvironment(simulator) || BERN_BENCH)
    import Foundation
    import KanteEngine
    import SceneKit
    import UIKit

    /// #785. One immutable pair of station scripts travels with the benchmark library.
    /// No cache, network or alternate path through StationSceneController.
    nonisolated enum BernBenchmark {
        enum Failure: Error { case fixture, bridge, buffer, rendering, mismatch }

        private static func fixture(_ solid: Bool) throws -> Data {
            var count = 0
            guard let bytes = kante_bern_fixture(solid, &count), count > 0 else { throw Failure.fixture }
            return Data(bytes: bytes, count: count)
        }

        private static func pack(_ plan: StationPlan, _ look: StationLook) -> [Double] {
            var input = [plan.centre.x, plan.centre.y, plan.stretch]
            input.reserveCapacity(6600)
            for colour in [look.top, look.deep, look.room, look.outline] {
                for i in 0 ..< 4 { input.append(Double(colour[i])) }
            }
            input.append(Double(plan.levels.count))
            for l in plan.levels { input.append(l.id) }
            let s = plan.solid
            input.append(Double(s.slabs.count + s.rooms.count))
            func ring(_ r: [Station3D.XY]) {
                input.append(Double(r.count))
                for p in r { input.append(p.x); input.append(p.y) }
            }
            for slab in s.slabs {
                input += [0, slab.level, slab.z, 0, Double(slab.rings.count)]
                for r in slab.rings { ring(r) }
            }
            for room in s.rooms {
                input += [1, room.level, room.z, room.height, 1]
                ring(room.ring)
            }
            return input
        }

        // Only trivial numeric types. SIMD3<Float> occupies four floats in both layouts.
        private static func copy(_ view: KanteBernMesh) throws -> MeshData {
            func array<T>(_ source: UnsafeRawPointer?, _ count: Int) throws -> [T] {
                guard let source, (1 ... 100000).contains(count) else { throw Failure.buffer }
                return Array<T>(unsafeUninitializedCapacity: count) { buffer, initialized in
                    UnsafeMutableRawPointer(buffer.baseAddress!).copyMemory(
                        from: source, byteCount: count * MemoryLayout<T>.stride
                    )
                    initialized = count
                }
            }
            var m = MeshData()
            m.positions = try array(view.positions, view.vertices)
            m.normals = try array(view.normals, view.vertices)
            m.colours = try array(view.colours, view.vertices)
            m.uv = try array(view.uv, view.vertices)
            m.extra = try array(view.extra, view.vertices)
            m.indices = try array(view.elements, view.indices)
            return m
        }

        private static func rust(_ plan: StationPlan, _ look: StationLook) throws -> StationWorld {
            let input = pack(plan, look)
            var body = KanteBernMesh(), lines = KanteBernMesh()
            guard let owner = input.withUnsafeBufferPointer({ p in
                kante_bern_build(p.baseAddress, p.count, &body, &lines)
            }) else { throw Failure.bridge }
            defer { kante_bern_free(owner) }
            var world = StationWorld()
            world.body = try copy(body)
            world.lines = try copy(lines)
            return world
        }

        private static func nodes(_ w: StationWorld, _ look: StationLook) throws -> [SCNNode] {
            try [false, true].map { lines in
                let m = StationMaterials.make(lines ? .line : .body, look: look, eyeHeight: false, cutaway: false)
                guard let g = StationMaterials.geometry(lines ? w.lines : w.body, m, lines: lines)
                else { throw Failure.buffer }
                let node = SCNNode(geometry: g)
                node.renderingOrder = lines ? 1 : 0
                return node
            }
        }

        private static func compare(_ a: MeshData, _ b: MeshData, _ label: String) -> Bool {
            func error<V: SIMD>(_ xs: [V], _ ys: [V]) -> Float where V.Scalar == Float {
                guard xs.count == ys.count else { return .infinity }
                var worst: Float = 0
                for i in xs.indices {
                    for k in 0 ..< V.scalarCount {
                        let delta = abs(xs[i][k] - ys[i][k])
                        guard delta.isFinite else { return .infinity }
                        worst = max(worst, delta)
                    }
                }
                return worst
            }
            let indices = a.indices == b.indices
            let position = error(a.positions, b.positions), normal = error(a.normals, b.normals)
            let colour = error(a.colours, b.colours), extra = error(a.extra, b.extra), uv = error(a.uv, b.uv)
            func bytes(_ m: MeshData) -> Int {
                m.positions.count * 64 + m.indices.count * 4
            }
            print("BERN785 \(label) Swift/Rust vertices \(a.positions.count)/\(b.positions.count) " +
                "indices \(a.indices.count)/\(b.indices.count) bytes \(bytes(a))/\(bytes(b)) " +
                "sameIndices \(indices) maxPosition \(position) normal \(normal) colour \(colour) extra \(extra) uv \(uv)")
            return indices && position <= 1e-5 && normal <= 1e-6 && colour <= 1e-6 && extra <= 1e-5 && uv == 0
        }

        @MainActor
        private static func pixels(_ w: StationWorld, _ look: StationLook, lower: Bool) throws -> [UInt32] {
            let scene = SCNScene(), camera = SCNNode(), lens = SCNCamera()
            lens.fieldOfView = 38
            lens.zNear = 1
            lens.zFar = 6000
            camera.camera = lens
            camera.position = lower ? SCNVector3(171, 610, -19) : SCNVector3(590, 740, 1022)
            if lower {
                camera.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
            } else { camera.look(at: SCNVector3(-22, 12, -2)) }
            scene.rootNode.addChildNode(camera)
            scene.background.contents = StationPictures.colour(look.sky)
            for node in try nodes(w, look) { scene.rootNode.addChildNode(node) }
            let renderer = SCNRenderer(device: nil, options: nil)
            renderer.scene = scene
            renderer.pointOfView = camera
            let size = CGSize(width: 1024, height: 768)
            let image = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .none)
            guard let cg = image.cgImage, cg.width == 1024, cg.height == 768 else { throw Failure.rendering }
            var result = [UInt32](repeating: 0, count: 1024 * 768)
            try result.withUnsafeMutableBytes { raw in
                guard let context = CGContext(
                    data: raw.baseAddress, width: 1024, height: 768, bitsPerComponent: 8, bytesPerRow: 4096,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { throw Failure.rendering }
                context.draw(cg, in: CGRect(origin: .zero, size: size))
            }
            return result
        }

        @MainActor
        private static func fidelity(_ plan: StationPlan, _ look: StationLook, lower: Bool) throws -> Bool {
            let a = StationWorld.make(plan, look: look), b = try rust(plan, look)
            let label = lower ? "lower" : "overview"
            let body = compare(a.body, b.body, label + " body")
            let lines = compare(a.lines, b.lines, label + " lines")
            let x = try pixels(a, look, lower: lower), y = try pixels(b, look, lower: lower)
            let different = x.indices.count { x[$0] != y[$0] }
            let foreground = x.count { $0 != x[0] }
            print("BERN785 \(label) foreground \(foreground) differingPixels \(different)")
            return body && lines && different == 0 && foreground > 10000
        }

        private static func memory() -> String {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            guard status == KERN_SUCCESS else { return "–" }
            return "\(info.phys_footprint)/\(info.ledger_phys_footprint_peak)"
        }

        /// Same decoded plan, through construction of drawable SceneKit nodes for both paths.
        /// Keep first requests separate. Repeating a loop cannot make an app launch cold.
        @concurrent private static func measure(_ plan: StationPlan, _ look: StationLook,
                                                rustFirst: Bool) async throws
        {
            func sample(_ native: Bool) throws -> Double {
                try autoreleasepool {
                    // The worker has no run loop to flush SceneKit's implicit transaction.
                    // Release the previous build before measuring the next one.
                    defer { SCNTransaction.flush() }
                    let start = ContinuousClock.now
                    let world = native ? try rust(plan, look) : StationWorld.make(plan, look: look)
                    let built = try nodes(world, look)
                    return withExtendedLifetime((built, world)) { (ContinuousClock.now - start) / .milliseconds(1) }
                }
            }
            var swift: [Double] = [], rustTimes: [Double] = []
            print("BERN785 before footprint/peak \(memory())")
            for i in 0 ... 110 {
                try Task.checkCancellation()
                let first = i.isMultiple(of: 2) == rustFirst
                for native in [first, !first] {
                    let ms = try sample(native)
                    if i == 0 {
                        let name = native ? "Rust" : "Swift"
                        print("BERN785 first \(name) \(ms) ms footprint/peak \(memory())")
                    } else if i > 10 {
                        if native { rustTimes.append(ms) } else { swift.append(ms) }
                    }
                }
            }
            func stats(_ values: [Double]) -> (median: Double, p95: Double) {
                let t = values.sorted()
                return ((t[49] + t[50]) / 2, t[94])
            }
            let a = stats(swift), b = stats(rustTimes)
            let pass = b.median <= a.median && b.p95 <= a.p95
            print("BERN785 warm n=100 ms Swift \(a) Rust \(b) noRegression \(pass) footprint/peak \(memory())")
        }

        @MainActor static func run(rustFirst: Bool) async throws {
            let model = try StationScriptPayload.decode(Station3D.Model.self, from: fixture(false))
            let source = try StationScriptPayload.decode(Station3D.Solid.self, from: fixture(true))
            let holes = source.slabs.reduce(0) { $0 + $1.rings.count - 1 }
            guard model.key == "bern", source.key == "bern", source.slabs.count == 62, holes == 86,
                  source.rooms.count == 60, source.levels.count == 8 else { throw Failure.fixture }
            var solid = Station3D.Solid(key: source.key, name: source.name, levels: source.levels)
            solid.slabs = source.slabs
            solid.rooms = source.rooms
            let plan = StationPlan(model: model, solid: solid, route: nil), look = StationLook(dark: false)
            #if targetEnvironment(simulator)
                print("BERN785 simulator")
            #else
                print("BERN785 phone \(UIDevice.current.systemVersion)")
            #endif
            try await measure(plan, look, rustFirst: rustFirst)
            let input = pack(plan, look)
            print("BERN785 \(model.built) 62 slabs 86 holes 60 rooms input \(input.count * 8) bytes")
            guard input.count == 6593 else { throw Failure.fixture }
            let overview = try fidelity(plan, look, lower: false)
            solid.slabs = source.slabs.filter { $0.level == -1 }
            solid.rooms = []
            let lower = try fidelity(StationPlan(model: model, solid: solid, route: nil), look, lower: true)
            guard overview && lower else { throw Failure.mismatch }
            print("BERN785 fidelity passed")
        }
    }
#endif
