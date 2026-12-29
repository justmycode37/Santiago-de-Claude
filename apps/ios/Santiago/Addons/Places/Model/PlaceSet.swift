import Foundation

/// The whole set of the map's places on this device: some 450 small files, always all of them, in the order of the index, the same for everybody.
/// A file that is there is not asked for again, so an interrupted load goes on where it was.
nonisolated struct PlaceSet: Sendable {
    /// How far it is.
    enum State: Equatable, Sendable {
        /// It has not begun, or is on its way.
        case coming
        case whole
        /// Not in Low Data Mode.
        case heldBack
        /// It could not be had; tried again when the app comes to the front, or has a network again.
        case failed
    }
    enum Outcome: Sendable { case whole, heldBack, failed, updated }
    typealias Get = @Sendable (URLRequest) async throws -> (data: Data, code: Int)

    var base: URL
    var directory: URL
    var get: Get

    /// So many files at the same time.
    static let atOnce = 4
    /// Bytes of the index or of a tile (the largest tile has 0.3 MB).
    static let maxBytes = 16 << 20
    static let overTheNet: Get = { request in
        let (data, response) = try await URLSession.shared.data(for: request, upTo: maxBytes)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private var savedIndex: URL { directory.appendingPathComponent("index.json") }
    private func folder(_ index: PlaceIndex) -> URL {
        directory.appendingPathComponent(index.version, isDirectory: true)
    }
    func file(_ key: String, of index: PlaceIndex) -> URL? {
        guard PlaceParsing.isFileName(key), PlaceParsing.isFileName(index.version) else { return nil }
        return folder(index).appendingPathComponent(PlaceParsing.fileName(tile: key))
    }

    // MARK: The index

    /// The index as it was kept last.
    @concurrent func saved() async -> PlaceIndex? {
        (try? Data(contentsOf: savedIndex)).flatMap { try? PlaceParsing.index($0) }
    }
    /// The index as it is published now (an unchanged file costs a revalidation).
    @concurrent func published() async -> (index: PlaceIndex, data: Data)? {
        var request = URLRequest(url: base.appendingPathComponent("index.json"))
        request.cachePolicy = .reloadRevalidatingCacheData
        request.timeoutInterval = 20
        guard let got = try? await get(request), got.code == 200,
              let index = try? PlaceParsing.index(got.data) else { return nil }
        return (index, got.data)
    }
    /// From now on this is the one in use: another build's tiles are of no use with it.
    /// - Returns: false where it could not be kept: then nothing has changed
    @discardableResult
    @concurrent func use(_ index: PlaceIndex, _ data: Data) async -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        guard (try? data.write(to: savedIndex, options: .atomic)) != nil else { return false }
        for url in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            where url.lastPathComponent != index.version && url.lastPathComponent != "index.json"
        {
            try? fm.removeItem(at: url)
        }
        return true
    }

    // MARK: The tiles

    /// Those that are not on this device yet, in the order of the index.
    @concurrent func missing(of index: PlaceIndex) async -> [String] {
        let there = Set((try? FileManager.default.contentsOfDirectory(atPath: folder(index).path)) ?? [])
        return index.tiles.map(\.key).filter { !there.contains(PlaceParsing.fileName(tile: $0)) }
    }

    /// Loads what is missing, a few at a time. Not in Low Data Mode.
    @concurrent func load(_ index: PlaceIndex) async -> Outcome {
        var left = await missing(of: index)[...], worst = Outcome.whole
        await withTaskGroup(of: Outcome.self) { group in
            func next() {
                guard !Task.isCancelled, let key = left.popFirst() else { return }
                group.addTask { await tile(key, of: index, sparing: true).outcome }
            }
            for _ in 0 ..< Self.atOnce { next() }
            for await outcome in group {
                switch outcome {
                case .whole: break
                // (the others would say the same)
                case .heldBack, .updated: (worst, left) = (outcome, [])
                case .failed: if worst == .whole { worst = .failed }
                }
                next()
            }
        }
        return Task.isCancelled && worst == .whole ? .failed : worst
    }

    /// A tile, from this device or else from the net.
    /// - Parameter onlyKept: never from the net
    @concurrent func tile(_ key: String, of index: PlaceIndex, onlyKept: Bool = false,
                          sparing: Bool = false) async -> (places: [MapPlace]?, outcome: Outcome)
    {
        guard let file = file(key, of: index) else { return (nil, .failed) }
        if let data = try? Data(contentsOf: file), let places = try? PlaceParsing
            .places(tile: key, data: data, index: index) { return (places, .whole) }
        if onlyKept { return (nil, .failed) }
        var request = URLRequest(url: base.appendingPathComponent(file.lastPathComponent))
        request.timeoutInterval = 30
        request.cachePolicy = .reloadRevalidatingCacheData // (a tile keeps its name from build to build)
        request.allowsConstrainedNetworkAccess = !sparing
        do {
            let got = try await get(request)
            // (a newer build than the index has been published)
            if got.code == 404 { return (nil, .updated) }
            guard got.code == 200 else { return (nil, .failed) }
            guard let places = try? PlaceParsing.places(tile: key, data: got.data, index: index)
            else { return (nil, .updated) }
            try? FileManager.default.createDirectory(at: folder(index), withIntermediateDirectories: true)
            let isKept = (try? got.data.write(to: file, options: .atomic)) != nil
            // (for the map it is enough to have it; the set is only whole with all of it on this device)
            return (places, isKept || !sparing ? .whole : .failed)
        } catch {
            return (nil, (error as? URLError)?.networkUnavailableReason == .constrained ? .heldBack : .failed)
        }
    }
}
