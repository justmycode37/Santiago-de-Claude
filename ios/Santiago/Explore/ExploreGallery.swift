import ImageIO
import SwiftUI

/// A photo as one place on the page shows it, cut to it, and how light it is where.
nonisolated final class PhotoPicture: @unchecked Sendable {
    let image: CGImage
    let ground: PhotoGround
    init?(_ source: CGImageSource, focus: CGPoint, height: CGFloat, pixels: CGSize) {
        guard let image = PhotoCrop.cut(source, focus: focus, to: pixels, height: height), let ground = PhotoGround(image) else { return nil }
        (self.image, self.ground) = (image, ground)
    }

    var size: CGSize { CGSize(width: image.width, height: image.height) }
    var bytes: Int { image.bytesPerRow * image.height }
}

/// The photos of Explore: which there are, and their pictures, made beside the main thread at the size they are shown in. Those the app
/// has are read from it, the others come from Wikimedia Commons when they are shown and stay on the device for a while.
@Observable
final class ExploreGallery {
    static let shared = ExploreGallery()

    private(set) var photos = ExplorePhotos()
    private(set) var isReady = false
    /// Not to be had just now (offline, Low Data Mode): a photo of the kind stands in.
    private(set) var missing: Set<String> = []
    /// Those not in the app that are on this device by now.
    private(set) var there: Set<String> = []

    @ObservationIgnored nonisolated(unsafe) private let pictures: NSCache<NSString, PhotoPicture> = { // (safe from any thread)
        let c = NSCache<NSString, PhotoPicture>()
        c.totalCostLimit = 32_000_000 // (what is on the screen is held by its card besides)
        return c
    }()
    /// The last picture of each photo that somebody still holds: in place of the same one in another size, until that is there.
    @ObservationIgnored private let latest = NSMapTable<NSString, PhotoPicture>.strongToWeakObjects()

    func load() async {
        guard !isReady else { return }
        let (read, kept) = await (Self.all.value, Self.namesKept())
        guard !isReady else { return }
        (photos, there, isReady) = (read, kept, true)
    }

    /// Which photo each suggestion had last: it opens with that one, and keeps it when others come and go.
    @ObservationIgnored private var picked: [String: ExplorePhotos.Pick] = [:]

    /// - Parameter without: files that are on the page already
    func picks(for list: [Suggestion], now: Date, without: Set<String> = []) -> [String: ExplorePhotos.Pick] {
        let picks = photos.picks(for: list, now: now, before: picked, without: without, missing: missing, there: there)
        picked.merge(picks) { $1 }
        return picks
    }

    func pick(for r: ExploreRow, of list: ExploreList) -> ExplorePhotos.Pick? { photos.pick(for: r, of: list, AppClock.now, missing: missing, there: there) }

    /// Before the page is opened for the first time: which photos there are, and the one it opens with.
    func warm(_ place: CGSize, scale: CGFloat) async {
        await load()
        guard let first = photos.ofKind(Self.opening(AppClock.now), AppClock.now) else { return }
        _ = await picture(first, in: place, scale: scale)
    }

    /// What the page opens with: what the season is best for.
    static func opening(_ now: Date) -> [String] { SportTrip.isSkiSeason(now) ? ["ski", "hike"] : ["hike", "trip"] }

    /// Another try for those that could not be had.
    func retry() { if !missing.isEmpty { missing = [] } }

    func forget() {
        pictures.removeAllObjects()
        there = []
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: Self.kept) }
    }

    // MARK: Pictures

    private static func pixels(_ place: CGSize, _ scale: CGFloat) -> CGSize {
        // (in steps: a card two points higher is no other picture)
        func step(_ v: CGFloat) -> CGFloat { (v * scale / 48).rounded(.up) * 48 }
        return CGSize(width: step(place.width), height: step(place.height))
    }

    private static func key(_ photo: ExplorePhoto, _ p: CGSize, _ height: CGFloat) -> NSString { "\(Int(p.width))x\(Int(p.height)) \(height) \(photo.file)" as NSString }

    /// What there is at once: at this size, else at any.
    func ready(_ photo: ExplorePhoto, in place: CGSize, scale: CGFloat, height: CGFloat = 0.5) -> PhotoPicture? {
        pictures.object(forKey: Self.key(photo, Self.pixels(place, scale), height)) ?? latest.object(forKey: photo.file as NSString)
    }

    /// The photo cut to `place`, its focus so far down in it; nil when it cannot be had.
    func picture(_ photo: ExplorePhoto, in place: CGSize, scale: CGFloat, height: CGFloat = 0.5) async -> PhotoPicture? {
        let pixels = Self.pixels(place, scale), key = Self.key(photo, pixels, height)
        if let kept = pictures.object(forKey: key) { return kept }
        let made = await make(photo, pixels, height, key as String)
        if let made {
            latest.setObject(made, forKey: photo.file as NSString)
            if !photo.isBundled, !there.contains(photo.file) { there.insert(photo.file) }
        } else if !Task.isCancelled {
            missing.insert(photo.file)
            there.remove(photo.file)
        }
        return made
    }

    private func gone(_ files: Set<String>) { there.subtract(files) }

    nonisolated private static let line = PhotoLine()

    @concurrent nonisolated private func make(_ photo: ExplorePhoto, _ pixels: CGSize, _ height: CGFloat, _ key: String) async -> PhotoPicture? {
        guard let file = await Self.file(photo, pixels), !Task.isCancelled else { return nil }
        return await Self.line.turn { [self] in
            // (two places may have asked for the same one)
            if let kept = pictures.object(forKey: key as NSString) { return kept }
            guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let made = PhotoPicture(source, focus: photo.focus, height: height, pixels: pixels) else { return nil }
            pictures.setObject(made, forKey: key as NSString, cost: made.bytes)
            return made
        }
    }

    // MARK: Files

    private static let all = Task.detached(priority: .userInitiated) { ExplorePhotos.read(resource("photos.json").flatMap { try? Data(contentsOf: $0) }) }

    nonisolated private static func resource(_ name: String) -> URL? {
        #if DEBUG
        // (other photos for a picture: `-santiago.explore-photos <folder>`, with a photos.json of its own)
        if let folder = UserDefaults.standard.string(forKey: "santiago.explore-photos") { return URL(filePath: folder).appending(path: name) }
        #endif
        return Bundle.main.url(forResource: name, withExtension: nil)
    }

    /// Those that were loaded, at most so many bytes of them.
    /// (Their names: "960px-Stockhorn.jpg".)
    nonisolated private static let kept = URL.cachesDirectory.appending(path: "explore-photos"), mostKept = 40_000_000
    nonisolated private static let maxBytes = 6_000_000
    nonisolated private static let door = PhotoDoor()

    nonisolated private static func name(_ file: String) -> String { String(file.drop { $0 != "-" }.dropFirst()) }
    @concurrent private static func namesKept() async -> Set<String> { Set(((try? FileManager.default.contentsOfDirectory(atPath: kept.path(percentEncoded: false))) ?? []).map(name)) }

    nonisolated private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.allowsConstrainedNetworkAccess = false // (Low Data Mode)
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: c)
    }()

    @concurrent private static func file(_ photo: ExplorePhoto, _ pixels: CGSize) async -> URL? {
        if photo.isBundled { return resource(photo.file) }
        // (most are 3:2, and a tall card shows only the middle of one)
        guard let address = photo.address(width: Int(max(pixels.width, pixels.height * 1.5) * 0.8)) else { return nil }
        let right = Int(address.lastPathComponent.prefix { $0 != "p" }) ?? 0
        /// One of this width or a larger one; `orSmaller`: any.
        @Sendable func onDevice(orSmaller: Bool = false) -> URL? {
            let widths = ExplorePhoto.widths.filter { $0 >= right } + (orSmaller ? ExplorePhoto.widths.filter { $0 < right }.reversed() : [])
            for file in widths.map({ kept.appending(path: "\($0)px-\(photo.file)") }) where FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: file.path(percentEncoded: false))
                return file
            }
            return nil
        }
        if let file = onDevice() { return file }
        let loaded: URL? = await door.pass(photo.file) {
            // (the one before may have been for the same photo)
            if let file = onDevice() { return file }
            let data = try? await session.data(of: address, upTo: maxBytes) { r in
                if [429, 503].contains(r.statusCode) { await door.close(for: PhotoDoor.pause(r.value(forHTTPHeaderField: "Retry-After"))) }
            }
            // (an error's page is no photo)
            guard let data, CGImageSourceCreateWithData(data as CFData, nil).map(CGImageSourceGetCount) ?? 0 > 0 else { return nil }
            let file = kept.appending(path: "\(right)px-\(photo.file)")
            try? FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
            guard (try? data.write(to: file, options: .atomic)) != nil else { return nil }
            let gone = tidy()
            if !gone.isEmpty { await shared.gone(gone) }
            return file
        }
        return loaded ?? onDevice(orSmaller: true)
    }

    /// The oldest go when there are too many: which photos are not here any more.
    nonisolated private static func tidy() -> Set<String> {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let all = ((try? FileManager.default.contentsOfDirectory(at: kept, includingPropertiesForKeys: Array(keys))) ?? []).compactMap { url in
            (try? url.resourceValues(forKeys: keys)).map { (url, $0.contentModificationDate ?? .distantPast, $0.fileSize ?? 0) }
        }.sorted { $0.1 > $1.1 }
        var sum = 0, stay = Set<String>(), gone = Set<String>()
        for (url, _, size) in all {
            sum += size
            if sum > mostKept, (try? FileManager.default.removeItem(at: url)) != nil { gone.insert(name(url.lastPathComponent)) } else { stay.insert(name(url.lastPathComponent)) }
        }
        return gone.subtracting(stay)
    }
}
