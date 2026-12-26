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
    private static let refused = RefusedPictures()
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

    static func forget() {
        cache.removeAllObjects()
        refused.forget()
    }

    /// The picture, at most `pixels` on its longer side; nil when it cannot be had or is not one.
    @concurrent static func load(_ url: URL, pixels: Int) async -> UIImage? {
        if let kept = cached(url, pixels: pixels) { return kept }
        if refused.has(url) { return nil }
        guard url.scheme == "https", let data = try? await session.data(of: url, upTo: maxBytes), !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let size = PictureSize.stated(source) else { return nil }
        guard PictureSize.isSane(width: size.width, height: size.height) else {
            refused.add(url)
            return nil
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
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

/// A place's photo (or its brand's logo) as a small square in a row; `without` is in its place when it does not load.
struct PlaceThumbnail<Without: View>: View {
    let url: URL
    var isLogo = false
    var size: CGFloat = 48
    var corner: CGFloat = 10
    /// Round a logo, which is drawn for white.
    var margin: CGFloat = 5
    @ViewBuilder var without: Without

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: corner, style: .circular) }

    var body: some View {
        PlaceImage(url: url, points: size) { image in
            image.resizable().aspectRatio(contentMode: isLogo ? .fit : .fill)
                .padding(isLogo ? margin : 0)
                .frame(width: size, height: size)
                .background(isLogo ? .white : Palette.pressed)
                .clipShape(shape)
                .overlay { if isLogo { shape.strokeBorder(Palette.pressed, lineWidth: 1) } }
        } placeholder: { failed in
            if failed { without } else { shape.fill(Palette.pressed).frame(width: size, height: size) }
        }
        .accessibilityHidden(true)
    }
}
