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
        .sheetFoot { if let main { OutdoorMainButton(main: main) } }
        .sheetHead(head)
        .accessibilityAction(.escape, onClose)
    }
}

extension OutdoorCard where Head == SheetHeader<EmptyView> {
    init(title: Text, subtitle: Text? = nil, main: OutdoorMain? = nil, onClose: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.init(main: main, onClose: onClose, head: { SheetHeader(title, subtitle: subtitle, onClose: onClose) }, content: content)
    }
}

/// The one thing a card is mostly opened for: "Ski here", "Directions".
struct OutdoorMain {
    var title: LocalizedStringKey
    var run: () -> Void

    init(_ title: LocalizedStringKey, run: @escaping () -> Void) { (self.title, self.run) = (title, run) }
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
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: 12, alignment: .leading)], alignment: .leading, spacing: 12) {
            ForEach(facts) { f in
                VStack(alignment: .leading, spacing: 1) {
                    Text(f.label).font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: f.value).font(.headline).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .redacted(reason: f.isLoading ? .placeholder : [])
                        .contentTransition(.numericText())
                }
                .accessibilityElement(children: .combine)
            }
        }
        .animation(still ? nil : .default, value: facts.map(\.value))
    }
}

/// The dot before a run, a trail, a lift or a walk (`.ski-dot`, `.mtb-dot`). The word beside it says the same.
struct SportDot: View {
    let sport: Sport
    /// Of a run or trail; nil: not known, or climbing.
    var grade: Int?
    var kind = SportLeg.Kind.way

    var body: some View {
        Group {
            switch kind {
            case .lift: RoundedRectangle(cornerRadius: 2).fill(Palette.barText)
            case .walk: Circle().strokeBorder(Color(hex: 0x8E8E93), lineWidth: 2)
            case .way:
                let ink = grade == nil ? Color(hex: 0x7A7A80) : Color(sport.ink(grade))
                if sport == .mtb, let grade, grade > 3 { // (hard: a diamond, not only a colour)
                    RoundedRectangle(cornerRadius: 2).fill(ink).scaleEffect(0.85).rotationEffect(.degrees(45))
                } else { Circle().fill(ink) }
            }
        }
        .frame(width: 10, height: 10)
        .accessibilityHidden(true)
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

    init(_ symbol: String) { self.symbol = symbol }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 34, height: 34)
            .background(.fill.tertiary, in: Circle())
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

    var body: some View { Text(verbatim: text).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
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
                    SheetNote("Could not load this area", detail: Text(verbatim: store.sport.areaNotLoaded), symbol: "wifi.exclamationmark") {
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
