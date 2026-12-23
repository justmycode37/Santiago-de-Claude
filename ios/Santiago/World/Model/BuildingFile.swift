import Foundation
import simd

/// One file of swisstopo's buildings (a "b3dm": a glTF with compressed meshes and a table of what is known of each building).
nonisolated struct BuildingFile {
    enum Failure: Error { case notAFile, noMesh, damaged }

    struct Mesh {
        var mesh: DracoMesh
        /// Column by column: from the mesh's own measure to metres round `middle`.
        var matrix: [Double]
    }

    /// The middle of the file in the earth's own coordinates (ECEF), metres.
    let middle: SIMD3<Double>
    let meshes: [Mesh]
    /// What the table knows of the buildings, by their number.
    let table: Table

    struct Table {
        /// The highest point of the roof and the ground at the building, metres above the sea; nil where not known.
        var top: [Double?] = [], ground: [Double?] = []
        /// Its kind ("Gebaeude Einzelhaus") and its name in swisstopo's data.
        var kind: [String?] = [], name: [String?] = []
    }

    init(_ data: Data) throws {
        self = try data.withUnsafeBytes { try BuildingFile($0) }
    }

    private init(_ b: UnsafeRawBufferPointer) throws {
        func word(_ at: Int) throws -> Int {
            guard at >= 0, at + 4 <= b.count else { throw Failure.notAFile }
            return Int(UInt32(littleEndian: b.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
        }
        func part(_ at: Int, _ length: Int) throws -> UnsafeRawBufferPointer {
            guard at >= 0, length >= 0, at + length <= b.count else { throw Failure.notAFile }
            return UnsafeRawBufferPointer(rebasing: b[at..<at + length])
        }
        func json(_ at: Int, _ length: Int) throws -> [String: Any] {
            var text = try part(at, length)
            while let last = text.last, last == 0 || last == 0x20 { text = UnsafeRawBufferPointer(rebasing: text.dropLast()) }
            if text.isEmpty { return [:] }
            guard let out = try JSONSerialization.jsonObject(with: Data(text)) as? [String: Any] else { throw Failure.notAFile }
            return out
        }
        guard b.count >= 28, try word(0) == 0x6d64_3362 else { throw Failure.notAFile }
        let sizes = try [12, 16, 20, 24].map(word), tableAt = 28 + sizes[0] + sizes[1], glb = tableAt + sizes[2] + sizes[3]
        let features = try json(28, sizes[0]), known = try json(tableAt, sizes[2])
        let rtc = Self.numbers(features["RTC_CENTER"]) ?? [0, 0, 0]
        guard rtc.count == 3 else { throw Failure.notAFile }
        middle = SIMD3(rtc[0], rtc[1], rtc[2])
        func column<T>(_ name: String, _ read: (Any) -> T?) -> [T?] { (known[name] as? [Any])?.map(read) ?? [] }
        func metres(_ v: Any) -> Double? { ((v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init)).flatMap { $0 > 0 && $0 < 10_000 ? $0 : nil } }
        table = Table(top: column("DACH_MAX", metres), ground: column("GELAENDEPUNKT", metres), kind: column("OBJEKTART") { $0 as? String }, name: column("gml:id") { $0 as? String })

        guard try word(glb) == 0x4654_6c67 else { throw Failure.notAFile }
        let length = try word(glb + 12), gltf = try json(glb + 20, length), binAt = glb + 20 + length
        let bin = try word(binAt + 4) == 0x004e_4942 ? try part(binAt + 8, try word(binAt)) : try part(0, 0)
        let nodes = gltf["nodes"] as? [[String: Any]] ?? [], shapes = gltf["meshes"] as? [[String: Any]] ?? [], views = gltf["bufferViews"] as? [[String: Any]] ?? []
        var out: [Mesh] = [], visits = 0
        func visit(_ i: Int, _ parent: [Double]?, _ depth: Int) throws {
            // (nodes that name each other in a ring would be gone through for ever)
            visits += 1
            guard visits <= 4096 else { throw Failure.damaged }
            guard nodes.indices.contains(i), depth < 16 else { return }
            let node = nodes[i], own = Self.matrix(node), m = parent.map { Self.times($0, own) } ?? own
            if let k = node["mesh"] as? Int, shapes.indices.contains(k) {
                for p in shapes[k]["primitives"] as? [[String: Any]] ?? [] where p["mode"] as? Int ?? 4 == 4 {
                    guard let draco = (p["extensions"] as? [String: Any])?["KHR_draco_mesh_compression"] as? [String: Any],
                          let names = draco["attributes"] as? [String: Int], let position = names["POSITION"],
                          let v = draco["bufferView"] as? Int, views.indices.contains(v), let size = views[v]["byteLength"] as? Int
                    else { continue }
                    let at = views[v]["byteOffset"] as? Int ?? 0
                    guard at >= 0, size >= 0, at <= bin.count, size <= bin.count - at else { throw Failure.notAFile }
                    out.append(Mesh(mesh: try DracoMesh(UnsafeRawBufferPointer(rebasing: bin[at..<at + size]), position: position, batch: names["_BATCHID"]), matrix: m))
                }
            }
            for c in node["children"] as? [Int] ?? [] { try visit(c, m, depth + 1) }
        }
        let scenes = gltf["scenes"] as? [[String: Any]] ?? [], scene = gltf["scene"] as? Int ?? 0
        let children = Set(nodes.flatMap { $0["children"] as? [Int] ?? [] })
        for r in (scenes.indices.contains(scene) ? scenes[scene]["nodes"] as? [Int] : nil) ?? nodes.indices.filter({ !children.contains($0) }) { try visit(r, nil, 0) }
        guard !out.isEmpty else { throw Failure.noMesh }
        meshes = out
    }

    private static func numbers(_ v: Any?) -> [Double]? { (v as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } }

    private static func matrix(_ node: [String: Any]) -> [Double] {
        if let m = numbers(node["matrix"]), m.count == 16 { return m }
        func read(_ name: String, _ other: [Double]) -> [Double] { numbers(node[name]).flatMap { $0.count == other.count ? $0 : nil } ?? other }
        let t = read("translation", [0, 0, 0]), q = read("rotation", [0, 0, 0, 1]), s = read("scale", [1, 1, 1])
        let turn = simd_double3x3(simd_quatd(ix: q[0], iy: q[1], iz: q[2], r: q[3]))
        let x = turn.columns.0 * s[0], y = turn.columns.1 * s[1], z = turn.columns.2 * s[2]
        return [x.x, x.y, x.z, 0, y.x, y.y, y.z, 0, z.x, z.y, z.z, 0, t[0], t[1], t[2], 1]
    }

    private static func times(_ a: [Double], _ b: [Double]) -> [Double] {
        (0..<16).map { k -> Double in
            let row = k & 3, column = k & 12
            var sum = 0.0
            for i in 0..<4 { sum += a[row + 4 * i] * b[column + i] }
            return sum
        }
    }
}
