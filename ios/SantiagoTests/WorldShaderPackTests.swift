// LOGIC_TEST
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
        #expect(base == WorldShaderPack.hash(common: WorldShaders.common, source: LineShader.source, options: WorldShaderPack.compileOptions()))

        let diffCommon = WorldShaderPack.hash(common: WorldShaders.common + "\n// c", source: LineShader.source, options: baseOptions)
        let diffSource = WorldShaderPack.hash(common: WorldShaders.common, source: LineShader.source + "\n// s", options: baseOptions)
        #expect(diffCommon != base && diffSource != base && diffCommon != diffSource)

        let safeMath = WorldShaderPack.compileOptions()
        safeMath.mathMode = .safe
        #expect(WorldShaderPack.hash(common: WorldShaders.common, source: LineShader.source, options: safeMath) != base)

        let preciseFP = WorldShaderPack.compileOptions()
        preciseFP.mathFloatingPointFunctions = .precise
        #expect(WorldShaderPack.hash(common: WorldShaders.common, source: LineShader.source, options: preciseFP) != base)

        let sizeOpt = WorldShaderPack.compileOptions()
        sizeOpt.optimizationLevel = .size
        #expect(WorldShaderPack.hash(common: WorldShaders.common, source: LineShader.source, options: sizeOpt) != base)

        let invariant = WorldShaderPack.compileOptions()
        invariant.preserveInvariance = true
        #expect(WorldShaderPack.hash(common: WorldShaders.common, source: LineShader.source, options: invariant) != base)

        let olderLang = WorldShaderPack.compileOptions()
        olderLang.languageVersion = .version3_1
        #expect(WorldShaderPack.hash(common: WorldShaders.common, source: LineShader.source, options: olderLang) != base)

        let withMacro = WorldShaderPack.compileOptions()
        withMacro.preprocessorMacros = ["TEST_FLAG": 1]
        #expect(WorldShaderPack.hash(common: WorldShaders.common, source: LineShader.source, options: withMacro) != base)
    }

    /// A known hash takes the ready-made library and exposes the exact same function names as compiling the text;
    /// an unknown hash falls back to compiling the text.
    @Test func knownHashUsesPrecompiledUnknownFallsBackAndMatchesFunctions() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())

        #if os(iOS)
        // Inside the iOS / Simulator app bundle, test the real bundled `.metallib` files via `device.makeLibrary(URL:)`.
        let present = WorldShaderPack.catalog.filter { entry in
            let full = (entry.includesCommon ? WorldShaders.common : "") + entry.source
            let key = WorldShaderPack.hash(fullSource: full)
            return WorldShaderPack.url(for: key, from: .bundle(.main)) != nil
        }
        try #require(!present.isEmpty, "expected bundled .metallib files in app bundle for \(WorldShaderPack.platform)")

        let gpuPack = try #require(WorldGPU(device))
        let gpuText = try #require(WorldGPU(device))
        gpuText.shaderPack = .none

        for entry in present {
            let precompiled = try await gpuPack.library(entry.source)
            let compiled = try await gpuText.library(entry.source)
            #expect(!precompiled.functionNames.isEmpty, "\(entry.name) has no functions")
            #expect(Set(precompiled.functionNames) == Set(compiled.functionNames), "\(entry.name) function mismatch")
        }
        #expect(gpuPack.loaded.precompiled == present.count && gpuPack.loaded.compiled == 0)
        #expect(gpuText.loaded.precompiled == 0 && gpuText.loaded.compiled == present.count)

        // Unknown hash must fall back to compiling from text and still produce the same functions.
        let gpuFallback = try #require(WorldGPU(device))
        let altered = LineShader.source + "\n// unknown-hash-\(UUID().uuidString)"
        let fallbackLib = try await gpuFallback.library(altered)
        let refLib = try await gpuText.library(LineShader.source)
        #expect(gpuFallback.loaded.precompiled == 0 && gpuFallback.loaded.compiled == 1)
        #expect(Set(fallbackLib.functionNames) == Set(refLib.functionNames))
        #else
        // On macOS (`test-logic.sh`), verify `WorldShaderPack.load` takes the precompiled file URL for a known hash,
        // falls back to source compilation for an unknown hash, and produces identical function names.
        let dir = FileManager.default.temporaryDirectory.appending(path: "shader-pack-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let source = LineShader.source
        let key = WorldShaderPack.hash(common: WorldShaders.common, source: source)
        let stubURL = dir.appending(path: WorldShaderPack.fileName(hash: key, platform: "macosx"))
        try Data("MTLB".utf8).write(to: stubURL)

        let compiled = try await device.makeLibrary(source: WorldShaders.common + source, options: WorldShaderPack.compileOptions())
        let hit = try await WorldShaderPack.load(device: device, common: WorldShaders.common, source: source, from: .directory(dir, platform: "macosx")) { url in
            #expect(url == stubURL)
            return compiled
        }
        #expect(hit.isPrecompiled)
        #expect(Set(hit.library.functionNames) == Set(compiled.functionNames))

        let gpuFallback = try #require(WorldGPU(device))
        gpuFallback.shaderPack = .directory(dir, platform: "macosx")
        let altered = source + "\n// unknown-hash-\(UUID().uuidString)"
        let fallback = try await gpuFallback.library(altered)
        #expect(gpuFallback.loaded.precompiled == 0 && gpuFallback.loaded.compiled == 1)
        #expect(Set(fallback.functionNames) == Set(compiled.functionNames))
        #endif
    }

    /// Release-check audit reports missing, corrupt, and stale `.metallib` files accurately.
    @Test func auditDetectsMissingCorruptAndStaleFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "shader-audit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let expected = [(name: "a", hash: String(repeating: "a", count: 64)), (name: "b", hash: String(repeating: "b", count: 64))]

        for sdk in ["iphoneos", "iphonesimulator"] {
            let sub = dir.appending(path: sdk)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            for item in expected {
                try Data("MTLBxxxx".utf8).write(to: sub.appending(path: WorldShaderPack.fileName(hash: item.hash, platform: sdk)))
            }
        }
        #expect(WorldShaderPack.audit(in: dir, expected: expected).isClean)

        // Remove one -> missing
        let bPath = dir.appending(path: "iphoneos").appending(path: WorldShaderPack.fileName(hash: expected[1].hash, platform: "iphoneos"))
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
        for _ in 0..<4000 where !r.isBuilt { try? await Task.sleep(for: .milliseconds(5)) }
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
            dir = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Santiago/Resources/Shaders")
        }
        let audit = WorldShaderPack.audit(in: dir, expected: WorldShaderPack.expectedHashes)
        #expect(audit.missing.isEmpty, "missing: \(audit.missing)")
        #expect(audit.corrupt.isEmpty, "corrupt: \(audit.corrupt)")
        #expect(audit.stale.isEmpty, "stale: \(audit.stale)")
    }

    /// First-picture parts (`isFirst`) finish before deferred parts even start, while preserving draw rank order.
    @Test func firstPicturePartsBuildAheadOfDeferredPartsAndKeepOrder() async throws {
        final class Tracked: WorldPart {
            let name: String, isFirst: Bool
            var started = false, finished = false
            var release: CheckedContinuation<Void, Never>?
            init(_ name: String, isFirst: Bool) { (self.name, self.isFirst) = (name, isFirst) }
            func build(_ gpu: WorldGPU) async throws {
                started = true
                await withCheckedContinuation { release = $0 }
                finished = true
            }
            func prepare(_ f: WorldFrame, _ w: WorldContext) -> Bool { false }
            func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {}
        }

        let device = try #require(MTLCreateSystemDefaultDevice())
        let r = try #require(WorldRenderer(device: device, feed: TileFeed(folder: FileManager.default.temporaryDirectory.appending(path: "first-\(UUID())"))))
        r.fades = false
        let land = Tracked("land", isFirst: true)
        let deferredBefore = Tracked("landmark", isFirst: false)
        let houses = Tracked("houses", isFirst: true)
        let deferredAfter = Tracked("names", isFirst: false)
        r.add(land)
        r.add(deferredBefore)
        r.add(houses)
        r.add(deferredAfter)

        for _ in 0..<2000 where !(land.release != nil && houses.release != nil) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(land.started && houses.started)
        #expect(!deferredBefore.started && !deferredAfter.started, "deferred parts must not compete with first-picture parts")
        #expect(!r.isFirstBuilt && !r.isBuilt)

        land.release?.resume()
        houses.release?.resume()
        for _ in 0..<2000 where !(r.isFirstBuilt && deferredBefore.release != nil && deferredAfter.release != nil) {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(r.isFirstBuilt && !r.isBuilt)
        #expect(deferredBefore.started && deferredAfter.started)

        deferredAfter.release?.resume()
        deferredBefore.release?.resume()
        for _ in 0..<2000 where !r.isBuilt { try await Task.sleep(for: .milliseconds(2)) }
        #expect(r.parts.compactMap { ($0 as? Tracked)?.name } == ["land", "landmark", "houses", "names"])
    }
}
