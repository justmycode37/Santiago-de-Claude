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

    /// The Metal language standard and minimum iOS deployment target shared by offline compilation and runtime hashing.
    nonisolated static let languageVersion: MTLLanguageVersion = .version3_2
    nonisolated static let languageStandard = "metal3.2"
    nonisolated static let minimumIOS = "26.0"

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
            Entry("astc", GroundASTC.shaderSource),
            Entry("building", GroundShader.source + BuildingShader.source),
            Entry("station", GroundShader.source + StationShader.source),
            Entry("level", GroundShader.source + LevelShader.source),
            Entry("bridge", GroundShader.source + BridgeShader.source),
            Entry("tunnel", GroundShader.source + BridgeShader.source + TunnelShader.source),
            Entry("cableway", CablewayShader.source),
            Entry("landmark", LandmarkShader.source),
            Entry("tree", GroundShader.source + TreeShader.source),
            Entry("line", LineShader.source),
            Entry("traffic", TrafficShader.source),
            Entry("model", ModelShader.source),
            Entry("name", NameShader.source),
        ]
    }

    #if DEBUG
        /// Catalog name for a shader source string, for debug startup logging only.
        static func name(for source: String) -> String? {
            catalog.first { $0.source == source }?.name
        }
    #endif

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

    /// Lowercase SHA-256 hex of the full MSL source plus every compile option, language version, and minimum iOS version.
    nonisolated static func hash(
        fullSource: String,
        options: MTLCompileOptions = compileOptions(),
        minimumIOS: String = Self.minimumIOS
    ) -> String {
        var hasher = SHA256()
        func feed(_ text: String) {
            hasher.update(data: Data(text.utf8))
            hasher.update(data: Data([0]))
        }
        feed("santiago-metallib-v1")
        feed("ios=\(minimumIOS)")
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

    nonisolated static func hash(
        common: String,
        source: String,
        options: MTLCompileOptions = compileOptions(),
        minimumIOS: String = Self.minimumIOS
    ) -> String {
        hash(fullSource: common + source, options: options, minimumIOS: minimumIOS)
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
            return nil
        case let .bundle(bundle, platform):
            let stem = "\(hash).\(platform)"
            return bundle.url(forResource: stem, withExtension: "metallib")
                ?? bundle.url(forResource: stem, withExtension: "metallib", subdirectory: "Shaders/\(platform)")
                ?? bundle.url(forResource: stem, withExtension: "metallib", subdirectory: platform)
        }
    }

    /// Result of checking a pack directory against the current Swift shader sources (for the pre-release check).
    nonisolated struct Audit: Equatable, Sendable {
        var missing: [String] = []
        var stale: [String] = []
        var corrupt: [String] = []
        var isClean: Bool { missing.isEmpty && stale.isEmpty && corrupt.isEmpty }
    }

    /// Checks a pack folder (`<dir>/<platform>/<hash>.<platform>.metallib`) against `expected` (`name`, `hash`) pairs.
    nonisolated static func audit(
        in directory: URL,
        platforms: [String] = ["iphoneos", "iphonesimulator"],
        expected: [(name: String, hash: String)]
    ) -> Audit {
        var out = Audit()
        let fm = FileManager.default
        for platform in platforms {
            let folder = directory.appending(path: platform, directoryHint: .isDirectory)
            let have = Set((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
            var wantFiles: [String: String] = [:]
            for item in expected { wantFiles[fileName(hash: item.hash, platform: platform)] = item.name }
            for (file, name) in wantFiles.sorted(by: { $0.value < $1.value }) {
                if !have.contains(file) {
                    out.missing.append("\(platform)/\(name)")
                } else {
                    let path = folder.appending(path: file)
                    let head = (try? FileHandle(forReadingFrom: path))
                        .flatMap { fh -> Data? in defer { try? fh.close() }; return try? fh.read(upToCount: 4) }
                    if head != Data("MTLB".utf8) { out.corrupt.append("\(platform)/\(name)") }
                }
            }
            for file in have.sorted() where file.hasSuffix(".metallib") && wantFiles[file] == nil {
                out.stale.append("\(platform)/\(file)")
            }
        }
        return out
    }

    /// Current `(name, hash)` pairs for all shader libraries in `catalog`.
    static var expectedHashes: [(name: String, hash: String)] {
        let options = compileOptions(), common = WorldShaders.common
        return catalog.map { entry in
            let full = (entry.includesCommon ? common : "") + entry.source
            return (entry.name, hash(fullSource: full, options: options))
        }
    }

    /// Opens the precompiled `.metallib` when present for `(common + source, options)`, else compiles the text.
    @concurrent nonisolated static func load(
        device: any MTLDevice,
        common: String,
        source: String,
        from location: Location = .bundle(.main),
        open: (@Sendable (URL) throws -> any MTLLibrary)? = nil
    ) async throws -> (library: any MTLLibrary, isPrecompiled: Bool, seconds: Double) {
        try Task.checkCancellation()
        #if DEBUG
            let began = DispatchTime.now().uptimeNanoseconds
        #endif
        let options = compileOptions()
        let full = common + source
        let key = hash(fullSource: full, options: options)
        if let url = url(for: key, from: location) {
            let opened = open != nil ? (try? open!(url)) : (try? device.makeLibrary(URL: url))
            if let library = opened, !library.functionNames.isEmpty {
                #if DEBUG
                    return (library, true, Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9)
                #else
                    return (library, true, 0)
                #endif
            }
        }
        try Task.checkCancellation()
        let library = try await device.makeLibrary(source: full, options: options)
        #if DEBUG
            return (library, false, Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9)
        #else
            return (library, false, 0)
        #endif
    }
}
