import Foundation
import os

/// The photos of Explore that were loaded, in the caches: at most so many bytes of them, the oldest go first. Their names: "960px-Stockhorn.jpg".
nonisolated final class PhotoFiles: Sendable {
    let folder: URL
    private let most: Int
    /// Which files these are: another number as soon as they were forgotten. (Held while one is written or all are removed: one that was on its
    /// way meanwhile does not come back.)
    private let state = OSAllocatedUnfairLock(initialState: 0)

    init(folder: URL, most: Int) {
        (self.folder, self.most) = (folder, most)
    }

    var era: Int { state.withLock { $0 } }

    private static func name(_ file: String) -> String {
        String(file.drop { $0 != "-" }.dropFirst())
    }
    private func url(_ name: String, _ width: Int) -> URL {
        folder.appending(path: "\(width)px-\(name)")
    }

    /// Which photos are here.
    func names()
        -> Set<String>
    {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [])
            .map(Self.name))
    }

    /// One at least so wide; `orSmaller`: any.
    func find(_ name: String, width: Int, orSmaller: Bool = false) -> URL? {
        let widths = ExplorePhoto.widths
            .filter { $0 >= width } + (orSmaller ? ExplorePhoto.widths.filter { $0 < width }.reversed() : [])
        for file in widths.map({ url(name, $0) })
            where FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        {
            try? FileManager.default.setAttributes(
                [.modificationDate: Date.now],
                ofItemAtPath: file.path(percentEncoded: false)
            )
            return file
        }
        return nil
    }

    /// Keeps one, and says which others had to go for it; nil where it cannot be written, or all were forgotten since `era`.
    func keep(_ data: Data, _ name: String, width: Int, era: Int) -> (file: URL, gone: Set<String>)? {
        state.withLock { now in
            guard now == era else { return nil }
            let file = url(name, width)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard (try? data.write(to: file, options: .atomic)) != nil else { return nil }
            return (file, tidy())
        }
    }

    func forget() {
        state.withLock { now in
            now += 1
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// The oldest go when there are too many: which photos are not here any more.
    private func tidy() -> Set<String> {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let all =
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? [])
                .compactMap { url in
                    (try? url.resourceValues(forKeys: keys)).map { (
                        url,
                        $0.contentModificationDate ?? .distantPast,
                        $0.fileSize ?? 0
                    ) }
                }.sorted { $0.1 > $1.1 }
        var sum = 0, stay = Set<String>(), gone = Set<String>()
        for (url, _, size) in all {
            sum += size
            if sum > most,
               (try? FileManager.default.removeItem(at: url)) != nil { gone.insert(Self.name(url.lastPathComponent)) }
            else { stay.insert(Self.name(url.lastPathComponent)) }
        }
        return gone.subtracting(stay)
    }
}
