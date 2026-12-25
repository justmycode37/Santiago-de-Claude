import SwiftUI

/// A photo that fills its place with its focus in sight, and white words on it. Behind them, and only there, it sinks into a deep colour of
/// its own (`PhotoShade`), as far as white needs on this very photo. All of that is made into its picture beside the main thread (`PhotoFinish`).
struct PhotoPoster<Words: View>: View {
    let photo: ExplorePhoto?
    /// Where the words stand.
    var edge: VerticalEdge = .bottom
    /// It goes slower than its words as one swipes.
    var isParallax = false
    /// So much of its top lies under the clock.
    var clock: CGFloat = 0
    /// It scrolls by under the clock, which is white then.
    var meetsClock = false
    /// The last points of it, in which it goes out of focus and over into the page. The words keep clear of them.
    var softEnd: CGFloat = 0
    /// How far down what one is to see comes to lie, 0…1.
    var height: CGFloat = 0.5
    @ViewBuilder let words: Words

    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityReduceTransparency) private var isPlain
    @State private var size = CGSize.zero
    @State private var wordsHeight: CGFloat = 0
    @State private var shown: Shown?
    private let gallery = ExploreGallery.shared

    private struct Shown {
        var file: String
        var image: CGImage
    }

    /// All its picture depends on.
    private struct Wanted: Equatable, Sendable {
        var file: String?
        var size: CGSize
        var words: CGFloat
        var isFromTop: Bool
        var clock: CGFloat
        var contrast: Double
        var end: PhotoFinish.End?
    }

    private var wanted: Wanted {
        Wanted(file: photo?.file, size: size, words: wordsHeight, isFromTop: edge == .top, clock: clock, contrast: contrast == .increased ? PhotoShade.strong : PhotoShade.words,
               end: softEnd > 0 ? PhotoFinish.End(length: softEnd, page: Self.page(scheme), isBlurred: !isPlain) : nil)
    }

    var body: some View {
        Color.clear
            .overlay { look.visualEffect { [isParallax, still] view, g in view.offset(x: isParallax && !still ? -g.frame(in: .scrollView).minX * 0.35 : 0) } }
            .overlay(alignment: .top) { if meetsClock { passing } }
            .clipped()
            .accessibilityHidden(true)
            .overlay(alignment: edge == .bottom ? .bottomLeading : .topLeading) {
                // (without words there is nothing to measure: it would be as large as the photo, and all of that dark)
                if Words.self != EmptyView.self { words.onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { wordsHeight = $0 } }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .task(id: wanted) { await show() }
    }

    private func show() async {
        guard let photo, size.width > 1, size.height > 1, Words.self == EmptyView.self || wordsHeight > 0 else { return }
        let wanted = wanted
        if shown?.file != photo.file, let soon = gallery.ready(photo, in: size, scale: scale, height: height), let image = await Self.finished(soon, wanted) {
            guard !Task.isCancelled else { return }
            withAnimation(shown == nil || still ? nil : .easeInOut(duration: 0.5)) { shown = Shown(file: photo.file, image: image) }
        }
        guard let picture = await gallery.picture(photo, in: size, scale: scale, height: height), !Task.isCancelled, let image = await Self.finished(picture, wanted), !Task.isCancelled else { return }
        withAnimation(shown?.file == photo.file ? nil : .easeInOut(duration: still ? 0.2 : 0.5)) { shown = Shown(file: photo.file, image: image) }
    }

    /// The page's colour in numbers.
    private static func page(_ scheme: ColorScheme) -> PhotoGround.Pixel {
        var e = EnvironmentValues()
        e.colorScheme = scheme
        let c = Palette.sheet.resolve(in: e)
        return PhotoGround.Pixel(red: Double(c.red), green: Double(c.green), blue: Double(c.blue))
    }

    @concurrent private static func finished(_ p: PhotoPicture, _ w: Wanted) async -> CGImage? {
        PhotoFinish.of(p.ground, image: p.size, in: w.size, words: w.words, isFromTop: w.isFromTop, clock: w.clock, contrast: w.contrast, end: w.end).made(of: p.image, in: w.size)
    }

    // MARK: Drawing

    private var look: some View {
        ZStack {
            tone
            if let shown {
                Image(decorative: shown.image, scale: 1).resizable().scaledToFill().frame(width: size.width, height: size.height).clipped()
                    .id(shown.file)
                    .transition(.opacity)
            }
        }
    }

    /// Dark at the top of the screen, whatever part of the photo is there just now; not where it is the page already. (What lies under the
    /// clock at rest has its own shade.)
    private var passing: some View {
        let height: CGFloat = 96
        return LinearGradient(stops: (0...8).map { .init(color: .black.opacity(0.62 * EdgeReach.part(1 - Double($0) / 8, from: 0, to: 0.7)), location: Double($0) / 8) }, startPoint: .top, endPoint: .bottom)
            .frame(height: height)
            .visualEffect { [rests = clock > 0, softEnd, whole = size.height] view, g in
                let y = g.frame(in: .global).minY, left = softEnd > 0 ? min(1, max(0, (y + whole - softEnd * 0.5 - 40) / 80)) : 1
                return view.opacity((rests ? min(1, max(0, -y / 60)) : y < height ? 1 : 0) * left).offset(y: -y)
            }
    }

    /// Its colour until it is there, dark enough for the words.
    private var tone: some View {
        let p = photo.map(\.pixel) ?? PhotoGround.Pixel(red: 0.3, green: 0.36, blue: 0.4), ground = PhotoGround(width: 1, height: 1, pixels: [p])
        let s = PhotoShade.needed([p], hue: ground.hue, contrast: contrast == .increased ? PhotoShade.strong : PhotoShade.words)
        return Color(red: p.red * s.red, green: p.green * s.green, blue: p.blue * s.blue).overlay(alignment: .bottom) {
            if softEnd > 0 {
                LinearGradient(stops: (0...12).map { .init(color: Palette.sheet.opacity(PhotoFinish.Shade.eased(Double($0) / 11.5)), location: Double($0) / 12) }, startPoint: .top, endPoint: .bottom)
                    .frame(height: softEnd)
            }
        }
    }
}

extension View {
    /// Words on a photo go before they come under the clock; the photo goes on there alone.
    func goesUnderClock() -> some View {
        visualEffect { view, g in view.opacity(EdgeReach.part(g.frame(in: .global).midY, from: 48, to: 92)) }
    }
}
