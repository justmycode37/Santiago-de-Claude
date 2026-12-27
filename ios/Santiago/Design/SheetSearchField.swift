import SwiftUI

/// The search field on the sheet, as the one of the home screen.
struct SheetSearchField: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    var isTyping: FocusState<Bool>.Binding

    init(_ prompt: LocalizedStringKey, text: Binding<String>, isTyping: FocusState<Bool>.Binding) { (self.prompt, _text, self.isTyping) = (prompt, text, isTyping) }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Color.primary.opacity(0.6)))
                .accessibilityLabel(Text(prompt))
                .focused(isTyping)
                .submitLabel(.search)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.feltPlain)
                    .padding(.trailing, -13)
                    .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2) // (as the field of the search: larger, half a word would fill it)
        .background(Palette.quiet, in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { isTyping.wrappedValue = true }
    }
}
