import SwiftUI

// What lies on the camera's picture and floats over it.

/// Your own vehicle is green over any picture, whatever the app's accent.
private let yours = Color.green

extension EnvironmentValues {
    /// The direction the app's language is read in, for the words on the picture.
    @Entry var readingDirection = LayoutDirection.leftToRight
}

extension View {
    /// Places what is inside as the camera's picture lies, left to right in every language: the street is not turned round with the text.
    func onPicture() -> some View {
        modifier(PictureSpace())
    }
    /// Words on the picture: in the language's own direction again.
    func wordsOnPicture() -> some View {
        modifier(PictureWords())
    }
}

private struct PictureSpace: ViewModifier {
    @Environment(\.layoutDirection) private var direction
    func body(content: Content) -> some View {
        content.environment(\.readingDirection, direction).environment(
            \.layoutDirection,
            .leftToRight
        )
    }
}

private struct PictureWords: ViewModifier {
    @Environment(\.readingDirection) private var direction
    func body(content: Content) -> some View {
        content.environment(\.layoutDirection, direction)
    }
}

extension Glass {
    /// Glass over the camera: darkened a little, since plain glass turns light over a bright sky and white text on it is lost.
    static var overPicture: Glass { .regular.tint(.black.opacity(0.42)) }
}

/// A round button of glass over the picture.
struct GlassRound: View {
    let symbol: String
    let label: LocalizedStringKey
    var on = false
    let action: () -> Void

    init(_ symbol: String, label: LocalizedStringKey, on: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.on = on
        self.action = action
    }

    var body: some View {
        Button(action: action) { Self.face(symbol, on: on) }
            .buttonStyle(.feltPlain)
            .accessibilityLabel(label)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    static func face(_ symbol: String, on: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(on ? AnyShapeStyle(.black) : AnyShapeStyle(.white))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 48, height: 48)
            .contentShape(Circle())
            .glassEffect(on ? .regular.tint(.white).interactive() : .overPicture.interactive(), in: Circle())
    }
}

struct StatusPill: View {
    let title: LocalizedStringKey
    let detail: Text?

    var body: some View {
        VStack(spacing: 1) {
            Text(title).font(.subheadline.weight(.semibold))
            if let detail { detail.font(.caption).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1) // (it stands between the round buttons, over the picture)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .frame(minHeight: 48)
        .glassEffect(.overPicture, in: .rect(cornerRadius: 24))
        .accessibilityElement(children: .combine)
    }
}

struct NoticePill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .glassEffect(.overPicture, in: .rect(cornerRadius: 22))
    }
}

/// The two lines at the bottom: what to do now, and where. With a target: an arrow that turns towards it.
struct GuidanceCard: View {
    let phase: ARPhase?
    let title: String
    let subtitle: String
    /// How far to turn to face the target; nil: no arrow.
    let turn: Double?
    /// How the phone is held: the arrow stands upright with it, the words stay with the app.
    var up = ScreenEdge.top
    /// The vehicle was found: the card says so in the same colour as its label.
    let mine: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var height = 0.0

    private var symbol: String {
        switch phase {
        case .ride?: "figure.seated.side.right"
        case .arrived?: "flag.checkered"
        case .walk?: "figure.walk"
        default: mine ? "checkmark" : "binoculars"
        }
    }

    var body: some View {
        ScrollView {
            content.onGeometryChange(for: Double.self, of: { $0.size.height }) { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDisabled(!typeSize.isAccessibilitySize)
        // as tall as its words; the largest text scrolls rather than hide the street
        .containerRelativeFrame(.vertical, alignment: .bottom) { h, _ in min(height, h * 0.45) }
        .clipShape(.rect(cornerRadius: 30, style: .continuous))
        .glassEffect(.overPicture, in: .rect(cornerRadius: 30))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text([title, subtitle, turn.map(GuidanceMath.turnWords) ?? ""].filter { !$0.isEmpty }
                .joined(separator: ". ")))
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var content: some View {
        // (the arrow over the words where they need the width)
        let layout = typeSize >= .accessibility3 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) :
            AnyLayout(HStackLayout(spacing: 14))
        return layout {
            Group {
                if let turn, !mine {
                    Image(systemName: "arrow.up").foregroundStyle(Palette.accentInk)
                        .rotationEffect(.degrees(turn + up.degrees)).animation(
                            still ? nil : .smooth(duration: 0.2),
                            value: turn
                        )
                } else {
                    Image(systemName: symbol).foregroundStyle(mine ? AnyShapeStyle(yours) : AnyShapeStyle(.primary))
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .font(.title.weight(.medium))
            .frame(minWidth: 40, minHeight: 40)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if !subtitle
                    .isEmpty { PartsText(subtitle).font(.subheadline).foregroundStyle(.secondary).monospacedDigit() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
    }
}

/// A vehicle on the picture: green with a tick is yours, grey with a cross is another one (red where boarding it would be a mistake), the
/// rest says what its display says.
struct VehicleOutline: View {
    let mark: ARGuidanceStore.VehicleMark
    let frame: CGRect
    let screen: CGSize
    var up = ScreenEdge.top
    var card = 0.0
    @State private var label = CGSize.zero

    private var colour: Color {
        mark.kind == .green ? yours : mark.misleads ? Palette.alert : mark.kind == .red ? Color(white: 0.78) : .white
            .opacity(0.7)
    }
    private var strong: Bool { mark.kind == .green || mark.kind == .red }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: min(16, frame.height / 4), style: .continuous)
        ZStack {
            shape.strokeBorder(.white, lineWidth: mark.kind == .green ? 5 : 0)
                .overlay { shape.strokeBorder(colour, lineWidth: strong ? 3 : 1.5).padding(mark.kind == .green ? 1 : 0)
                }
                .shadow(color: .black.opacity(0.35), radius: 3)
                .frame(width: max(frame.width, 24), height: max(frame.height, 24))
                .position(x: frame.midX, y: frame.midY)
                .accessibilityHidden(true)
            if !mark.text.isEmpty {
                text.wordsOnPicture().onGeometryChange(for: CGSize.self, of: \.size) { label = $0 }
                    .position(MarkLabel.place(label, over: frame, in: screen, up: up, card: card))
            }
        }
    }

    private var text: some View {
        HStack(spacing: 6) {
            if strong {
                Image(systemName: mark.kind == .green ? "checkmark" : "xmark").fontWeight(.bold).foregroundStyle(colour)
                    .accessibilityHidden(true)
            }
            Text(mark.text).multilineTextAlignment(.leading)
        }
        .font(strong ? .subheadline.bold() : .footnote.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, strong ? 7 : 5)
        .background(.black.opacity(strong ? 0.74 : 0.6), in: .rect(cornerRadius: 16, style: .continuous))
        .frame(maxWidth: max(120, min(screen.width, screen.height) * 0.8))
        .fixedSize(horizontal: false, vertical: true)
        // (whole, but no larger than this: it lies on the vehicle it speaks of, above the card)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// Where a mark's words go: over it, or inside it at the top of the screen; never off the sides.
enum MarkLabel {
    /// What the buttons at the top take.
    static let top = 122.0

    /// `up`: the phone is held that way, and the app's buttons and its card, which takes `card` from the foot of the screen, lie at other sides
    /// of what its holder sees.
    static func place(_ size: CGSize, over f: CGRect, in screen: CGSize, up: ScreenEdge = .top,
                      card: Double = 0) -> CGPoint
    {
        let foot = card + 10
        let first = up == .top ? top : up == .bottom ? foot : 10
        let left = up == .right ? top : up == .left ? foot : 10
        let right = screen.width - (up == .right ? foot : up == .left ? top : 10)
        let above = f.minY - 6 - size.height
        var y = above >= first ? above : min(max(f.minY + 8, first), screen.height * 0.6)
        if up == .top { y = min(y, max(first, screen.height - foot - size.height)) }
        let x = min(max(f.minX, left), max(left, right - size.width))
        return CGPoint(x: x + size.width / 2, y: y + size.height / 2)
    }
}

/// The sign that was read; Scan dims the rest of the picture.
struct SignOutline: View {
    let mark: ARGuidanceStore.SignMark
    let frame: CGRect
    let screen: CGSize
    var up = ScreenEdge.top
    var card = 0.0
    let dims: Bool
    @State private var label = CGSize.zero

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack {
            if dims {
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: screen).insetBy(dx: -screen.width, dy: -screen.height))
                    p.addPath(shape.path(in: frame))
                }
                .fill(.black.opacity(0.42), style: FillStyle(eoFill: true))
            }
            shape.stroke(mark.kind == .conflict ? Palette.alert : .white, lineWidth: 3)
                .shadow(color: .black.opacity(0.4), radius: 4)
                .frame(width: max(frame.width, 12), height: max(frame.height, 12))
                .position(x: frame.midX, y: frame.midY)
            HStack(spacing: 5) {
                if mark
                    .kind !=
                    .plain
                {
                    Image(systemName: mark.kind == .recognised ? "checkmark" : "exclamationmark.triangle")
                        .foregroundStyle(mark.kind == .recognised ? Palette.live : Palette.alert)
                }
                Text(verbatim: mark.label + mark.note)
            }
            .font(.subheadline.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.black.opacity(0.74), in: Capsule())
            .wordsOnPicture()
            .onGeometryChange(for: CGSize.self, of: \.size) { label = $0 }
            .position(MarkLabel.place(label, over: frame, in: screen, up: up, card: card))
        }
        .accessibilityHidden(true) // (Scan's card and the guidance say it)
    }
}

/// A stop where the compass has it: from the map, not from the picture, so its edge is dashed.
struct TagView: View {
    let tag: ARGuidanceStore.StopTag
    /// The widest it may get.
    var width = 260.0
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: tag.mode.symbol).font(.footnote.weight(.medium))
                Text(tag.name).fontWeight(.semibold).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                if !tag.ref.isEmpty {
                    Text(tag.ref).fontWeight(.bold).padding(.horizontal, 5).overlay { RoundedRectangle(
                        cornerRadius: 5,
                        style: .continuous
                    ).strokeBorder(.white.opacity(0.7), lineWidth: 1) }
                }
                Text("\(tag.metres) m").foregroundStyle(.white.opacity(0.8)).monospacedDigit().fixedSize()
            }
            .font(.footnote)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.black.opacity(0.62), in: .rect(cornerRadius: 20, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(
                .white.opacity(tag.recognised ? 1 : 0.55),
                style: StrokeStyle(lineWidth: tag.recognised ? 2 : 1, dash: tag.recognised ? [] : [4, 3])
            ) }
            .frame(maxWidth: typeSize.isAccessibilitySize ? width : 260)
            .wordsOnPicture()
            Rectangle().fill(.white.opacity(0.75)).frame(width: 2, height: 26)
        }
        // its foot stands on the point
        .alignmentGuide(VerticalAlignment.center) { $0[.bottom] }
        .shadow(color: .black.opacity(0.35), radius: 5)
        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
        .dynamicTypeSize(...DynamicTypeSize
            .accessibility2) // (as the other marks: larger it covers the stop it names; the card under it says the same)
    }
}

struct TapRing: View {
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(.white, lineWidth: 2)
            .frame(width: 68, height: 68)
            .scaleEffect(on ? 1.12 : 1)
            .shadow(color: .black.opacity(0.4), radius: 3)
            .onAppear { if !still { withAnimation(.easeInOut(duration: 0.5).repeatForever()) { on = true } } }
    }
}

/// Which way to turn, over the picture: a direction only, not a place on the ground.
struct TurnArrow: View {
    let turn: Double

    var body: some View {
        Image(systemName: "arrow.up")
            .font(.system(size: 50, weight: .semibold))
            .foregroundStyle(Palette.accentInk)
            .rotationEffect(.degrees(turn))
            .frame(width: 96, height: 96)
            .glassEffect(.overPicture, in: Circle())
            .accessibilityHidden(true)
    }
}
