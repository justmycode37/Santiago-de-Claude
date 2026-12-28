// LOGIC_TEST, and in the simulator (there it is not quite the same code)
import CoreLocation
import Foundation
import Metal
import Testing
@testable import Santiago

/// Verifies precompiled `.metallib` pack hashing, lookup, runtime text fallback, function parity, release-check audit,
/// and first-picture-first renderer build scheduling.
@MainActor @Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip"))
struct WorldShaderPackTests {
    /// Hash must depend on common text, part source, compile options, and language version.
    @Test func hashDependsOnCommonSourceOptionsAndLanguageVersion() {
        let baseOptions = WorldShaderPack.compileOptions()
        let base = WorldShaderPack.hash(common: WorldShaders.common, source: LineShader.source, options: baseOptions)
        #expect(base.count == 64 && base == base.lowercased())
        #expect(base == WorldShaderPack.hash(
            common: WorldShaders.common,
            source: LineShader.source,
            options: WorldShaderPack.compileOptions()
        ))

        let diffCommon = WorldShaderPack.hash(
            common: WorldShaders.common + "\n// c",
            source: LineShader.source,
            options: baseOptions
        )
        let diffSource = WorldShaderPack.hash(
            common: WorldShaders.common,
            source: LineShader.source + "\n// s",
            options: baseOptions
        )
        #expect(diffCommon != base && diffSource != base && diffCommon != diffSource)

        let safeMath = WorldShaderPack.compileOptions()
        safeMath.mathMode = .safe
        #expect(WorldShaderPack.hash(common: WorldShaders.common, source: LineShader.source, options: safeMath) != base)

        let preciseFP = WorldShaderPack.compileOptions()
        preciseFP.mathFloatingPointFunctions = .precise
        #expect(WorldShaderPack
            .hash(common: WorldShaders.common, source: LineShader.source, options: preciseFP) != base)

        let sizeOpt = WorldShaderPack.compileOptions()
        sizeOpt.optimizationLevel = .size
        #expect(WorldShaderPack.hash(common: WorldShaders.common, source: LineShader.source, options: sizeOpt) != base)

        let invariant = WorldShaderPack.compileOptions()
        invariant.preserveInvariance = true
        #expect(WorldShaderPack
            .hash(common: WorldShaders.common, source: LineShader.source, options: invariant) != base)

        let olderLang = WorldShaderPack.compileOptions()
        olderLang.languageVersion = .version3_1
        #expect(WorldShaderPack
            .hash(common: WorldShaders.common, source: LineShader.source, options: olderLang) != base)

        let withMacro = WorldShaderPack.compileOptions()
        withMacro.preprocessorMacros = ["TEST_FLAG": NSNumber(value: 1)]
        #expect(WorldShaderPack
            .hash(common: WorldShaders.common, source: LineShader.source, options: withMacro) != base)

        #expect(WorldShaderPack.hash(
            common: WorldShaders.common,
            source: LineShader.source,
            options: baseOptions,
            minimumIOS: "27.0"
        ) != base)
    }

    /// A ready-made library is taken when its hash is in the pack.
    @Test func knownHashTakesPrecompiledLibrary() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())

        #if os(iOS)
            let present = WorldShaderPack.catalog.filter { entry in
                let full = (entry.includesCommon ? WorldShaders.common : "") + entry.source
                return WorldShaderPack.url(for: WorldShaderPack.hash(fullSource: full), from: .bundle(.main)) != nil
            }
            try #require(
                !present.isEmpty,
                "expected bundled .metallib files in app bundle for \(WorldShaderPack.platform)"
            )

            let gpu = try #require(WorldGPU(device))
            for entry in present {
                _ = try await gpu.library(entry.source)
            }
            #expect(gpu.loaded.precompiled == present.count && gpu.loaded.compiled == 0)
        #else
            let dir = FileManager.default.temporaryDirectory.appending(path: "shader-hit-\(UUID())")
            defer { try? FileManager.default.removeItem(at: dir) }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            let source = LineShader.source
            let key = WorldShaderPack.hash(common: WorldShaders.common, source: source)
            let plainURL = dir.appending(path: "\(key).metallib")
            try Data("MTLB".utf8).write(to: plainURL)
            #expect(
                WorldShaderPack.url(for: key, from: .directory(dir, platform: "macosx")) == nil,
                "platform-unqualified .metallib must be ignored"
            )
            let stubURL = dir.appending(path: WorldShaderPack.fileName(hash: key, platform: "macosx"))
            try Data("MTLB".utf8).write(to: stubURL)

            let compiled = try await device.makeLibrary(
                source: WorldShaders.common + source,
                options: WorldShaderPack.compileOptions()
            )
            let hit = try await WorldShaderPack.load(
                device: device,
                common: WorldShaders.common,
                source: source,
                from: .directory(dir, platform: "macosx")
            ) { url in
                #expect(url == stubURL)
                return compiled
            }
            #expect(hit.isPrecompiled)
        #endif
    }

    /// An unknown hash falls back to compiling the shader text.
    @Test func unknownHashFallsBackToSourceText() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let gpu = try #require(WorldGPU(device))
        let altered = LineShader.source + "\n// unknown-hash-\(UUID().uuidString)"
        let lib = try await gpu.library(altered)
        #expect(gpu.loaded.precompiled == 0 && gpu.loaded.compiled == 1)
        #expect(Set(lib.functionNames) == Set(["lineVertex", "lineFragment"]))
    }

    /// A precompiled library and text-compiled library expose the exact same function names.
    @Test func precompiledAndCompiledLibrariesHaveSameFunctionNames() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())

        #if os(iOS)
            let present = WorldShaderPack.catalog.filter { entry in
                let full = (entry.includesCommon ? WorldShaders.common : "") + entry.source
                return WorldShaderPack.url(for: WorldShaderPack.hash(fullSource: full), from: .bundle(.main)) != nil
            }
            try #require(
                !present.isEmpty,
                "expected bundled .metallib files in app bundle for \(WorldShaderPack.platform)"
            )

            let gpuPack = try #require(WorldGPU(device))
            let gpuText = try #require(WorldGPU(device))
            gpuText.shaderPack = .none

            for entry in present {
                let precompiled = try await gpuPack.library(entry.source)
                let compiled = try await gpuText.library(entry.source)
                #expect(!precompiled.functionNames.isEmpty, "\(entry.name) has no functions")
                #expect(
                    Set(precompiled.functionNames) == Set(compiled.functionNames),
                    "\(entry.name) function mismatch"
                )
            }
            #expect(gpuPack.loaded.precompiled == present.count && gpuText.loaded.compiled == present.count)
        #else
            let gpuText = try #require(WorldGPU(device))
            gpuText.shaderPack = .none
            let compiled = try await gpuText.library(LineShader.source)
            let dir = FileManager.default.temporaryDirectory.appending(path: "shader-fn-\(UUID())")
            defer { try? FileManager.default.removeItem(at: dir) }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let key = WorldShaderPack.hash(common: WorldShaders.common, source: LineShader.source)
            try Data("MTLB".utf8).write(to: dir.appending(path: WorldShaderPack.fileName(
                hash: key,
                platform: "macosx"
            )))

            let fromPack = try await WorldShaderPack.load(
                device: device,
                common: WorldShaders.common,
                source: LineShader.source,
                from: .directory(dir, platform: "macosx")
            ) { _ in compiled }
            #expect(fromPack.isPrecompiled)
            #expect(Set(fromPack.library.functionNames) == Set(compiled.functionNames))
        #endif
    }

    /// Release-check audit reports missing, corrupt, and stale `.metallib` files accurately.
    @Test func auditDetectsMissingCorruptAndStaleFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "shader-audit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let expected = [
            (name: "a", hash: String(repeating: "a", count: 64)),
            (name: "b", hash: String(repeating: "b", count: 64))
        ]

        for sdk in ["iphoneos", "iphonesimulator"] {
            let sub = dir.appending(path: sdk)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            for item in expected {
                try Data("MTLBxxxx".utf8).write(to: sub.appending(path: WorldShaderPack.fileName(
                    hash: item.hash,
                    platform: sdk
                )))
            }
        }
        #expect(WorldShaderPack.audit(in: dir, expected: expected).isClean)

        // Remove one -> missing
        let bPath = dir.appending(path: "iphoneos").appending(path: WorldShaderPack.fileName(
            hash: expected[1].hash,
            platform: "iphoneos"
        ))
        try FileManager.default.removeItem(at: bPath)
        #expect(WorldShaderPack.audit(in: dir, expected: expected).missing == ["iphoneos/b"])

        // Corrupt magic -> corrupt
        try Data("NOPE".utf8).write(to: bPath)
        #expect(WorldShaderPack.audit(in: dir, expected: expected).corrupt == ["iphoneos/b"])
        try Data("MTLBxxxx".utf8).write(to: bPath)

        // Add an extra file no source references -> stale
        let staleFile = String(repeating: "f", count: 64) + ".iphonesimulator.metallib"
        try Data("MTLBxxxx".utf8).write(to: dir.appending(path: "iphonesimulator").appending(path: staleFile))
        #expect(WorldShaderPack.audit(in: dir, expected: expected).stale == ["iphonesimulator/\(staleFile)"])
    }

    /// Every library `WorldRenderer` asks for across all app parts is listed in `WorldShaderPack.catalog`.
    @Test func catalogCoversEveryWorldRendererLibrary() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let folder = FileManager.default.temporaryDirectory.appending(path: "catalog-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let r = try #require(WorldRenderer(device: device, feed: TileFeed(folder: folder)))
        r.fades = false
        var requested: Set<String> = []
        r.gpu.onLibrary = { requested.insert(WorldShaderPack.hash(common: WorldShaders.common, source: $0)) }
        WorldParts.add(to: r)
        r.add(LinePart())
        r.add(TrafficPart())
        r.add(NamePart())
        for _ in 0 ..< 4000 where !r.isBuilt { try? await Task.sleep(for: .milliseconds(5)) }
        try #require(r.isBuilt && r.troubles.isEmpty, "troubles: \(r.troubles)")
        let catalogHashes = Set(WorldShaderPack.expectedHashes.map(\.hash))
        let missingFromCatalog = requested.subtracting(catalogHashes)
        #expect(missingFromCatalog.isEmpty, "WorldRenderer requested shader(s) missing from WorldShaderPack.catalog")
    }

    /// Release gate: enabled explicitly via `SANTIAGO_CHECK_SHADER_PACK=1` before TestFlight builds so ordinary PRs
    /// that edit a shader do not go red while the pack is regenerated.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SANTIAGO_CHECK_SHADER_PACK"] == "1"))
    func releasePackHasAllCurrentShadersAndNoStaleFiles() throws {
        let dir: URL
        if let res = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"] {
            dir = URL(filePath: res).deletingLastPathComponent().appending(path: "Shaders")
        } else {
            dir = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "Santiago/Resources/Shaders")
        }
        let audit = WorldShaderPack.audit(in: dir, expected: WorldShaderPack.expectedHashes)
        #expect(audit.missing.isEmpty, "missing: \(audit.missing)")
        #expect(audit.corrupt.isEmpty, "corrupt: \(audit.corrupt)")
        #expect(audit.stale.isEmpty, "stale: \(audit.stale)")
    }

    /// First-picture parts (`isFirst`) finish before deferred parts start, deferred parts enter together in one go
    /// (preserving draw rank order), and `awaitsDecks` stays true until deferred bridges finish so ground pages never cut gaps ahead of them.
    @Test func firstPicturePartsBuildAheadOfDeferredPartsAndKeepOrder() async throws {
        final class Tracked: WorldPart {
            let name: String, isFirst: Bool
            var started = false, finished = false
            var release: CheckedContinuation<Void, Never>?
            init(_ name: String, isFirst: Bool) {
                (self.name, self.isFirst) = (name, isFirst)
            }
            func build(_ gpu: WorldGPU) async throws {
                started = true
                await withCheckedContinuation { release = $0 }
                finished = true
            }
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ e: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
        }
        final class TrackedDecks: WorldPart, WorldDecks {
            let name: String
            var started = false, finished = false
            var release: CheckedContinuation<Void, Never>?
            init(_ name: String) {
                self.name = name
            }
            func build(_ gpu: WorldGPU) async throws {
                started = true
                await withCheckedContinuation { release = $0 }
                finished = true
            }
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ e: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
            func deck(at p: CLLocationCoordinate2D, toward: SIMD2<Double>,
                      on way: WorldWay) -> (height: Double, before: Float)?
            {
                nil
            }
        }

        let device = try #require(MTLCreateSystemDefaultDevice())
        let r = try #require(WorldRenderer(
            device: device,
            feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "first-\(UUID())"))
        ))
        r.fades = false
        let land = Tracked("land", isFirst: true)
        let decks = TrackedDecks("bridges")
        let houses = Tracked("houses", isFirst: true)
        let deferredAfter = Tracked("names", isFirst: false)
        r.add(land)
        r.add(decks)
        r.add(houses)
        r.add(deferredAfter)

        for _ in 0 ..< 2000
            where !(land.release != nil && houses.release != nil) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(land.started && houses.started)
        #expect(!decks.started && !deferredAfter.started, "deferred parts must not compete with first-picture parts")
        #expect(r.context.awaitsDecks && r.context.decks == nil)
        #expect(!r.isFirstBuilt && !r.isBuilt)

        land.release?.resume()
        houses.release?.resume()
        for _ in 0 ..< 2000 where !(r.isFirstBuilt && decks.release != nil && deferredAfter.release != nil) {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(r.isFirstBuilt && !r.isBuilt)
        #expect(decks.started && deferredAfter.started)
        #expect(r.context.awaitsDecks && r.context.decks == nil)
        #expect(r.parts.count == 2)

        // Releasing one deferred part must not pop it into `parts` ahead of the rest.
        deferredAfter.release?.resume()
        for _ in 0 ..< 2000 where !deferredAfter.finished { try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(10))
        #expect(r.parts.count == 2 && !r.isBuilt && r.context.awaitsDecks)

        decks.release?.resume()
        for _ in 0 ..< 2000 where !r.isBuilt { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!r.context.awaitsDecks && r.context.decks === decks)
        let names = r.parts.compactMap { ($0 as? Tracked)?.name ?? ($0 as? TrackedDecks)?.name }
        #expect(names == ["land", "bridges", "houses", "names"])
    }

    /// When a first-picture part is ready while a deferred part from the same batch is still building, the 3D world comes in
    /// immediately (`blend == 1`), but the flat map's names and underlay stay until all parts finish (`isBuilt`) and only then change over.
    @Test func firstPictureShowsWorldWhileFlatMapNamesAndUnderlayWaitForDeferredParts() async throws {
        final class FirstGround: WorldPart, WorldGround {
            var isFirst: Bool { true }
            let isThere = true
            let version = 1
            var heights: WorldHeights { WorldHeights { _ in 500 } }
            func height(at p: CLLocationCoordinate2D) -> Double? {
                500
            }
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ e: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
            func bind(_ encoder: any MTLRenderCommandEncoder) {}
        }
        final class LateDeferred: WorldPart {
            var release: CheckedContinuation<Void, Never>?
            func build(_ gpu: WorldGPU) async throws {
                await withCheckedContinuation { release = $0 }
            }
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ e: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
        }

        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let r = try #require(WorldRenderer(
            device: device,
            feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "first-hold-\(UUID())"))
        ))
        r.fades = false
        r.keepsUp = false
        var covered = false, ourNames = false
        r.covering = { covered = $0 }
        r.naming = { ourNames = $0 }

        let late = LateDeferred()
        r.add(FirstGround())
        r.add(late)

        for _ in 0 ..< 2000
            where !(r.isFirstBuilt && late.release != nil) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(r.isFirstBuilt && !r.isBuilt)

        let camera = MapCamera(
            middle: CLLocationCoordinate2D(latitude: 46.948, longitude: 7.447),
            zoom: 15,
            pitch: 50,
            bearing: 0,
            size: CGSize(width: 400, height: 800)
        )
        func step() async throws {
            for _ in 0 ..< 3 {
                let cmd = try #require(queue.makeCommandBuffer())
                r.prepare(camera, cmd, pixels: SIMD2(400, 800))
                cmd.commit()
            }
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }

        try await step()
        #expect(r.blend == 1, "first-picture part lets the 3D world come in")
        #expect(!ourNames && !covered, "flat map names and underlay must stay while deferred parts are still building")

        late.release?.resume()
        for _ in 0 ..< 2000 where !r.isBuilt { try await Task.sleep(for: .milliseconds(2)) }
        try await step()
        #expect(r.isBuilt && r.blend == 1)
        #expect(ourNames && covered, "once all parts are built, our names and covering change over")
    }

    /// MUST #1: a part whose `isFirst` flips after its initial read (both true->false and false->true, e.g. `LinePart`
    /// when journey lines arrive or clear between `add`, split, and `build`) must not wedge `firstBuilding` or block the world.
    @Test func flippingIsFirstStillBuildsWorld() async throws {
        final class Flipping: WorldPart {
            let name: String
            private let initial: Bool
            private(set) var reads = 0
            var isFirst: Bool {
                reads += 1
                return reads == 1 ? initial : !initial
            }
            init(_ name: String, isFirst: Bool) {
                (self.name, self.initial) = (name, isFirst)
            }
            func build(_ gpu: WorldGPU) async throws {
                try await Task.sleep(for: .milliseconds(5))
            }
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ e: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
        }

        let device = try #require(MTLCreateSystemDefaultDevice())
        let r = try #require(WorldRenderer(
            device: device,
            feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "flip-\(UUID())"))
        ))
        r.fades = false
        let flipsOff = Flipping("linesOff", isFirst: true)
        let flipsOn = Flipping("linesOn", isFirst: false)
        r.add(flipsOff)
        r.add(flipsOn)

        for _ in 0 ..< 500 where !r.isBuilt { try await Task.sleep(for: .milliseconds(5)) }
        #expect(r.isFirstBuilt && r.isBuilt, "flipping isFirst must not wedge firstBuilding")
        #expect(flipsOff.reads == 1 && flipsOn.reads == 1, "isFirst must be read once per part")
        #expect(r.parts.compactMap { ($0 as? Flipping)?.name } == ["linesOff", "linesOn"])
    }

    /// MUST #2a: damaged bytes or an empty opened library under the matching hash fall back to compiling source text.
    @Test func damagedOrEmptyPackLibraryFallsBackToSourceText() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let dir = FileManager.default.temporaryDirectory.appending(path: "shader-damaged-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let source = LineShader.source
        let key = WorldShaderPack.hash(common: WorldShaders.common, source: source)
        let path = dir.appending(path: WorldShaderPack.fileName(hash: key))
        try Data("MTLB-damaged-garbage-bytes".utf8).write(to: path)

        // Damaged bytes on disk -> falls back to compiling text.
        let gpuDamaged = try #require(WorldGPU(device))
        gpuDamaged.shaderPack = .directory(dir)
        let libFromText = try await gpuDamaged.library(source)
        #expect(gpuDamaged.loaded.precompiled == 0 && gpuDamaged.loaded.compiled == 1)
        #expect(Set(libFromText.functionNames) == Set(["lineVertex", "lineFragment"]))

        // Opened library with empty functionNames -> rejected and falls back to compiling text.
        let emptyLib = try await device.makeLibrary(source: "", options: nil)
        try #require(emptyLib.functionNames.isEmpty)
        let hit = try await WorldShaderPack.load(
            device: device,
            common: WorldShaders.common,
            source: source,
            from: .directory(dir)
        ) { _ in emptyLib }
        #expect(!hit.isPrecompiled, "empty library from pack must be rejected in favor of text fallback")
        #expect(Set(hit.library.functionNames) == Set(["lineVertex", "lineFragment"]))
    }

    /// MUST #2b: an opened pack library that lacks the requested shader function triggers one text-compilation retry in `WorldGPU.pipeline`.
    @Test func packLibraryMissingFunctionFallsBackToSourceText() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let dir = FileManager.default.temporaryDirectory.appending(path: "shader-missing-fn-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let source = LineShader.source
        let key = WorldShaderPack.hash(common: WorldShaders.common, source: source)
        try Data("MTLBxxxx".utf8).write(to: dir.appending(path: WorldShaderPack.fileName(hash: key)))

        // Valid non-empty library for a DIFFERENT shader (lacks lineVertex / lineFragment).
        let wrongLib = try await device.makeLibrary(
            source: WorldShaders.common + NameShader.source,
            options: WorldShaderPack.compileOptions()
        )
        try #require(!wrongLib.functionNames.isEmpty && wrongLib.makeFunction(name: "lineVertex") == nil)

        let gpu = try #require(WorldGPU(device))
        gpu.shaderPack = .directory(dir)
        gpu.openShaderPack = { _ in wrongLib }

        let lib = try await gpu.library(source)
        #expect(gpu.loaded.precompiled == 1 && gpu.loaded.compiled == 0)
        let pso = try await gpu.pipeline(lib, "lineVertex", "lineFragment", blend: .over)
        #expect(pso.label == "lineFragment")
        #expect(gpu.loaded.compiled == 1)
    }

    /// SHOULD #6: when a deferred `WorldDecks` part fails to build while a first-picture part is present,
    /// `awaitsDecks` is still cleared and the remaining healthy parts finish and enter `parts`.
    @Test func failingDeferredDecksClearsAwaitsDecksAndBuildsRest() async throws {
        final class Good: WorldPart {
            let name: String, isFirst: Bool
            init(_ name: String, isFirst: Bool) {
                (self.name, self.isFirst) = (name, isFirst)
            }
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ e: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
        }
        final class BrokenDecks: WorldPart, WorldDecks {
            func build(_ gpu: WorldGPU) async throws {
                throw CocoaError(.featureUnsupported)
            }
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool {
                false
            }
            func encode(
                _ pass: WorldPass,
                _ e: any MTLRenderCommandEncoder,
                _ frame: WorldFrame,
                _ world: WorldContext
            ) {}
            func deck(at p: CLLocationCoordinate2D, toward: SIMD2<Double>,
                      on way: WorldWay) -> (height: Double, before: Float)?
            {
                nil
            }
        }

        let device = try #require(MTLCreateSystemDefaultDevice())
        let r = try #require(WorldRenderer(
            device: device,
            feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "broken-decks-\(UUID())"))
        ))
        r.fades = false
        r.add(Good("land", isFirst: true))
        r.add(BrokenDecks())
        r.add(Good("names", isFirst: false))
        #expect(r.context.awaitsDecks && r.context.decks == nil)

        for _ in 0 ..< 2000 where !r.isBuilt { try await Task.sleep(for: .milliseconds(2)) }
        #expect(r.isFirstBuilt && r.isBuilt)
        #expect(!r.context.awaitsDecks && r.context.decks == nil)
        #expect(r.troubles.count == 1)
        #expect(r.parts.compactMap { ($0 as? Good)?.name } == ["land", "names"])
    }
}
