import Foundation
import Metal

/// Extracts every shader library from the app's live Swift sources (including string interpolation) and computes its
/// exact `WorldShaderPack` SHA-256 hash. Writes `<name>.metal` files and `index.json` into the directory given as arg 1.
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
        let mathMode: String
        let shaders: [Item]
    }

    static func main() throws {
        guard CommandLine.arguments.count >= 2 else {
            fputs("usage: dump <out-dir>\n", stderr)
            exit(2)
        }
        let outDir = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let options = WorldShaderPack.compileOptions()
        let common = WorldShaders.common
        var items: [Item] = []

        for entry in WorldShaderPack.catalog {
            let full = (entry.includesCommon ? common : "") + entry.source
            let hash = WorldShaderPack.hash(fullSource: full, options: options)
            let fileName = "\(entry.name).metal"
            let fileURL = outDir.appending(path: fileName)
            try Data(full.utf8).write(to: fileURL)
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
            mathMode: "fast",
            shaders: items
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(index).write(to: outDir.appending(path: "index.json"))
    }
}
