import Foundation

/// Reads the web app's data files (ski/, mtb/) from its site, each kept on the device. A copy less than a day old is used as it
/// is; an older one when the site does not answer, so an area once seen is there without reception.
nonisolated struct SiteFiles: Sendable {
    /// A file by its path on the site ("ski/zermatt.json"); nil: neither the site nor the device has it.
    var load: @Sendable (_ path: String) async -> Data?

    static let site = URL(string: "https://justmycode37.github.io/Santiago-de-Claude/")!
    static let freshS = 24 * 3600.0

    static let live = SiteFiles
        .site(folder: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(
            "outdoors",
            isDirectory: true
        )) { request in
            let (data, response) = try await URLSession.shared.data(for: request, upTo: SportParsing.maxBytes)
            guard response.isOK else { throw URLError(.badServerResponse) }
            return data
        }

    /// `fetch` asks the site; injected for the tests.
    static func site(
        folder: URL,
        now: @escaping @Sendable () -> Date = { Date() },
        fetch: @escaping @Sendable (URLRequest) async throws -> Data
    ) -> SiteFiles {
        SiteFiles { path in await read(path, folder: folder, now: now(), fetch: fetch) }
    }

    @concurrent
    private static func read(
        _ path: String,
        folder: URL,
        now: Date,
        fetch: @Sendable (URLRequest) async throws -> Data
    ) async -> Data? {
        let saved = folder.appendingPathComponent(path)
        let written = (try? FileManager.default.attributesOfItem(atPath: saved.path)[.modificationDate]) as? Date
        if let written, (0 ..< freshS).contains(now.timeIntervalSince(written)),
           let data = try? Data(contentsOf: saved) { return data }
        var request = URLRequest(url: site.appendingPathComponent(path))
        request.cachePolicy = .reloadRevalidatingCacheData
        request.timeoutInterval = 20
        if let data = try? await fetch(request), data.count <= SportParsing.maxBytes,
           (try? JSONSerialization.jsonObject(with: data)) != nil
        {
            try? FileManager.default.createDirectory(
                at: saved.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: saved, options: .atomic)
            return data
        }
        return try? Data(contentsOf: saved)
    }
}

nonisolated extension URLResponse {
    /// Any 2xx: swisstopo sends its heights as 203.
    var isOK: Bool { (self as? HTTPURLResponse).map { (200 ..< 300).contains($0.statusCode) } == true }
}

/// How a store asks a service, as a value to hand to another thread; the tests answer in its place.
nonisolated struct ServiceCall<Question: Sendable>: Sendable {
    let ask: @Sendable (Question) async throws -> Data
    func callAsFunction(_ q: Question) async throws -> Data {
        try await ask(q)
    }
}
