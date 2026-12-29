import ImageIO
import os
import SwiftUI

/// A photo as one place on the page shows it, cut to it, and how light it is where.
nonisolated final class PhotoPicture: @unchecked Sendable {
    let image: CGImage
    let ground: PhotoGround
    init?(_ source: CGImageSource, focus: CGPoint, height: CGFloat, pixels: CGSize) {
        guard let image = PhotoCrop.cut(source, focus: focus, to: pixels, height: height),
              let ground = PhotoGround(image) else { return nil }
        (self.image, self.ground) = (image, ground)
        PhotoMemory.add(bytes)
    }
    deinit { PhotoMemory.add(-bytes) }

    var size: CGSize { CGSize(width: image.width, height: image.height) }
    var bytes: Int { image.bytesPerRow * image.height }
}

/// A photo as it stands on the page, with all that is worked into it.
nonisolated final class FinishedPhoto: @unchecked Sendable {
    let image: CGImage
    init(_ image: CGImage) {
        self.image = image
        PhotoMemory.add(image.bytesPerRow * image.height)
    }
    deinit { PhotoMemory.add(-image.bytesPerRow * image.height) }
}

/// How much of the memory the photos of Explore have, for `ExploreMeter`.
nonisolated enum PhotoMemory {
    private static let sum = OSAllocatedUnfairLock(initialState: 0)
    static var bytes: Int { sum.withLock { $0 } }
    static func add(_ bytes: Int) {
        sum.withLock { $0 += bytes }
    }
}

/// The photos of Explore: which there are, and their pictures, made beside the main thread at the size they are shown in. Those the app
/// has are read from it, the others come from Wikimedia Commons when they are shown and stay on the device for a while.
@Observable
final class ExploreGallery {
    static let shared = ExploreGallery()

    private(set) var photos = ExplorePhotos()
    private(set) var isReady = false
    /// Which of those that are not in the app can be had.
    private(set) var shelf = PhotoShelf()
    /// Which are made.
    private(set) var stage = PhotoStage()

    @ObservationIgnored nonisolated(unsafe) private let pictures: NSCache<NSString, PhotoPicture> =
        { // (safe from any thread)
            let c = NSCache<NSString, PhotoPicture>()
            c.totalCostLimit = CacheRoom.here.explore // (what is on the screen is held by its card besides)
            return c
        }()
    /// The last picture of each photo that somebody still holds: in place of the same one in another size, until that is there.
    @ObservationIgnored private let latest = NSMapTable<NSString, PhotoPicture>.strongToWeakObjects()

    func load() async {
        guard !isReady else { return }
        let (read, kept) = await (Self.all.value, Self.namesKept())
        guard !isReady else { return }
        (photos, shelf, isReady) = (read, PhotoShelf(there: kept), true)
    }

    /// Which photo each suggestion had last: it opens with that one, and keeps it when others come and go.
    @ObservationIgnored private var picked: [String: ExplorePhotos.Pick] = [:]

    /// - Parameter without: files that are on the page already
    func picks(for list: [Suggestion], now: Date, without: Set<String> = []) -> [String: ExplorePhotos.Pick] {
        let picks = photos.picks(
            for: list,
            now: now,
            before: picked,
            without: without,
            missing: shelf.missing,
            doubtful: shelf.doubtful,
            there: shelf.there
        )
        picked.merge(picks) { $1 }
        return picks
    }

    func pick(for r: ExploreRow, of list: ExploreList) -> ExplorePhotos.Pick? {
        photos.pick(
            for: r,
            of: list,
            AppClock.now,
            missing: shelf.missing,
            there: shelf.there
        )
    }

    /// Before the page is opened for the first time: which photos there are, and the one it opens with.
    func warm(_ place: CGSize, scale: CGFloat) async {
        await load()
        guard let first = photos.ofKind(Self.opening(AppClock.now), AppClock.now) else { return }
        _ = await picture(first, in: place, scale: scale)
    }

    /// What the page opens with: what the season is best for.
    static func opening(_ now: Date) -> [String] {
        ExplorePhotos.season(now) == .winter ? ["ski", "hike"] : ["hike", "trip"]
    }

    /// Another try for those that could not be had.
    func retry() {
        shelf.retry()
    }

    func forget() {
        pictures.removeAllObjects()
        shelf.forget()
        picked = [:]
        Task.detached(priority: .utility) { Self.files.forget() }
    }

    /// Explore is in front, or another page.
    func turn(inFront: Bool) {
        stage.turn(inFront: inFront)
    }

    /// What is not on the screen goes; behind another page that is all of it.
    func memoryIsShort() {
        stage.memoryIsShort()
        pictures.removeAllObjects()
    }

    // MARK: Pictures

    private static func pixels(_ place: CGSize, _ scale: CGFloat) -> CGSize {
        // (in steps: a card two points higher is no other picture)
        func step(_ v: CGFloat) -> CGFloat {
            (v * scale / 48).rounded(.up) * 48
        }
        return CGSize(width: step(place.width), height: step(place.height))
    }

    private static func key(_ photo: ExplorePhoto, _ p: CGSize,
                            _ height: CGFloat) -> NSString
    {
        "\(Int(p.width))x\(Int(p.height)) \(height) \(photo.file)" as NSString
    }

    /// What there is at once: at this size, else at any.
    func ready(_ photo: ExplorePhoto, in place: CGSize, scale: CGFloat, height: CGFloat = 0.5) -> PhotoPicture? {
        pictures.object(forKey: Self.key(photo, Self.pixels(place, scale), height)) ?? latest
            .object(forKey: photo.file as NSString)
    }

    /// The photo cut to `place`, its focus so far down in it; nil when it cannot be had.
    func picture(_ photo: ExplorePhoto, in place: CGSize, scale: CGFloat,
                 height: CGFloat = 0.5) async -> PhotoPicture?
    {
        let pixels = Self.pixels(place, scale), key = Self.key(photo, pixels, height), era = shelf.era
        if let kept = pictures.object(forKey: key) { return kept }
        let made = await make(photo, pixels, height, key as String)
        if let made {
            latest.setObject(made, forKey: photo.file as NSString)
            if stage.makesNone { pictures.removeObject(forKey: key) } // (the memory became short meanwhile)
            if !photo.isBundled, !shelf.there.contains(photo.file) { shelf.came(photo.file, era: era) }
        } else if !Task.isCancelled {
            shelf.failed(photo.file, isClosed: await Self.door.isClosed, era: era)
        }
        return made
    }

    private func gone(_ files: Set<String>) {
        shelf.gone(files)
    }

    /// Decoded, and made ready for their place, one after the other.
    nonisolated static let line = PhotoLine()

    @concurrent nonisolated private func make(
        _ photo: ExplorePhoto,
        _ pixels: CGSize,
        _ height: CGFloat,
        _ key: String
    ) async -> PhotoPicture? {
        guard let file = await Self.file(photo, pixels), !Task.isCancelled else { return nil }
        return await Self.line.turn { [self] in
            // (two places may have asked for the same one)
            if let kept = pictures.object(forKey: key as NSString) { return kept }
            guard let source = CGImageSourceCreateWithURL(
                      file as CFURL,
                      [kCGImageSourceShouldCache: false] as CFDictionary
                  ),
                  let made = PhotoPicture(source, focus: photo.focus, height: height, pixels: pixels)
            else { return nil }
            pictures.setObject(made, forKey: key as NSString, cost: made.bytes)
            return made
        }
    }

    // MARK: Files

    private static let all = Task
        .detached(priority: .userInitiated) {
            ExplorePhotos.read(resource("photos.json").flatMap { try? Data(contentsOf: $0) })
        }

    nonisolated private static func resource(_ name: String) -> URL? {
        #if DEBUG
            // (other photos for a picture: `-santiago.explore-photos <folder>`, with a photos.json of its own)
            if let folder = UserDefaults.standard
                .string(forKey: "santiago.explore-photos") { return URL(filePath: folder).appending(path: name) }
        #endif
        return Bundle.main.url(forResource: name, withExtension: nil)
    }

    nonisolated private static let files = PhotoFiles(
        folder: URL.cachesDirectory.appending(path: "explore-photos"),
        most: 40_000_000
    )
    nonisolated private static let maxBytes = 6_000_000
    nonisolated private static let door = PhotoDoor()

    @concurrent private static func namesKept() async -> Set<String> {
        files.names()
    }

    nonisolated private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.allowsConstrainedNetworkAccess = false // (Low Data Mode)
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.httpMaximumConnectionsPerHost = 2
        // (Wikimedia wants to know which program asks)
        c
            .httpAdditionalHeaders =
            [
                "User-Agent": "Santiago-iOS/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1")"
            ]
        return URLSession(configuration: c)
    }()

    @concurrent private static func file(_ photo: ExplorePhoto, _ pixels: CGSize) async -> URL? {
        if photo.isBundled { return resource(photo.file) }
        // (most are 3:2, and a tall card shows only the middle of one)
        guard let address = photo.address(width: Int(max(pixels.width, pixels.height * 1.5) * 0.8)) else { return nil }
        let right = Int(address.lastPathComponent.prefix { $0 != "p" }) ?? 0, era = files.era
        if let file = files.find(photo.file, width: right) { return file }
        let loaded: URL? = await door.pass(photo.file) {
            // (the one before may have been for the same photo)
            if let file = files.find(photo.file, width: right) { return file }
            let data = try? await session.data(
                of: address,
                upTo: maxBytes,
                kind: "image/",
                follows: ExplorePhoto.isWikimedia
            ) { r in
                if [429, 503]
                    .contains(r.statusCode) { await wait(PhotoDoor.pause(r.value(forHTTPHeaderField: "Retry-After"))) }
            }
            // (an error's page is no photo)
            guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil), PhotoCrop.canBeMade(source),
                  let kept = files.keep(
                      data,
                      photo.file,
                      width: right,
                      era: era
                  ) else { return nil }
            if !kept.gone.isEmpty { await shared.gone(kept.gone) }
            return kept.file
        }
        return loaded ?? files.find(photo.file, width: right, orSmaller: true)
    }

    /// Nobody asks for so long, and then all that is on the screen once more.
    nonisolated private static func wait(_ pause: Duration) async {
        await door.close(for: pause)
        Task {
            try? await Task.sleep(for: pause + .seconds(1))
            await shared.retry()
        }
    }
}
