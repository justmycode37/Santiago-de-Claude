import SwiftUI

/// The search field on a card, as the one of the home screen.
struct SheetSearchField: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    var isTyping: FocusState<Bool>.Binding
    /// What is looked for: the lens, or home and work.
    var symbol = "magnifyingglass"
    /// The one thing on its card: as large as the field over the map.
    var isLarge = false

    init(
        _ prompt: LocalizedStringKey,
        text: Binding<String>,
        isTyping: FocusState<Bool>.Binding,
        symbol: String = "magnifyingglass",
        isLarge: Bool = false
    ) {
        (self.prompt, _text, self.isTyping, self.symbol, self.isLarge) = (prompt, text, isTyping, symbol, isLarge)
    }

    var body: some View {
        HStack(spacing: isLarge ? 12 : 8) {
            Image(symbol: symbol).font(isLarge ? .title3 : .body).foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("", text: $text, prompt: Text(verbatim: ""))
                .writesFromItsStart()
                .background(alignment: .leading) {
                    if text.isEmpty { FieldPrompt(prompt).foregroundStyle(Color.primary.opacity(0.6)) }
                }
                .font(isLarge ? .title3 : .body)
                .tint(Palette.accent)
                .accessibilityLabel(Text(prompt))
                .focused(isTyping)
                .submitLabel(.search)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(
                    width: 44,
                    height: 44
                ).contentShape(Rectangle()) }
                    .buttonStyle(.feltPlain)
                    .padding(.trailing, -13)
                    .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, isLarge ? 18 : 14)
        .padding(.vertical, 4)
        .frame(minHeight: isLarge ? 54 : 44)
        .dynamicTypeSize(...DynamicTypeSize
            .accessibility2) // (as the field of the search: larger, half a word would fill it)
        .background(Palette.quiet, in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { isTyping.wrappedValue = true }
    }
}

extension View {
    /// Of a text field, before anything else: what is typed, and the cursor, begin where its prompt does. (A field goes by the language of the iPhone, not by the one chosen in the app.)
    func writesFromItsStart() -> some View {
        modifier(WritesFromItsStart())
    }
}

private struct WritesFromItsStart: ViewModifier {
    @Environment(\.layoutDirection) private var direction

    func body(content: Content) -> some View {
        // (told to read from right to left, the field turns the sides once more, or goes by the iPhone: here they are the sides one sees)
        content.multilineTextAlignment(direction == .rightToLeft ? .trailing : .leading)
            .environment(\.layoutDirection, .leftToRight)
    }
}

/// What an empty search field asks for, in a word where the whole of it has no room. (The field's own prompt would be cut. VoiceOver has the whole of it from the field's label.)
struct FieldPrompt: View {
    let prompt: LocalizedStringKey

    init(_ prompt: LocalizedStringKey) {
        self.prompt = prompt
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(prompt)
            Text("Search")
        }
        .lineLimit(1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
