import SwiftUI

/// The level of the station the map is at, under the other round buttons: a tap opens them all in their place, the uppermost first, each with its name (docs/world-levels.md), until one is chosen
/// or the map is tapped.
struct LevelButton: View {
    @Environment(AppModel.self) private var app

    private var levels: MapLevels { app.map.levels }

    var body: some View {
        let floor = levels.station?.floor(levels.level), isOpen = levels.isListed
        Button {
            Haptics.play(.select)
            levels.isListed.toggle()
        } label: {
            Group {
                if isOpen {
                    Image(systemName: "chevron.up").font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.primary)
                } else if let floor {
                    LevelTag(floor: floor, isHere: levels.here == floor.id, isChosen: false)
                        .foregroundStyle(levels.isByHand ? Palette.accentInk : Color.primary)
                } else {
                    Image(systemName: "stairs").font(.system(size: 18, weight: .medium)).foregroundStyle(Color.primary)
                }
            }
            .frame(width: RoundGlassButton.size, height: RoundGlassButton.size)
            .contentShape(Circle())
            .contrastEdge(Circle())
            .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.feltPlain)
        .accessibilityLabel(isOpen ? Text("Close") : Text("Floors"))
        .accessibilityValue(floor.map { Text(verbatim: Self.spoken($0)) } ?? Text("From above"))
    }

    static func spoken(_ f: MapLevels.Floor) -> String {
        SignedNumber
            .spoken(String(localized: "Level \(f.tag), \(f.name)"))
    }
}

/// All levels under the button, and the station as it is seen from outside over them.
struct LevelFan: View {
    /// How high they may be, points; what is more is scrolled to.
    var room: CGFloat?
    private static let edge: CGFloat = 12
    /// How wide they may be, points: a longer name goes on in a second line.
    var width: CGFloat = 340
    @Environment(AppModel.self) private var app

    private var levels: MapLevels { app.map.levels }

    var body: some View {
        if let s = levels.station {
            ViewThatFits(in: .vertical) {
                list(s)
                // (as wide as the names are, for they are tapped too, with room for the glass's own shadow; above and below it ends where the room does)
                ScrollViewReader { lines in
                    ScrollView { list(s).padding(.horizontal, Self.edge).padding(.bottom, SoftEdges.foot) }
                        .scrollIndicators(.hidden)
                        .onAppear { if let l = levels.level ?? levels.here { lines.scrollTo(l, anchor: .center) } }
                }
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxHeight: room.map(MapButtons.listEnd))
                .mask { SoftEdges(side: Self.edge) }
                .padding(.horizontal, -Self.edge)
            }
            .frame(maxHeight: room.map { max(RoundGlassButton.size, $0) }, alignment: .top)
        }
    }

    private func list(_ s: MapLevels.Station) -> some View {
        GlassEffectContainer(spacing: 6) { VStack(alignment: .trailing, spacing: MapButtons.gap) {
            line(Text("From above"), isOn: levels.level == nil, spoken: Text("From above"), value: nil) { choose(nil)
            } tag: {
                Image(systemName: "building.2").font(.system(size: 17, weight: .medium))
                    .foregroundStyle(levels.level == nil ? Palette.accentInk : Color.primary)
            }
            ForEach(s.floors) { f in
                let isOn = levels.level == f.id, isHere = levels.here == f.id
                line(
                    Text(verbatim: f.name),
                    isOn: isOn,
                    spoken: Text(verbatim: LevelButton.spoken(f)),
                    value: isHere ? Text("You are here") : nil
                ) { choose(isOn && levels.isByHand ? levels.here : f.id) } tag: {
                    LevelTag(floor: f, isHere: isHere, isChosen: isOn)
                }
            }
        } }
    }

    private func choose(_ l: Double?) {
        Haptics.play(.select)
        levels.choose(l)
        levels.isListed = false
    }

    /// Its name on a small piece of glass, and its number in a round one.
    private func line(
        _ word: Text,
        isOn: Bool,
        spoken: Text,
        value: Text?,
        action: @escaping () -> Void,
        @ViewBuilder tag: () -> some View
    ) -> some View {
        Button(action: action) {
            HStack(spacing: MapButtons.gap) {
                NoWider(than: max(80, min(width, 400) - RoundGlassButton.size - MapButtons.gap - 28)) {
                    word.font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary).lineLimit(2)
                        .multilineTextAlignment(.trailing).minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 14).padding(.vertical, 6).frame(minHeight: 36)
                .contrastEdge(RoundedRectangle(cornerRadius: 18))
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
                tag().frame(width: RoundGlassButton.size, height: RoundGlassButton.size)
                    .contrastEdge(Circle())
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.feltPlain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityValue(value ?? Text(verbatim: ""))
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}

/// Where a list goes on below it fades, and at its sides the shadows of its glass do.
private struct SoftEdges: View {
    /// How high it fades. (The last line can be scrolled clear of it.)
    static let foot: CGFloat = 28
    let side: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: side)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: side)
        }
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.foot)
            }
        }
    }
}

/// As wide as its content is in one line, or, is that too much, so wide and in several.
private struct NoWider: Layout {
    let most: CGFloat
    init(than most: CGFloat) {
        self.most = most
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let s = subviews.first, case let own = s.sizeThatFits(.unspecified) else { return .zero }
        return own.width <= most ? own : s.sizeThatFits(ProposedViewSize(width: most, height: nil))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin,
            proposal: ProposedViewSize(bounds.size)
        )
    }
}

/// A level's number: filled where it is chosen, ringed where the traveller is.
struct LevelTag: View {
    let floor: MapLevels.Floor
    let isHere: Bool, isChosen: Bool

    var body: some View {
        Text(verbatim: floor.tag)
            .font(.system(size: 17, weight: .medium)).monospacedDigit()
            .foregroundStyle(isChosen ? AnyShapeStyle(Palette.onAccent) : AnyShapeStyle(.foreground))
            .contentTransition(.numericText(value: floor.id))
            .frame(width: 40, height: 40)
            .background {
                if isChosen { Circle().fill(Palette.accent) }
                if isHere {
                    Circle().strokeBorder(isChosen ? Palette.onAccent : Palette.accent, lineWidth: 1.5)
                        .padding(isChosen ? 2 : 0)
                }
            }
    }
}
