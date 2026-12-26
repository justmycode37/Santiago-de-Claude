import SwiftUI

/// A card at the foot of the map, as high as what is in it, up to 55 % of the screen (`.ski-panel`, `.mtb-panel`). The map keeps clear of it.
struct MapPanel<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(AppModel.self) private var app

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .circular), below = app.screen.foot + (app.hasBar ? MapBar.space : 0) + 10
        FittedScroll(most: app.screen.size.height * 0.55) {
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                // (the web's padding, and its line round the card)
                .padding(EdgeInsets(top: 13, leading: 15, bottom: 15, trailing: 15))
        }
        .frame(maxWidth: 420)
        .onGeometryChange(for: CGFloat.self) { $0.size.height + below } action: { if $0 > below { app.sheetHeight = $0 } }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Palette.hair, lineWidth: 1) }
        .surface(Palette.sheetBg, in: shape)
        .padding(.horizontal, 10)
        .padding(.bottom, below)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { app.back() }
    }
}

/// As high as what is in it, up to so much: then it scrolls.
struct FittedScroll<Content: View>: View {
    let most: CGFloat
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView { content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 } }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: min(height, most))
    }
}

/// One of a few, side by side (`.t-seg`).
struct Segments<Value: Hashable>: View {
    let label: LocalizedStringKey
    let values: [Value]
    @Binding var chosen: Value
    let title: (Value) -> Text
    /// For VoiceOver, where it says more.
    var spoken: ((Value) -> Text)?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(values, id: \.self) { v in
                let isOn = v == chosen
                Button { if !isOn { chosen = v } } label: {
                    title(v).type(15, 600).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(Palette.barText)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background {
                            if isOn {
                                RoundedRectangle(cornerRadius: 10, style: .circular).fill(Color(light: 0xFFFFFF, dark: 0x636366)).shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressFade())
                .accessibilityLabel(spoken?(v) ?? title(v))
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Palette.rowBg, in: RoundedRectangle(cornerRadius: 12, style: .circular))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}
