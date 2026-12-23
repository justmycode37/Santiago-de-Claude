import ImageIO
import SwiftUI

/// The photos and logos of places: loaded once, decoded off the main actor at the size they are shown in, kept in memory only: which
/// places you looked at is nowhere on the device but in the search history.
nonisolated enum PlaceImages {
    static let maxBytes = 12_000_000

    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 40_000_000
        return c
    }()
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: c)
    }()

    private static func key(_ url: URL, _ pixels: Int) -> NSString { "\(pixels) \(url.absoluteString)" as NSString }

    static func cached(_ url: URL, pixels: Int) -> UIImage? { cache.object(forKey: key(url, pixels)) }

    static func forget() { cache.removeAllObjects() }

    /// The file, given up as soon as it is known to be too large.
    private static func data(of url: URL) async throws -> Data? {
        let (bytes, answer) = try await session.bytes(from: url)
        guard (answer as? HTTPURLResponse)?.statusCode == 200, answer.expectedContentLength <= maxBytes else { bytes.task.cancel(); return nil }
        var data = Data()
        data.reserveCapacity(max(Int(answer.expectedContentLength), 64_000))
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxBytes { bytes.task.cancel(); return nil }
        }
        return data
    }

    /// The picture, at most `pixels` on its longer side; nil when it cannot be had or is not one.
    @concurrent static func load(_ url: URL, pixels: Int) async -> UIImage? {
        if let kept = cached(url, pixels: pixels) { return kept }
        guard url.scheme == "https", let data = try? await data(of: url), !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
              ] as CFDictionary) else { return nil }
        let picture = UIImage(cgImage: image)
        cache.setObject(picture, forKey: key(url, pixels), cost: image.bytesPerRow * image.height)
        return picture
    }
}

/// A picture from the network with something in its place until it is there, and if it never comes.
struct PlaceImage<Content: View, Placeholder: View>: View {
    let url: URL
    /// The longer side it is shown at, in points.
    let points: CGFloat
    @ViewBuilder var content: (Image) -> Content
    @ViewBuilder var placeholder: (_ failed: Bool) -> Placeholder

    @Environment(\.displayScale) private var scale
    @State private var shown: (url: URL, image: UIImage)?
    @State private var failed = false

    private var pixels: Int { Int(points * scale) }
    private var image: UIImage? { shown?.url == url ? shown?.image : PlaceImages.cached(url, pixels: pixels) }

    var body: some View {
        Group {
            if let image { content(Image(uiImage: image)) } else { placeholder(failed) }
        }
        .task(id: url) {
            if shown?.url == url { return }
            failed = false
            let picture = await PlaceImages.load(url, pixels: pixels)
            if Task.isCancelled { return }
            if let picture { shown = (url, picture) } else { failed = true }
        }
    }
}

/// A place's photo (or its brand's logo) as a small square at the end of a row; nothing takes its place when it does not load.
struct PlaceThumbnail: View {
    let url: URL
    var isLogo = false
    var size: CGFloat = 52

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 10, style: .continuous) }

    var body: some View {
        PlaceImage(url: url, points: size) { image in
            image.resizable().aspectRatio(contentMode: isLogo ? .fit : .fill)
                .padding(isLogo ? 6 : 0)
                .frame(width: size, height: size)
                .background(isLogo ? AnyShapeStyle(Color.white) : AnyShapeStyle(.fill.tertiary)) // (logos are drawn for white)
                .clipShape(shape)
                .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
        } placeholder: { failed in
            if !failed { shape.fill(.fill.quaternary).frame(width: size, height: size) }
        }
        .accessibilityHidden(true)
    }
}
