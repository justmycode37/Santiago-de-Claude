import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The picture tiles of a web map, kept on the phone: one once seen is there without a connection. One older than
/// `freshFor` is shown at once and fetched again behind it. Only what is a whole picture is kept and shown.
actor TileStore {
    nonisolated struct Key: Hashable, Sendable {
        var z: Int, x: Int, y: Int
        /// The tile it is a part of, `up` levels further out.
        func parent(_ up: Int) -> Key { Key(z: z - up, x: x >> up, y: y >> up) }
    }

    typealias Fetch = @Sendable (URL) async throws -> (Data, Int)

    private let directory: URL, template: String, freshFor: TimeInterval, emptyFor: TimeInterval, limit: Int
    private let fetch: Fetch
    private var running: [Key: Task<Data?, Never>] = [:]
    private var written = 0, tidied = false

    /// - Parameters:
    ///   - template: the address with `{z}`, `{x}` and `{y}`
    ///   - emptyFor: how long "there is no such tile" is believed: a service sometimes says so in passing
    ///   - limit: bytes kept on the phone; those fetched longest ago go first
    init(name: String, template: String, freshFor: TimeInterval = 30 * 86400, emptyFor: TimeInterval = 86400, limit: Int = 80_000_000, in caches: URL? = nil, fetch: @escaping Fetch = TileStore.web) {
        directory = (caches ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]).appending(path: "Tiles/\(name)", directoryHint: .isDirectory)
        self.template = template
        self.freshFor = freshFor
        self.emptyFor = emptyFor
        self.limit = limit
        self.fetch = fetch
    }

    nonisolated static let web: Fetch = { url in
        var ask = URLRequest(url: url)
        ask.timeoutInterval = 20
        let (data, answer) = try await URLSession.shared.data(for: ask)
        return (data, (answer as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// nil: not here and not to be had now. Empty: there is no such tile (outside the country).
    func tile(_ k: Key) async -> Data? {
        let file = file(k)
        if let kept = try? Data(contentsOf: file) {
            let at = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? .distantPast
            let age = Date().timeIntervalSince(at)
            if kept.isEmpty { return age <= emptyFor ? kept : await load(k).value ?? kept }
            if Self.isPicture(kept) {
                if age > freshFor { _ = load(k) }
                return kept
            }
            try? FileManager.default.removeItem(at: file) // (damaged)
        }
        return await load(k).value
    }

    private func load(_ k: Key) -> Task<Data?, Never> {
        if let t = running[k] { return t }
        let t = Task { () -> Data? in
            defer { running[k] = nil }
            guard let url = URL(string: url(k)), let (data, status) = try? await fetch(url) else { return nil }
            switch status {
            case 200 where Self.isPicture(data): keep(data, k); return data
            case 204, 400, 404:
                // (one that was there is not given up for that)
                if let kept = try? Data(contentsOf: file(k)), !kept.isEmpty { return kept }
                keep(Data(), k)
                return Data()
            default: return nil
            }
        }
        running[k] = t
        return t
    }

    nonisolated func url(_ k: Key) -> String {
        template.replacingOccurrences(of: "{z}", with: "\(k.z)").replacingOccurrences(of: "{x}", with: "\(k.x)").replacingOccurrences(of: "{y}", with: "\(k.y)")
    }

    private func file(_ k: Key) -> URL { directory.appending(path: "\(k.z)-\(k.x)-\(k.y)", directoryHint: .notDirectory) }

    private func keep(_ data: Data, _ k: Key) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(k), options: .atomic)
        written += data.count
        if !tidied || written > limit / 10 { tidy() }
    }

    /// Takes the oldest away once there is too much, down to four fifths.
    private func tidy() {
        (tidied, written) = (true, 0)
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []).map { url in
            let v = try? url.resourceValues(forKeys: keys)
            return (url: url, size: v?.fileSize ?? 0, at: v?.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        for f in files.sorted(by: { $0.at < $1.at }) where total > limit / 5 * 4 {
            try? FileManager.default.removeItem(at: f.url)
            total -= f.size
        }
    }

    // MARK: Pictures

    /// A whole picture: not a page that says "try later", not the first half of one.
    nonisolated static func isPicture(_ data: Data) -> Bool {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return false }
        return CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete && CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }

    /// The part of a tile that tile `k`, `up` levels further in, shows: enlarged to a whole one.
    nonisolated static func part(of data: Data, for k: Key, up: Int) -> Data? {
        guard up > 0 else { return data }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let n = 1 << up, side = CGFloat(image.width), whole = side * CGFloat(n)
        // (the rows of tiles are counted from the top, the context's from the bottom)
        let column = CGFloat(k.x & (n - 1)), row = CGFloat(n - 1 - k.y & (n - 1))
        return png(width: image.width, height: image.height) { g in
            g.interpolationQuality = .high
            g.draw(image, in: CGRect(x: -column * side, y: -row * CGFloat(image.height), width: whole, height: CGFloat(image.height) * CGFloat(n)))
        }
    }

    /// A tile with nothing on it.
    nonisolated static let blank = png(width: 1, height: 1) { _ in } ?? Data()

    nonisolated static func png(width: Int, height: Int, _ draw: (CGContext) -> Void) -> Data? {
        guard let g = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(g)
        let out = NSMutableData()
        guard let image = g.makeImage(), let to = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, image, nil)
        return CGImageDestinationFinalize(to) ? out as Data : nil
    }
}
