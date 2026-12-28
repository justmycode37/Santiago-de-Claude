import SwiftUI

/// A photo that fills its place with its focus in sight, and white words on it. Behind them, and only there, it sinks into a deep colour of
/// its own (`PhotoShade`), as far as white needs on this very photo. All of that is made into its picture beside the main thread (`PhotoFinish`).
struct PhotoPoster<Words: View>: View {
    let photo: ExplorePhoto?
    /// The place's own, to be loaded: that is done here, as soon as this is on the screen or the next to come.
    var next: ExplorePhoto?
    /// Without a photo it is a plain card in the tone of this one.
    var tone: ExplorePhoto?
    /// Without any it has the colour of its kind, and until there is a photo the kind's symbol.
    var look: PlainLook?
    /// The one the page opens with: made before anybody looks (`PhotoStage`).
    var isFirst = false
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
    @State private var isNear = false
    private let gallery = ExploreGallery.shared

    private struct Shown {
        var file: String
        var image: FinishedPhoto
        /// The new one lies over the last.
        var turn: Int
    }

    private struct Ask: Equatable {
        var file: String?
        var isNear: Bool
        var size: CGSize
        var turn: Int
    }

    /// All its picture depends on.
    private struct Wanted: Equatable, Sendable {
        var file: String?
        var isMade: Bool
        var size: CGSize
        var words: CGFloat
        var isFromTop: Bool
        var clock: CGFloat
        var contrast: Double
        var end: PhotoFinish.End?
    }

    private var wanted: Wanted {
        Wanted(
            file: photo?.file,
            isMade: gallery.stage.makes(first: isFirst),
            size: size,
            words: wordsHeight,
            isFromTop: edge == .top,
            clock: clock,
            contrast: contrast == .increased ? PhotoShade.strong : PhotoShade.words,
            end: softEnd > 0 ? PhotoFinish.End(length: softEnd, page: Self.page(scheme), isBlurred: !isPlain) : nil
        )
    }

    var body: some View {
        Color.clear
            .overlay { picture.visualEffect { [isParallax, still] view, g in
                view.offset(x: isParallax && !still ? -g.frame(in: .scrollView).minX * 0.35 : 0)
            } }
            .overlay(alignment: .top) { if meetsClock { passing } }
            .clipped()
            .accessibilityHidden(true)
            .overlay(alignment: edge == .bottom ? .bottomLeading : .topLeading) {
                // (without words there is nothing to measure: it would be as large as the photo, and all of that dark)
                if Words.self != EmptyView
                    .self
                {
                    words.onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { wordsHeight = $0 }
                }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onGeometryChange(for: Bool.self) { Self.isNear($0) } action: { isNear = $0 }
            .task(id: wanted) { await show() }
            .task(id: Ask(
                file: next?.file,
                isNear: next != nil && isNear && gallery.stage.makes(first: isFirst),
                size: size,
                turn: gallery.shelf.turn
            )) { await load() }
    }

    /// On the screen, or beside or below it so near that it comes next.
    nonisolated private static func isNear(_ g: GeometryProxy) -> Bool {
        let y = g.frame(in: .global), seen = g.bounds(of: .scrollView)
        guard y.minY < 1100, y.maxY > -y.height else { return false }
        return seen.map { $0.maxX > -g.size.width + 1 && $0.minX < g.size.width * 2 - 1 } ?? true
    }

    /// Once it is there the gallery picks it, and it comes as `photo`.
    private func load() async {
        guard let next, isNear, size.width > 1, size.height > 1 else { return }
        // (not what is scrolled by)
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        _ = await gallery.picture(next, in: size, scale: scale, height: height)
    }

    private func show() async {
        let wanted = wanted
        guard wanted.isMade, let photo else { return shown = nil }
        guard size.width > 1, size.height > 1, Words.self == EmptyView.self || wordsHeight > 0 else { return }
        var soon: PhotoPicture?
        if shown?.file != photo.file, let ready = gallery.ready(photo, in: size, scale: scale, height: height),
           let image = await Self.finished(
               ready,
               wanted
           )
        {
            guard !Task.isCancelled else { return }
            change(to: image, of: photo)
            soon = ready
        }
        guard let picture = await gallery.picture(photo, in: size, scale: scale, height: height), picture !== soon,
              !Task.isCancelled, let image = await Self.finished(
                  picture,
                  wanted
              ), !Task.isCancelled else { return }
        change(to: image, of: photo)
    }

    /// Another photo comes softly over the last one; the same one in another size is simply there.
    private func change(to image: FinishedPhoto, of photo: ExplorePhoto) {
        let isSame = shown?.file == photo.file
        withAnimation(isSame ? nil : .easeInOut(duration: still ? 0.25 : photoFade)) { shown = Shown(
            file: photo.file,
            image: image,
            turn: (shown?.turn ?? 0) + (isSame ? 0 : 1)
        ) }
    }

    /// The page's colour in numbers.
    private static func page(_ scheme: ColorScheme) -> PhotoGround.Pixel {
        var e = EnvironmentValues()
        e.colorScheme = scheme
        let c = Palette.sheet.resolve(in: e)
        return PhotoGround.Pixel(red: Double(c.red), green: Double(c.green), blue: Double(c.blue))
    }

    /// (in the same line as they are decoded: ten at once would be 200 MB for a moment)
    private static func finished(_ p: PhotoPicture, _ w: Wanted) async -> FinishedPhoto? {
        await ExploreGallery.line.turn { PhotoFinish.of(
            p.ground,
            image: p.size,
            in: w.size,
            words: w.words,
            isFromTop: w.isFromTop,
            clock: w.clock,
            contrast: w.contrast,
            end: w.end
        ).made(of: p.image, in: w.size).map(FinishedPhoto.init) }
    }

    // MARK: Drawing

    private var picture: some View {
        ZStack {
            plain
            if let shown {
                Image(decorative: shown.image.image, scale: 1).resizable().scaledToFill().frame(
                    width: size.width,
                    height: size.height
                ).clipped()
                    .id(shown.turn)
                    // (the last one stays whole under it until it is covered: no colour shines through between them)
                    .transition(.asymmetric(
                        insertion: .opacity,
                        removal: .opacity.animation(.linear(duration: 0.1).delay(photoFade))
                    ))
                    .zIndex(Double(shown.turn))
            }
        }
    }

    /// Dark at the top of the screen, whatever part of the photo is there just now; not where it is the page already. (What lies under the
    /// clock at rest has its own shade.)
    private var passing: some View {
        let height: CGFloat = 96
        return LinearGradient(
            stops: (0 ... 8).map { .init(
                color: .black.opacity(0.62 * EdgeReach.part(1 - Double($0) / 8, from: 0, to: 0.7)),
                location: Double($0) / 8
            ) },
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .visualEffect { [rests = clock > 0, softEnd, whole = size.height] view, g in
            let y = g.frame(in: .global).minY, left = softEnd > 0 ? min(
                1,
                max(0, (y + whole - softEnd * 0.5 - 40) / 80)
            ) : 1
            return view.opacity((rests ? min(1, max(0, -y / 60)) : y < height ? 1 : 0) * left).offset(y: -y)
        }
    }

    /// Its colour until it is there, dark enough for the words, and a little darker further down.
    private var plain: some View {
        let p = (photo ?? tone).map(\.pixel) ?? look?.pixel ?? PhotoGround.Pixel(red: 0.3, green: 0.36, blue: 0.4),
            ground = PhotoGround(
                width: 1,
                height: 1,
                pixels: [p]
            )
        let s = PhotoShade.needed(
            [p],
            hue: ground.hue,
            contrast: contrast == .increased ? PhotoShade.strong : PhotoShade.words
        )
        func colour(_ by: Double) -> Color {
            Color(
                red: p.red * s.red * by,
                green: p.green * s.green * by,
                blue: p.blue * s.blue * by
            )
        }
        return LinearGradient(colors: [colour(1), colour(0.62)], startPoint: .top, endPoint: .bottom)
            .overlay(alignment: .topTrailing) { symbol }.overlay(alignment: .bottom) {
                if softEnd > 0 {
                    LinearGradient(
                        stops: (0 ... 12).map { .init(
                            color: Palette.sheet.opacity(PhotoFinish.Shade.eased(Double($0) / 11.5)),
                            location: Double($0) / 12
                        ) },
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: softEnd)
                }
            }
    }
}

private extension PhotoPoster {
    /// The kind's, in the corner over the words. (It goes with the ground: the photo comes over both.)
    @ViewBuilder var symbol: some View {
        let top: CGFloat = clock > 0 ? clock + 56 : 18
        if let look, photo == nil, wordsHeight > 0, let side = PlainLook.side(in: size, words: wordsHeight, top: top) {
            Image(systemName: ExploreData.Trip.symbol(look.kind)).resizable().scaledToFit().fontWeight(.ultraLight)
                .foregroundStyle(.white.opacity(0.3))
                .frame(width: side, height: side, alignment: .topTrailing).padding(.top, top).padding(.trailing, 20)
        }
    }
}

/// Seconds one photo takes to come over another.
private let photoFade = 0.7

extension View {
    /// Words on a photo go before they come under the clock; the photo goes on there alone.
    func goesUnderClock() -> some View {
        visualEffect { view, g in view.opacity(EdgeReach.part(g.frame(in: .global).midY, from: 48, to: 92)) }
    }
}
