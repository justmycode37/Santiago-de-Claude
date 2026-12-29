import SwiftUI

/// A card of the outdoor add-ons in the sheet, as a place's: its head and its one main button stay, the rest scrolls between them and
/// blurs out under them.
struct OutdoorCard<Head: View, Content: View>: View {
    var main: OutdoorMain?
    let onClose: () -> Void
    @ViewBuilder var head: () -> Head
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22, content: content)
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .cardEdges()
        .footBar { if let main { OutdoorMainButton(main: main) } }
        .cardHead(head)
        .ownHeader()
        .accessibilityAction(.escape, onClose)
    }
}

extension OutdoorCard where Head == SheetHeader<EmptyView> {
    init(
        title: Text,
        subtitle: Text? = nil,
        main: OutdoorMain? = nil,
        onClose: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            main: main,
            onClose: onClose,
            head: { SheetHeader(title, subtitle: subtitle, onClose: onClose) },
            content: content
        )
    }
}

/// The one thing a card is mostly opened for: "Ski here", "Directions".
struct OutdoorMain {
    var title: LocalizedStringKey
    var run: () -> Void

    init(_ title: LocalizedStringKey, run: @escaping () -> Void) {
        (self.title, self.run) = (title, run)
    }
}

/// The filled capsule at the foot of a card.
struct OutdoorMainButton: View {
    let main: OutdoorMain

    var body: some View {
        Button(action: main.run) {
            Text(main.title).font(.headline).frame(maxWidth: .infinity, minHeight: 24)
        }
        .mainButton()
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }
}

/// Figures side by side, "12.3 km" over "Distance"; below each other as the text grows.
struct OutdoorFacts: View {
    struct Fact: Identifiable {
        var id: String
        var label: LocalizedStringKey
        var value: String
        /// Still on its way.
        var isLoading = false
    }
    let facts: [Fact]
    @ScaledMetric(relativeTo: .title3) private var width = 74.0
    /// How wide all of it is, and the longest label in its full size.
    @State private var all: CGFloat = 0
    @State private var longest: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        // (the figures of a row stay level where one of its labels takes two lines, in the largest text)
        let isLarge = size.isAccessibilitySize
        let least = max(
            width,
            Self.least(for: facts.map(\.value), at: size),
            isLarge ? 0 : longest * Self.smallestLabel
        )
        let share = isLarge ? 1 : Self.labels(longest: longest, all: all, least: least)
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: least), spacing: Self.gap, alignment: .bottomLeading)],
            alignment: .leading,
            spacing: 12
        ) {
            ForEach(facts) { f in
                VStack(alignment: .leading, spacing: 1) {
                    // (all in one size, as small as the longest has to be; not each as large as it can)
                    Text(f.label).font(Font.caption.scaled(by: share)).foregroundStyle(.secondary)
                        .lineLimit(isLarge ? nil : 1)
                        .minimumScaleFactor(isLarge ? 1 : Self.labelGives)
                    Text(verbatim: f.value).font(.headline).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(Self.smallest)
                        .redacted(reason: f.isLoading ? .placeholder : [])
                        .contentTransition(.numericText())
                }
                .accessibilityElement(children: .combine)
            }
        }
        .animation(still ? nil : .default, value: facts.map(\.value))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { all = $0 }
        .background {
            ZStack { ForEach(facts) { Text($0.label).font(.caption).lineLimit(1).fixedSize() } }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { longest = $0 }
                .hidden()
                .accessibilityHidden(true)
        }
    }

    static let gap: CGFloat = 12, smallestLabel: CGFloat = 0.75
    /// And a little smaller than that, where it must: small letters stand further apart, so that a label at 0.8 of its size is wider than 0.8 of it.
    static let labelGives: CGFloat = 0.9
    /// How large the labels are, all of them (1: as they are): as the longest has room in its column.
    static func labels(longest: CGFloat, all: CGFloat, least: CGFloat) -> CGFloat {
        guard longest > 0, all > 0 else { return 1 }
        let columns = max(1, ((all + gap) / (least + gap)).rounded(.down))
        return min(1, max(smallestLabel, ((all + gap) / columns - gap) / longest * 0.99))
    }

    /// A figure may get so much smaller, and no more. Its column is made for a little less than that: one that has to be as small as it may is cut.
    static let smallest = 0.8, planned = 0.85
    /// So wide a column has to be for the longest of them to be read in full: "1 Std. 57 Min." in large text needs more than its share of a row.
    static func least(for values: [String], at size: DynamicTypeSize) -> CGFloat {
        let headline = UIFont.preferredFont(
            forTextStyle: .headline,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        )
        let font = UIFont.monospacedDigitSystemFont(ofSize: headline.pointSize, weight: .semibold)
        return ((values.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0) * planned)
            .rounded(.up) + 1
    }
}

/// The dot of a run's or trail's colour. The word beside it says the same.
struct GradeDot: View {
    let ink: SportInk
    @ScaledMetric(relativeTo: .body) private var size = 12.0

    var body: some View {
        Circle().fill(Color(ink)).frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// A row of a card: a name, what it is, and something at its end.
struct OutdoorRow<Trailing: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title).foregroundStyle(.primary)
                if let detail { Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.vertical, 6)
        .frame(minHeight: 54)
    }
}

/// How a `RoundButton` looks, for a `ShareLink`.
struct RoundButtonLabel: View {
    let symbol: String

    init(_ symbol: String) {
        self.symbol = symbol
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 34, height: 34)
            .background(Palette.quiet, in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}

/// "Show all 24", under the first few rows of a long list.
struct ShowAllButton: View {
    let count: Int
    @Binding var isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Button { withAnimation(still ? nil : .snappy) { isOn = true } } label: {
            Text("Show all \(count)").foregroundStyle(Palette.accentInk).frame(minHeight: 44)
        }
        .buttonStyle(.row)
    }
}

/// "© OpenStreetMap contributors", under what comes from there.
struct OutdoorAttribution: View {
    let text: String

    var body: some View { PartsText(text).font(.caption2).foregroundStyle(.secondary).frame(
        maxWidth: .infinity,
        alignment: .leading
    ) }
}

/// An area's file on its way, or not to be had.
struct SportAreaLoader<Content: View>: View {
    let store: SportStore
    let id: String
    @ViewBuilder var content: (SportArea) -> Content
    @State private var hasFailed = false

    var body: some View {
        if let area = store.loaded[id] {
            content(area)
        } else {
            VStack {
                if hasFailed {
                    SheetNote(
                        "Could not load this area",
                        detail: Text(verbatim: store.sport.areaNotLoaded),
                        symbol: "wifi.exclamationmark"
                    ) {
                        Button("Try again") { hasFailed = false }.buttonStyle(.feltBordered)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
                }
            }
            .task(id: hasFailed) { if !hasFailed { hasFailed = await store.load(id) == nil } }
        }
    }
}
