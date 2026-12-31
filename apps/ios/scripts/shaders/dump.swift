import CoreLocation
import Foundation
import Metal

/// Extracts every shader library from the app's live Swift sources (including string interpolation) and computes its
/// exact `WorldShaderPack` SHA-256 hash, or audits an existing pack directory using `WorldShaderPack.audit`.
///
/// Usage:
///   dump <out-dir>
///   dump --check <shaders-dir> <project-yml>
@MainActor
@main
struct ShaderDump {
    struct Item: Encodable {
        let name: String
        let hash: String
        let includesCommon: Bool
        let file: String
        let bytes: Int
    }
    struct Index: Encodable {
        let languageStandard: String
        let languageVersionRaw: UInt
        let minimumIOS: String
        let mathMode: String
        let shaders: [Item]
    }

    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard !args.isEmpty else {
            fputs("usage: dump <out-dir> | dump --check <shaders-dir> <project-yml>\n", stderr)
            exit(2)
        }
        if args[0] == "--check" {
            guard args.count == 3 else {
                fputs("usage: dump --check <shaders-dir> <project-yml>\n", stderr)
                exit(2)
            }
            try runCheck(
                shadersDir: URL(filePath: args[1], directoryHint: .isDirectory),
                projectYml: URL(filePath: args[2])
            )
            return
        }
        try runExtract(outDir: URL(filePath: args[0], directoryHint: .isDirectory))
    }

    private static func runExtract(outDir: URL) throws {
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let options = WorldShaderPack.compileOptions()
        let common = WorldShaders.common
        var items: [Item] = []

        for entry in WorldShaderPack.catalog {
            let full = (entry.includesCommon ? common : "") + entry.source
            let hash = WorldShaderPack.hash(fullSource: full, options: options)
            let fileName = "\(entry.name).metal"
            try Data(full.utf8).write(to: outDir.appending(path: fileName))
            items.append(Item(
                name: entry.name,
                hash: hash,
                includesCommon: entry.includesCommon,
                file: fileName,
                bytes: full.utf8.count
            ))
        }

        let index = Index(
            languageStandard: WorldShaderPack.languageStandard,
            languageVersionRaw: options.languageVersion.rawValue,
            minimumIOS: WorldShaderPack.minimumIOS,
            mathMode: "fast",
            shaders: items
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(index).write(to: outDir.appending(path: "index.json"))
    }

    private static func runCheck(shadersDir: URL, projectYml: URL) throws {
        let yml = try String(contentsOf: projectYml, encoding: .utf8)
        let regex = try NSRegularExpression(pattern: #"deploymentTarget:\s*\n\s*iOS:\s*"?([0-9.]+)"?"#)
        guard let match = regex.firstMatch(in: yml, range: NSRange(yml.startIndex..., in: yml)),
              let range = Range(match.range(at: 1), in: yml)
        else {
            fputs("error: could not read deploymentTarget.iOS from \(projectYml.path)\n", stderr)
            exit(1)
        }
        let projectMin = String(yml[range])
        if projectMin != WorldShaderPack.minimumIOS {
            fputs(
                "error: project.yml deploymentTarget.iOS (\(projectMin)) != WorldShaderPack.minimumIOS (\(WorldShaderPack.minimumIOS))\n",
                stderr
            )
            exit(1)
        }

        let expected = WorldShaderPack.expectedHashes
        let audit = WorldShaderPack.audit(in: shadersDir, expected: expected)
        for item in audit.missing { print("MISSING: \(item)") }
        for item in audit.corrupt { print("CORRUPT: \(item) (bad magic)") }
        for item in audit.stale { print("STALE:   \(item)") }

        if !audit.isClean {
            print(
                "\nShader pack out of date: \(audit.missing.count) missing, \(audit.corrupt.count) corrupt, \(audit.stale.count) stale."
            )
            print("Rebuild on GitHub: gh workflow run iOS --ref native-ios-dev -f only=shaders")
            exit(1)
        }
        print(
            "OK: \(expected.count)/\(expected.count) shader libraries ready for iphoneos and iphonesimulator (iOS \(projectMin), 0 stale)."
        )
    }
}

/// Stands in for the app's own (`LevelSight.swift`): no shader reads it, and the real one would bring the whole station with it.
nonisolated struct LevelSight {
    let floor: Int
    func hides(_ all: [(place: CLLocationCoordinate2D, land: Double)]) -> [Bool] {
        all.map { _ in false }
    }
}

/// Stands in for the engine's kind of vehicle (`MapSteer.mode` in `MapDolly.swift`): no shader reads it, and the real one would bring the engine with it.
nonisolated enum Kante_V1_Mode: Equatable, Sendable {}

/// Stands in for the app's own (`WorldRides.swift`): no shader reads it, and the real one would bring the rides with it.
extension WorldContext {
    var carriers: Int { 0 }
}
