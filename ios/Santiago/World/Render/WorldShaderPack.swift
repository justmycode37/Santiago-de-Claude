import CryptoKit
import Foundation
import Metal

/// Precompiled `.metallib` pack keyed by the SHA-256 of the exact shader text, compile options and language version.
/// When the pack has the hash for the current platform, `WorldGPU.library` opens it directly; otherwise it falls back to
/// compiling the text, so a stale or missing pack can only be slower, never wrong.
enum WorldShaderPack {
    /// One shader library in the app, referencing the live Swift sources directly (no copy of the texts).
    struct Entry: Sendable {
        let name: String
        let source: String
        let includesCommon: Bool

        init(_ name: String, _ source: String, includesCommon: Bool = true) {
            (self.name, self.source, self.includesCommon) = (name, source, includesCommon)
        }
    }

    /// Where to look for precompiled `.metallib` files.
    nonisolated enum Location: Sendable {
        case bundle(Bundle, platform: String = WorldShaderPack.platform)
        case directory(URL, platform: String = WorldShaderPack.platform)
        case none
    }

    /// The Metal language standard shared by offline compilation (`-std=metal3.2`) and runtime fallback.
    nonisolated static let languageVersion: MTLLanguageVersion = .version3_2
    nonisolated static let languageStandard = "metal3.2"

    /// Target SDK name whose `.metallib` format matches this runtime.
    nonisolated static var platform: String {
        #if targetEnvironment(simulator)
        "iphonesimulator"
        #elseif os(iOS)
        "iphoneos"
        #else
        "macosx"
        #endif
    }

    /// All shader libraries the 3D world asks `WorldGPU.library` for.
    static var catalog: [Entry] {
        [
            Entry("compose", WorldShaders.compose),
            Entry("sight", FlatSight.source),
            Entry("land", GroundShader.source + LandShader.source),
            Entry("building", GroundShader.source + BuildingShader.source),
            Entry("station", GroundShader.source + StationShader.source),
            Entry("bridge", GroundShader.source + BridgeShader.source),
            Entry("cableway", CablewayShader.source),
            Entry("landmark", LandmarkShader.source),
            Entry("tree", GroundShader.source + TreeShader.source),
            Entry("line", LineShader.source),
            Entry("traffic", TrafficShader.source),
            Entry("model", ModelShader.source),
            Entry("name", NameShader.source),
        ]
    }

    /// Compile options used identically by offline precompilation and runtime fallback.
    nonisolated static func compileOptions() -> MTLCompileOptions {
        let options = MTLCompileOptions()
        options.languageVersion = languageVersion
        options.mathMode = .fast
        options.mathFloatingPointFunctions = .fast
        options.optimizationLevel = .default
        options.preserveInvariance = false
        return options
    }

    /// Lowercase SHA-256 hex of the full MSL source plus every compile option and the language version.
    nonisolated static func hash(fullSource: String, options: MTLCompileOptions = compileOptions()) -> String {
        var hasher = SHA256()
        func feed(_ text: String) {
            hasher.update(data: Data(text.utf8))
            hasher.update(data: Data([0]))
        }
        feed("santiago-metallib-v1")
        feed("lang=\(options.languageVersion.rawValue)")
        feed("math=\(options.mathMode.rawValue)")
        feed("fp=\(options.mathFloatingPointFunctions.rawValue)")
        feed("opt=\(options.optimizationLevel.rawValue)")
        feed("inv=\(options.preserveInvariance ? 1 : 0)")
        if let macros = options.preprocessorMacros, !macros.isEmpty {
            for key in macros.keys.sorted() {
                feed("macro:\(key)=\(String(describing: macros[key]!))")
            }
        }
        hasher.update(data: Data(fullSource.utf8))
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func hash(common: String, source: String, options: MTLCompileOptions = compileOptions()) -> String {
        hash(fullSource: common + source, options: options)
    }

    /// Filename of a library for a given hash and platform.
    nonisolated static func fileName(hash: String, platform: String = Self.platform) -> String {
        "\(hash).\(platform).metallib"
    }

    /// Locates the precompiled `.metallib` for `hash` if present.
    nonisolated static func url(for hash: String, from location: Location = .bundle(.main)) -> URL? {
        switch location {
        case .none:
            return nil
        case let .directory(dir, platform):
            let specific = dir.appending(path: fileName(hash: hash, platform: platform))
            if FileManager.default.fileExists(atPath: specific.path) { return specific }
            let nested = dir.appending(path: platform).appending(path: fileName(hash: hash, platform: platform))
            if FileManager.default.fileExists(atPath: nested.path) { return nested }
            let plain = dir.appending(path: "\(hash).metallib")
            if FileManager.default.fileExists(atPath: plain.path) { return plain }
            return nil
        case let .bundle(bundle, platform):
            let stem = "\(hash).\(platform)"
            return bundle.url(forResource: stem, withExtension: "metallib")
                ?? bundle.url(forResource: stem, withExtension: "metallib", subdirectory: "Shaders/\(platform)")
                ?? bundle.url(forResource: stem, withExtension: "metallib", subdirectory: platform)
        }
    }

    /// Opens the precompiled `.metallib` when present for `(common + source, options)`, else compiles the text.
    @concurrent nonisolated static func load(
        device: any MTLDevice,
        common: String,
        source: String,
        from location: Location = .bundle(.main)
    ) async throws -> (library: any MTLLibrary, isPrecompiled: Bool) {
        try Task.checkCancellation()
        let options = compileOptions()
        let full = common + source
        let key = hash(fullSource: full, options: options)
        if let url = url(for: key, from: location), let library = try? device.makeLibrary(URL: url) {
            return (library, true)
        }
        try Task.checkCancellation()
        return (try await device.makeLibrary(source: full, options: options), false)
    }
}
