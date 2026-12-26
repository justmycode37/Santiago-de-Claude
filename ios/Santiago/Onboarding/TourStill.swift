import SwiftUI

/// Pictures out of the tour's film, light and dark: its first one, over the film until that is there, and the strongest of each shot, for the pages where it
/// rests and for whoever wants nothing to move (`scripts/tour-film.sh` makes them with it). And the photo on the page about Explore.
enum TourStill {
    static func name(_ shot: TourShot, isDark: Bool) -> String { shot.rawValue + (isDark ? "-dark" : "-light") }
    static func first(isDark: Bool) -> String { "first" + (isDark ? "-dark" : "-light") }
    /// The beginning of the first shot, where the train is still small and leaves room for words above it.
    static func platform(isDark: Bool) -> String { "platform" + (isDark ? "-dark" : "-light") }

    /// The last few, each some megabytes.
    private static var kept: [(name: String, image: UIImage)] = []
    private static let most = 3
    static func image(_ name: String) -> UIImage? { kept.first { $0.name == name }?.image }

    /// Decoded beside the main thread, for a page that comes soon.
    @discardableResult static func load(_ name: String) async -> UIImage? {
        if let image = image(name) { return image }
        guard let file = Bundle.main.url(forResource: "tour-\(name)", withExtension: "heic"), let image = await decoded(file) else { return nil }
        if Self.image(name) == nil { kept = kept.suffix(most - 1) + [(name, image)] }
        return image
    }
    @concurrent private static func decoded(_ file: URL) async -> UIImage? { UIImage(contentsOfFile: file.path(percentEncoded: false))?.preparingForDisplay() }

    /// The tour is over.
    static func forget() { kept = [] }
}

/// A picture of the tour, all over the screen.
struct TourPicture: View {
    let name: String
    @State private var image: UIImage?

    init(_ name: String) {
        self.name = name
        _image = State(initialValue: TourStill.image(name))
    }

    var body: some View {
        Color.clear
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) } }
            .clipped()
            .accessibilityHidden(true)
            .task(id: name) {
                let now = await TourStill.load(name)
                withAnimation(.easeOut(duration: 0.2)) { image = now }
            }
    }
}
