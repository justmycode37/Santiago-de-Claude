import SwiftUI

/// Santiago's pin, as in the web app: a drop with a round hole.
struct SantiagoPin: Shape {
    nonisolated func path(in r: CGRect) -> Path {
        let s = min(r.width / 26, r.height / 34)
        var p = Path()
        p.move(to: CGPoint(x: 13, y: 34))
        p.addCurve(to: CGPoint(x: 0, y: 13), control1: CGPoint(x: 10, y: 25), control2: CGPoint(x: 0, y: 20))
        p.addArc(center: CGPoint(x: 13, y: 13), radius: 13, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addCurve(to: CGPoint(x: 13, y: 34), control1: CGPoint(x: 26, y: 20), control2: CGPoint(x: 16, y: 25))
        p.closeSubpath()
        p.addEllipse(in: CGRect(x: 8.2, y: 8.2, width: 9.6, height: 9.6))
        return p.applying(CGAffineTransform(translationX: r.midX - 13 * s, y: r.midY - 17 * s).scaledBy(x: s, y: s))
    }
}

/// "Where to?": Santiago's field. At rest it is the first thing of the sheet, large and bold; typed in, it is the head of the search.
/// The turn arrow at its end opens the trip with both ends.
struct WhereField: View {
    let isSearching: Bool
    var focused: FocusState<Bool>.Binding
    let leave: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.accessibilityReduceMotion) private var still
    @ScaledMetric(relativeTo: .title2) private var scale = 1.0
    private var pin: CGFloat { 24 * min(scale, 1.4) }

    var body: some View {
        HStack(spacing: 12) {
            box
            if isSearching {
                RoundButton("xmark", label: "Close the search", action: leave).transition(still ? .opacity : .opacity.combined(with: .move(edge: .trailing)))
            }
        }
        .animation(.smooth(duration: 0.3), value: isSearching)
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private var box: some View {
        HStack(spacing: 12) {
            if search.isSubmitting {
                ProgressView().controlSize(.small).frame(width: pin * 0.8).accessibilityLabel("Searching…")
            } else {
                SantiagoPin().fill(Color(uiColor: .label), style: FillStyle(eoFill: true)).frame(width: pin * 0.8, height: pin).accessibilityHidden(true)
            }
            ZStack(alignment: .leading) {
                // (a prompt of the field itself is always pale)
                if search.query.isEmpty {
                    Text(search.assigning?.searchPrompt ?? "Where to?").foregroundStyle(Color(uiColor: isSearching ? .secondaryLabel : .label))
                        .lineLimit(1).minimumScaleFactor(0.7).allowsHitTesting(false).accessibilityHidden(true)
                }
                TextField(text: Binding(get: { search.query }, set: { search.setQuery($0) }), prompt: Text(verbatim: "")) { EmptyView() }
                    // (said here: a field with an empty prompt does not pass its label on)
                    .accessibilityLabel(search.assigning.map { Text($0.searchPrompt) } ?? Text("Destination: search places, food, shops and addresses"))
            }
            .font(isSearching ? .title3 : .title2.bold())
            .tint(Palette.accent)
            .focused(focused)
            .submitLabel(.search)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit { search.submitTyped(); focused.wrappedValue = false; app.searching = false; app.detent = .half }
            if !search.query.isEmpty {
                end("xmark.circle.fill", "Clear the destination") { search.setQuery("") }.foregroundStyle(.secondary)
            } else if search.assigning == nil {
                end("arrow.turn.up.right", "Choose where the trip starts") {
                    leave()
                    app.open(.journeys)
                }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 5)
        .frame(minHeight: 54)
        .background(Palette.quiet, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onTapGesture { focused.wrappedValue = true }
    }

    private func end(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
