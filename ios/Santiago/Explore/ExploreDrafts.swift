#if DEBUG
import SwiftUI

/// Three compositions of the new Explore page, for pictures to choose from; the one that is chosen becomes `ExplorePage`, and this file goes.
/// `dev.sh shot explore-draft:cover out.png -- -santiago.explore-drafts <folder>` (`posters`, `film`). The folder has the photos and
/// `drafts.json`: what stands on them is written there, not worked out.
enum ExploreDraft: String {
    case cover, posters, film

    static let shown = DebugScene.requested.flatMap { $0.name == "explore-draft" ? ExploreDraft(rawValue: $0.argument) ?? .cover : nil }
    static let scenes: [String: DebugScene.Run] = [
        "explore-draft": { app, _ in app.page = .explore },
    ]

    struct Card: Decodable, Identifiable {
        var file: String, name: String
        var line = "", leave = "", there = ""
        /// What every crop keeps in sight, 0…1 from the upper left.
        var focus = [0.5, 0.5]
        /// "#33424F", dark: the photo's own shade.
        var shade = "#1C2A33"
        /// How much of it has to lie over the photo for white words to be read (4.5 : 1 over its brightest part there).
        var need = 0.6
        var id: String { name + file }

        enum Keys: String, CodingKey { case file, name, line, leave, there, focus, shade, need }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            (file, name) = (try c.decode(String.self, forKey: .file), try c.decode(String.self, forKey: .name))
            line = try c.decodeIfPresent(String.self, forKey: .line) ?? ""
            leave = try c.decodeIfPresent(String.self, forKey: .leave) ?? ""
            there = try c.decodeIfPresent(String.self, forKey: .there) ?? ""
            focus = try c.decodeIfPresent([Double].self, forKey: .focus) ?? focus
            shade = try c.decodeIfPresent(String.self, forKey: .shade) ?? shade
            need = try c.decodeIfPresent(Double.self, forKey: .need) ?? need
        }

        var colour: Color {
            let v = Int(shade.dropFirst(), radix: 16) ?? 0
            return Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
        }
    }

    struct Content: Decodable { var today: [Card], activities: [Card], later: [Card] }

    /// `-santiago.explore-page 1`: the second suggestion in front.
    static var first: String? {
        let i = UserDefaults.standard.integer(forKey: "santiago.explore-page")
        return i > 0 && content.today.indices.contains(i) ? content.today[i].id : nil
    }

    static let folder = URL(filePath: UserDefaults.standard.string(forKey: "santiago.explore-drafts") ?? "/nowhere")
    static let content = (try? Data(contentsOf: folder.appending(path: "drafts.json"))).flatMap { try? JSONDecoder().decode(Content.self, from: $0) } ?? Content(today: [], activities: [], later: [])
    private static var images: [String: UIImage] = [:]
    static func image(_ file: String) -> UIImage? {
        if let i = images[file] { return i }
        let i = UIImage(contentsOfFile: folder.appending(path: file).path(percentEncoded: false))
        images[file] = i
        return i
    }
}

struct ExploreDraftPage: View {
    let draft: ExploreDraft

    var body: some View {
        switch draft {
        case .cover: CoverDraft()
        case .posters: PostersDraft()
        case .film: FilmDraft()
        }
    }
}

// MARK: The photo and what stands on it

/// A photo that fills its place and keeps its focus in sight, and on its foot the words. Just above them it gets soft and sinks into its
/// own dark colour, as much as white needs on this photo and no more.
private struct DraftPoster<Words: View>: View {
    let card: ExploreDraft.Card
    /// The photo goes slower than its words.
    var isParallax = false
    @ViewBuilder let words: Words
    @State private var wordsHeight = 0.0

    var body: some View {
        GeometryReader { g in
            if let image = ExploreDraft.image(card.file) {
                // (from a little above the words, full where they begin)
                let top = max(0, 1 - wordsHeight / g.size.height - 0.15), full = min(0.98, max(top + 0.02, 1 - (wordsHeight - 4) / g.size.height))
                ZStack {
                    fitted(image, g.size)
                    fitted(image, g.size).blur(radius: g.size.height / 80, opaque: true).mask { ramp(.black, (top + full) / 2, min(0.99, full + 0.04), 1, 1) }
                    ramp(card.colour, top, full, card.need, min(0.96, card.need + 0.18))
                }
                .visualEffect { [isParallax] view, g in view.offset(x: isParallax ? -g.frame(in: .scrollView).minX * 0.35 : 0) }
            } else { card.colour }
        }
        .clipped()
        .accessibilityHidden(true)
        .overlay(alignment: .bottomLeading) { words.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wordsHeight = $0 } }
    }

    private func ramp(_ colour: Color, _ top: Double, _ full: Double, _ atFull: Double, _ atEnd: Double) -> LinearGradient {
        let soft = (0...8).map { i in
            let t = Double(i) / 8
            return Gradient.Stop(color: colour.opacity(t * t * (3 - 2 * t) * atFull), location: top + (full - top) * t)
        }
        return LinearGradient(stops: soft + [.init(color: colour.opacity(atEnd), location: 1)], startPoint: .top, endPoint: .bottom)
    }

    private func fitted(_ image: UIImage, _ size: CGSize) -> some View {
        let scale = max(size.width / image.size.width, size.height / image.size.height)
        let w = image.size.width * scale, h = image.size.height * scale
        func place(_ whole: CGFloat, _ part: CGFloat, _ focus: Double) -> CGFloat { min(0, max(part - whole, part / 2 - whole * focus)) }
        return Image(uiImage: image).resizable().frame(width: w, height: h)
            .offset(x: place(w, size.width, card.focus[0]), y: place(h, size.height, card.focus[1]))
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
    }
}

/// Name, one line, and on glass when to leave and how long it takes.
private struct DraftWords: View {
    let card: ExploreDraft.Card
    var size = 46.0
    @ScaledMetric(relativeTo: .largeTitle) private var scale = 1.0
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: card.name).font(.system(size: size * min(scale, 1.35), weight: .bold)).tracking(-0.6).lineLimit(3).minimumScaleFactor(0.55).lineSpacing(-4)
            if !card.line.isEmpty { Text(verbatim: card.line).font(size > 40 ? .title3 : .body).lineLimit(typeSize.isAccessibilitySize ? 4 : 3) }
            if !card.leave.isEmpty { DraftPromise(card: card).padding(.top, 8) }
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DraftPromise: View {
    let card: ExploreDraft.Card
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize >= .xxxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        layout {
            Text(verbatim: card.leave).fontWeight(.semibold)
            if !card.there.isEmpty { Text(verbatim: card.there).opacity(0.86) }
        }
        .font(.body).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        .foregroundStyle(.white)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .environment(\.colorScheme, .dark)
    }
}

/// One word on a photo.
private struct DraftTile: View {
    let card: ExploreDraft.Card
    let height: Double

    var body: some View {
        DraftPoster(card: card) { Text(verbatim: card.name).font(.title2.bold()).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.7).padding(16) }
            .frame(height: height)
            .clipShape(.rect(cornerRadius: 26, style: .continuous))
    }
}

private struct DraftHeading: View {
    let text: String
    var body: some View { Text(verbatim: text).font(.title.bold()).padding(.horizontal, 20).accessibilityAddTraits(.isHeader) }
}

/// Large cards one swipes through.
private struct DraftRow: View {
    let cards: [ExploreDraft.Card]
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(cards) { c in
                    DraftPoster(card: c) { DraftWords(card: c, size: 30).padding(18) }.frame(width: 300, height: 410)
                        .clipShape(.rect(cornerRadius: 30, style: .continuous))
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
    }
}

/// Two columns of unequal photos, one wide at the end.
private struct DraftMosaic: View {
    let cards: [ExploreDraft.Card]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 12) { ForEach(cards) { DraftTile(card: $0, height: 220) } }.padding(.horizontal, 20)
        } else {
            HStack(alignment: .top, spacing: 12) {
                column([(0, 270), (2, 200)])
                column([(1, 200), (3, 270)])
            }
            .padding(.horizontal, 20)
        }
    }

    private func column(_ list: [(Int, Double)]) -> some View {
        VStack(spacing: 12) { ForEach(list.filter { cards.indices.contains($0.0) }, id: \.0) { i, h in DraftTile(card: cards[i], height: h) } }
    }
}

private struct DraftScreen<Content: View>: View {
    var hidesTop = true
    @ViewBuilder let content: (CGSize, EdgeInsets) -> Content
    @Environment(AppModel.self) private var app

    var body: some View {
        GeometryReader { g in
            ScrollView { content(g.size, g.safeAreaInsets).padding(.bottom, 24) }
                .sceneScroll()
                .softEdges()
                .scrollEdgeEffectHidden(hidesTop, for: .top)
                .scrollEdgeEffectHidden(true, for: .bottom)
                .safeAreaBar(edge: .bottom, spacing: 0) { BarRoom(height: ShellSize.tabs + ShellSize.gap + app.stripHeight - app.footInset) }
        }
        // (over dark photos the system's own edge turns grey, and the tabs with it: more of the page's colour)
        .overlay(alignment: .bottom) {
            let span = EdgeReach.foot(tabs: ShellSize.tabs, gap: ShellSize.gap, strip: app.stripHeight)
            LinearGradient(stops: (0...12).map { .init(color: Palette.sheet.opacity(span.share(at: span.end * (1 - Double($0) / 12)) * 0.95), location: Double($0) / 12) }, startPoint: .top, endPoint: .bottom)
                .frame(height: span.end).frame(maxHeight: .infinity, alignment: .bottom).ignoresSafeArea().allowsHitTesting(false)
        }
    }
}

// MARK: 1 · The cover: one photo from edge to edge, the next ones beside it

private struct CoverDraft: View {
    @State private var page: String?
    /// The large photo is still under the clock.
    @State private var isUnderClock = true
    @Environment(\.dynamicTypeSize) private var typeSize
    private let c = ExploreDraft.content

    var body: some View {
        DraftScreen(hidesTop: isUnderClock) { size, safe in
            let height = (size.height + safe.top + safe.bottom) * (typeSize.isAccessibilitySize ? 0.9 : 0.66)
            VStack(alignment: .leading, spacing: 40) {
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(c.today) { card in
                            DraftPoster(card: card, isParallax: true) { DraftWords(card: card).padding(.horizontal, 20).padding(.bottom, 44) }
                                .frame(width: size.width, height: height)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollIndicators(.hidden)
                .scrollPosition(id: $page)
                .overlay(alignment: .bottom) { dots.padding(.bottom, 20) }
                .task { if let first = ExploreDraft.first { page = first } }
                .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY > 70 } action: { isUnderClock = $0 }
                DraftMosaic(cards: c.activities)
                VStack(alignment: .leading, spacing: 14) {
                    DraftHeading(text: "For the weekend")
                    DraftRow(cards: c.later)
                }
            }
            .padding(.top, -safe.top)
        }
        .background { WhiteClock(isOn: isUnderClock) }
    }

    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(Array(c.today.enumerated()), id: \.offset) { i, card in Circle().fill(.white.opacity(card.id == (page ?? c.today.first?.id) ? 1 : 0.45)).frame(width: 6, height: 6) }
        }
        .accessibilityHidden(true)
    }
}

// MARK: 2 · The posters: large cards on the page's own ground

private struct PostersDraft: View {
    private let c = ExploreDraft.content

    var body: some View {
        DraftScreen(hidesTop: false) { size, safe in
            let width = size.width - 56, height = min(width * 1.42, (size.height + safe.top + safe.bottom) * 0.62)
            VStack(alignment: .leading, spacing: 40) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(verbatim: "Today").font(.system(size: 40, weight: .bold)).padding(.horizontal, 20)
                    ScrollView(.horizontal) {
                        HStack(spacing: 12) {
                            ForEach(c.today) { card in
                                DraftPoster(card: card) { DraftWords(card: card, size: 40).padding(20) }.frame(width: width, height: height)
                                    .clipShape(.rect(cornerRadius: 36, style: .continuous))
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .contentMargins(.horizontal, 20, for: .scrollContent)
                    .scrollTargetBehavior(.viewAligned)
                    .scrollIndicators(.hidden)
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 12) { ForEach(c.activities) { DraftTile(card: $0, height: 230).frame(width: 164) } }
                }
                .contentMargins(.horizontal, 20, for: .scrollContent)
                .scrollIndicators(.hidden)
                VStack(alignment: .leading, spacing: 14) {
                    DraftHeading(text: "For the weekend")
                    DraftRow(cards: c.later)
                }
            }
            .padding(.top, RoundGlassButton.size + 18)
        }
    }
}

// MARK: 3 · The film: every suggestion fills the screen, one after the other

private struct FilmDraft: View {
    private let c = ExploreDraft.content
    @Environment(AppModel.self) private var app

    var body: some View {
        GeometryReader { g in
            let height = g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom
            let foot = ShellSize.tabs + ShellSize.gap + app.stripHeight + 24
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(c.today + c.later) { card in
                        DraftPoster(card: card) { DraftWords(card: card, size: 54).padding(.horizontal, 20).padding(.bottom, foot) }.frame(height: height)
                    }
                    VStack(spacing: 0) {
                        ForEach(c.activities) { card in
                            DraftPoster(card: card) { Text(verbatim: card.name).font(.largeTitle.bold()).foregroundStyle(.white).padding(20) }.frame(height: height / Double(max(1, c.activities.count)))
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .sceneScroll()
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollEdgeEffectHidden(true, for: .all)
            .ignoresSafeArea()
        }
    }
}
#endif
