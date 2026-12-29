import Foundation
import ImageIO
import os

/// Whether a picture from the network may be decoded: a short file can hold a picture far larger than any photo. Its width and height are read
/// from its head, nothing is decoded for it.
nonisolated enum PictureSize {
    /// Pixels in all: cameras make 12 to 61 million.
    static let most = 100_000_000

    /// Nil when the file does not say how large its picture is.
    static func stated(_ source: CGImageSource) -> (width: Int, height: Int)? {
        let said = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        guard let width = said?[kCGImagePropertyPixelWidth] as? Int,
              let height = said?[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }

    /// - Parameter most: fewer for whoever has many at once (Explore's: `PhotoCrop.most`)
    static func isSane(width: Int, height: Int,
                       most: Int = most) -> Bool
    {
        width > 0 && height > 0 && width <= most / height
    }
}

/// The addresses of pictures that are too large, so that none is fetched again while the app runs. In memory only, the oldest go first.
nonisolated final class RefusedPictures: Sendable {
    static let most = 300
    private let urls = OSAllocatedUnfairLock(initialState: [URL]())

    func has(_ url: URL) -> Bool {
        urls.withLock { $0.contains(url) }
    }

    func add(_ url: URL) {
        urls.withLock {
            guard !$0.contains(url) else { return }
            if $0.count >= Self.most { $0.removeFirst() }
            $0.append(url)
        }
    }

    func forget() {
        urls.withLock { $0.removeAll() }
    }
}
