import CoreImage
import ImageIO
import SwiftUI

/// Pictures out of the tour's film, light and dark (`TourPhoto`): over the film until that is there, for the pages where it rests, for the way from one shot into the next
/// and for whoever wants nothing to move (`scripts/tour-film.sh` makes them with it).
enum TourStill {
    static func name(_ photo: TourPhoto, isDark: Bool) -> String {
        photo.rawValue + (isDark ? "-dark" : "-light")
    }

    nonisolated enum Size: Sendable {
        case whole
        /// For a picture on a card.
        case small
        /// Out of focus: what lies behind a page on which one reads or chooses.
        case soft
    }

    /// The last few, the whole ones some megabytes each.
    private static var kept: [(name: String, size: Size, image: UIImage)] = []
    private static let most = 7
    static func image(_ name: String,
                      _ size: Size = .whole) -> UIImage?
    {
        kept.first { $0.name == name && $0.size == size }?.image
    }

    /// Decoded beside the main thread, for a page that comes soon.
    @discardableResult static func load(_ name: String, _ size: Size = .whole) async -> UIImage? {
        if let image = image(name, size) { return image }
        guard let file = Bundle.main.url(forResource: "tour-\(name)", withExtension: "heic"), let image = await decoded(
            file,
            size
        ) else { return nil }
        guard self.image(name, size) == nil else { return image }
        // (of the whole ones no more than three)
        if size == .whole, kept.count(where: { $0.size == .whole }) >= 3,
           let old = kept.firstIndex(where: { $0.size == .whole }) { kept.remove(at: old) }
        kept = kept.suffix(most - 1) + [(name, size, image)]
        return image
    }

    @concurrent private static func decoded(_ file: URL, _ size: Size) async -> UIImage? {
        if size == .whole { return UIImage(contentsOfFile: file.path(percentEncoded: false))?.preparingForDisplay() }
        let most = size == .small ? 900 : 320
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: most
        ]
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(
                  source,
                  0,
                  options as CFDictionary
              ) else { return nil }
        if size == .small { return UIImage(cgImage: small) }
        // (a small picture blurred and drawn large is as soft as the large one blurred, and costs nothing while the pages move)
        let image = CIImage(cgImage: small), all = image.extent
        let soft = image.clampedToExtent().applyingGaussianBlur(sigma: 13).applyingFilter(
            "CIColorControls",
            parameters: [kCIInputSaturationKey: 1.25]
        ).cropped(to: all)
        return CIContext().createCGImage(soft, from: all).map { UIImage(cgImage: $0) }
    }

    /// The tour is over.
    static func forget() {
        kept = []
    }
}

/// A picture of the tour, as large as its place.
struct TourPicture: View {
    let name: String
    let size: TourStill.Size
    @State private var image: UIImage?

    init(_ name: String, _ size: TourStill.Size = .whole) {
        (self.name, self.size) = (name, size)
        _image = State(initialValue: TourStill.image(name, size))
    }

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().interpolation(.high).scaledToFill().transition(.opacity)
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: name) {
                let now = await TourStill.load(name, size)
                withAnimation(.easeOut(duration: 0.2)) { image = now }
            }
    }
}
