import SwiftUI

/// A photo that fills its place with its focus in sight, and white words on it. Behind them, and only there, it sinks into a deep colour of
/// its own (`PhotoShade`), as far as white needs on this very photo.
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
    @ViewBuilder let words: Words

    @Environment(\.displayScale) private var scale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var size = CGSize.zero
    @State private var wordsHeight: CGFloat = 0
    @State private var shown: Shown?
    private let gallery = ExploreGallery.shared

    /// A picture with the shades worked out for it.
    private struct Shown {
        var file: String
        var picture: PhotoPicture
        var words = PhotoShade.none, clock = PhotoShade.none
    }

    private struct Wanted: Equatable {
        var file: String?
        var size: CGSize
        var words: CGFloat
        var isStrong: Bool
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
            .task(id: Wanted(file: photo?.file, size: size, words: wordsHeight, isStrong: contrast == .increased)) { await show() }
    }

    private func show() async {
        guard let photo, size.width > 1, size.height > 1 else { return }
        let size = size, area = area, clock = clock, contrast = contrast == .increased ? PhotoShade.strong : PhotoShade.words
        if shown?.file != photo.file, let soon = gallery.ready(photo, in: size, scale: scale) {
            let shades = await Self.shades(soon, size, area, clock, contrast)
            guard !Task.isCancelled else { return }
            withAnimation(shown == nil || still ? nil : .easeInOut(duration: 0.5)) { shown = Shown(file: photo.file, picture: soon, words: shades.words, clock: shades.clock) }
        }
        guard let picture = await gallery.picture(photo, in: size, scale: scale), !Task.isCancelled else { return }
        let shades = await Self.shades(picture, size, area, clock, contrast)
        guard !Task.isCancelled else { return }
        withAnimation(shown?.file == photo.file ? nil : .easeInOut(duration: still ? 0.2 : 0.5)) { shown = Shown(file: photo.file, picture: picture, words: shades.words, clock: shades.clock) }
    }

    /// Where the words are.
    private var area: CGRect { CGRect(x: 0, y: edge == .bottom ? size.height - wordsHeight : 0, width: size.width, height: wordsHeight) }

    @concurrent private static func shades(_ p: PhotoPicture, _ size: CGSize, _ area: CGRect, _ clock: CGFloat, _ contrast: Double) async -> (words: PhotoShade, clock: PhotoShade) {
        func needed(_ r: CGRect, _ c: Double) -> PhotoShade {
            guard r.height > 0 else { return .none }
            return PhotoShade.needed(p.ground.pixels(in: PhotoCrop.part(of: p.size, focus: CGPoint(x: 0.5, y: 0.5), in: size, under: r)), hue: p.ground.hue, contrast: c)
        }
        return (needed(area, contrast), needed(CGRect(x: 0, y: 0, width: size.width, height: clock), PhotoShade.signs))
    }

    // MARK: Drawing

    private var look: some View {
        ZStack {
            tone
            if let shown {
                ZStack {
                    Image(decorative: shown.picture.image, scale: 1).resizable().scaledToFill().frame(width: size.width, height: size.height).clipped()
                    ramp(shown.words).blendMode(.multiply)
                    if clock > 0, shown.clock != .none { top(shown.clock).blendMode(.multiply) }
                }
                .compositingGroup()
                .id(shown.file)
                .transition(.opacity)
            }
        }
    }

    /// Dark at the top of the screen, whatever part of the photo is there just now. (What lies under the clock at rest has its own shade.)
    private var passing: some View {
        let height: CGFloat = 96
        return LinearGradient(stops: (0...8).map { .init(color: .black.opacity(0.62 * EdgeReach.part(1 - Double($0) / 8, from: 0, to: 0.7)), location: Double($0) / 8) }, startPoint: .top, endPoint: .bottom)
            .frame(height: height)
            .visualEffect { [rests = clock > 0] view, g in
                let y = g.frame(in: .global).minY
                return view.opacity(rests ? min(1, max(0, -y / 60)) : y < height ? 1 : 0).offset(y: -y)
            }
    }

    /// Its colour until it is there, dark enough for the words.
    private var tone: Color {
        let p = photo.map(\.pixel) ?? PhotoGround.Pixel(red: 0.3, green: 0.36, blue: 0.4), ground = PhotoGround(width: 1, height: 1, pixels: [p])
        let s = PhotoShade.needed([p], hue: ground.hue, contrast: contrast == .increased ? PhotoShade.strong : PhotoShade.words)
        return Color(red: p.red * s.red, green: p.green * s.green, blue: p.blue * s.blue)
    }

    /// Nothing of it further up, all of it from the first line of the words on.
    private func ramp(_ shade: PhotoShade) -> LinearGradient {
        let h = max(1, size.height), full = min(1, wordsHeight / h), soft = min(1 - full, 0.24)
        let stops = (0...8).map { i in
            let t = Double(i) / 8
            return Gradient.Stop(color: Self.colour(shade, EdgeReach.part(1 - t, from: 0, to: 1)), location: full + soft * t)
        }
        let all = [.init(color: Self.colour(shade, 1), location: 0)] + stops
        return edge == .bottom ? LinearGradient(stops: all, startPoint: .bottom, endPoint: .top) : LinearGradient(stops: all, startPoint: .top, endPoint: .bottom)
    }

    private func top(_ shade: PhotoShade) -> LinearGradient {
        let full = min(0.5, clock * 0.8 / max(1, size.height)), end = min(1, full * 2.8)
        return LinearGradient(stops: [.init(color: Self.colour(shade, 1), location: 0)] + (0...6).map { i in
            let t = Double(i) / 6
            return .init(color: Self.colour(shade, EdgeReach.part(1 - t, from: 0, to: 1)), location: full + (end - full) * t)
        }, startPoint: .top, endPoint: .bottom)
    }

    private static func colour(_ s: PhotoShade, _ share: Double) -> Color {
        Color(red: 1 - (1 - s.red) * share, green: 1 - (1 - s.green) * share, blue: 1 - (1 - s.blue) * share)
    }
}

extension View {
    /// Words on a photo go before they come under the clock; the photo goes on there alone.
    func goesUnderClock() -> some View {
        visualEffect { view, g in view.opacity(EdgeReach.part(g.frame(in: .global).midY, from: 48, to: 92)) }
    }
}
