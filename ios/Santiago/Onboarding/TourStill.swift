import SwiftUI

/// The tour's pictures: of the app's own map, made by the app itself (scene `tour-stills`), light and dark. `town` is over the map from the first frame until that
/// is there; all of them are the whole film with Reduce Motion, without a network and in Low Data Mode.
enum TourStill: String, CaseIterable {
    case town, station, ride

    static func file(_ name: String) -> URL? { Bundle.main.url(forResource: "tour-\(name)", withExtension: "heic") }

    private static var kept: [String: UIImage] = [:]
    static func image(_ name: String) -> UIImage? { kept[name] }

    /// Decoded beside the main thread, for a page that comes soon.
    static func load(_ name: String) async -> UIImage? {
        if let image = kept[name] { return image }
        guard let file = file(name), let image = await Self.decoded(file) else { return nil }
        kept[name] = image
        return image
    }
    @concurrent private static func decoded(_ file: URL) async -> UIImage? { UIImage(contentsOfFile: file.path(percentEncoded: false))?.preparingForDisplay() }

    /// The tour is over: they are some megabytes each.
    static func forget() { kept = [:] }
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
