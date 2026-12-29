import SwiftUI

// The app's words in the language of Settings. SwiftUI and Foundation look a literal up in the app's main bundle, whose
// language is fixed when the app starts. These are the same initializers and modifiers under the same names, looking in
// `AppText` instead: Swift prefers a module's own, so `Text("Leave now")` anywhere in the app is one of these, and no
// view does anything special. Reading `AppText` in a view's body also draws it again when the language changes.
//
// The parameter of an action is `() -> Void` here, not `@MainActor () -> Void`: with the project's concurrency settings the
// latter is a type other than SwiftUI's, and neither of the two would be preferred.
//
// Modifiers that return `some View` and a few initializers cannot be given again this way: for those write the text out, as
// in `.navigationTitle(Text("Settings"))`, `.alert(Text("…"), …)`, `.confirmationDialog(Text("…"), …)`, `.searchable(…,
// prompt: Text("…"))`, `NavigationLink(value: x) { Text("…") }`. SourcesTests finds a place where that was forgotten.

nonisolated extension String {
    init(localized key: String.LocalizationValue, comment: StaticString? = nil) {
        self.init(localized: key, table: nil, bundle: AppText.bundle, locale: AppText.locale, comment: comment)
    }
}

nonisolated extension Text {
    init(_ key: LocalizedStringKey, comment: StaticString? = nil) {
        self.init(
            key,
            tableName: nil,
            bundle: AppText.bundle,
            comment: comment
        )
    }
}

nonisolated extension LineOrder {
    /// In the language of the app.
    static func line(_ s: String) -> String {
        line(s, isRightToLeft: AppText.language.isRightToLeft)
    }
}

nonisolated extension Text {
    /// A line of parts ("IC 1 · Platform 7"): in Arabic and Hebrew too in the order it was put together (SantiagoShared/Model/LineOrder.swift).
    init(line: String) {
        self.init(verbatim: LineOrder.line(LineOrder.kept(line)))
    }
}

nonisolated extension Label where Title == Text, Icon == Image {
    init(_ key: LocalizedStringKey, systemImage: String) {
        self.init { Text(key) } icon: { Image(systemName: systemImage) }
    }
    init(_ key: LocalizedStringKey, image: String) {
        self.init { Text(key) } icon: { Image(image) }
    }
}

nonisolated extension Button where Label == Text {
    init(_ key: LocalizedStringKey, action: @escaping () -> Void) {
        self.init(action: action) { Text(key) }
    }
    init(_ key: LocalizedStringKey, role: ButtonRole?, action: @escaping () -> Void) {
        self.init(
            role: role,
            action: action
        ) { Text(key) }
    }
}

nonisolated extension Button where Label == SwiftUI.Label<Text, Image> {
    init(_ key: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) {
        self.init(action: action) { SwiftUI.Label(key, systemImage: systemImage) }
    }
    init(_ key: LocalizedStringKey, systemImage: String, role: ButtonRole?, action: @escaping () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label(key, systemImage: systemImage) }
    }
}

nonisolated extension Toggle where Label == Text {
    init(_ key: LocalizedStringKey, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { Text(key) }
    }
}

nonisolated extension Toggle where Label == SwiftUI.Label<Text, Image> {
    init(_ key: LocalizedStringKey, systemImage: String, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { SwiftUI.Label(
            key,
            systemImage: systemImage
        ) }
    }
}

nonisolated extension Section where Parent == Text, Content: View, Footer == EmptyView {
    init(_ key: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content) { Text(key) }
    }
}

nonisolated extension Picker where Label == Text {
    init(_ key: LocalizedStringKey, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content) {
        self.init(selection: selection, content: content) { Text(key) }
    }
}

nonisolated extension Picker where Label == SwiftUI.Label<Text, Image> {
    init(
        _ key: LocalizedStringKey,
        systemImage: String,
        selection: Binding<SelectionValue>,
        @ViewBuilder content: () -> Content
    ) {
        self.init(selection: selection, content: content) { SwiftUI.Label(key, systemImage: systemImage) }
    }
}

nonisolated extension LabeledContent where Label == Text, Content: View {
    init(_ key: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content) { Text(key) }
    }
}

nonisolated extension LabeledContent where Label == Text, Content == Text {
    init<S: StringProtocol>(_ key: LocalizedStringKey, value: S) {
        self.init { Text(value) } label: { Text(key) }
    }
}

nonisolated extension TextField where Label == Text {
    init(_ key: LocalizedStringKey, text: Binding<String>) {
        self.init(text: text) { Text(key) }
    }
    init(_ key: LocalizedStringKey, text: Binding<String>, prompt: Text?) {
        self.init(text: text, prompt: prompt) { Text(key) }
    }
    init(_ key: LocalizedStringKey, text: Binding<String>, axis: Axis) {
        self.init(text: text, axis: axis) { Text(key) }
    }
    init(_ key: LocalizedStringKey, text: Binding<String>, prompt: Text?, axis: Axis) {
        self.init(
            text: text,
            prompt: prompt,
            axis: axis
        ) { Text(key) }
    }
    init<F: ParseableFormatStyle>(
        _ key: LocalizedStringKey,
        value: Binding<F.FormatInput>,
        format: F,
        prompt: Text? = nil
    ) where F.FormatOutput == String {
        self.init(value: value, format: format, prompt: prompt) { Text(key) }
    }
    init<F: ParseableFormatStyle>(
        _ key: LocalizedStringKey,
        value: Binding<F.FormatInput?>,
        format: F,
        prompt: Text? = nil
    ) where F.FormatOutput == String {
        self.init(value: value, format: format, prompt: prompt) { Text(key) }
    }
}

nonisolated extension DisclosureGroup where Label == Text {
    init(_ key: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.init(content: content) { Text(key) }
    }
    init(_ key: LocalizedStringKey, isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) {
        self.init(isExpanded: isExpanded, content: content) { Text(key) }
    }
}

extension Link where Label == Text {
    init(_ key: LocalizedStringKey, destination: URL) {
        self.init(destination: destination) { Text(key) }
    }
}

nonisolated extension Menu where Label == Text {
    init(_ key: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content) { Text(key) }
    }
}

nonisolated extension Menu where Label == SwiftUI.Label<Text, Image> {
    init(_ key: LocalizedStringKey, systemImage: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { SwiftUI.Label(key, systemImage: systemImage) }
    }
}

nonisolated extension NavigationLink where Label == Text {
    init(_ key: LocalizedStringKey, @ViewBuilder destination: () -> Destination) {
        self.init(destination: destination) { Text(key) }
    }
}

nonisolated extension ProgressView where Label == Text, CurrentValueLabel == EmptyView {
    init(_ key: LocalizedStringKey) {
        self.init { Text(key) }
    }
    init<V: BinaryFloatingPoint>(_ key: LocalizedStringKey, value: V?, total: V = 1.0) {
        self.init(
            value: value,
            total: total
        ) { Text(key) }
    }
}

nonisolated extension DatePicker where Label == Text {
    init(
        _ key: LocalizedStringKey,
        selection: Binding<Date>,
        displayedComponents: Components = [.hourAndMinute, .date]
    ) {
        self.init(selection: selection, displayedComponents: displayedComponents) { Text(key) }
    }
    init(
        _ key: LocalizedStringKey,
        selection: Binding<Date>,
        in range: ClosedRange<Date>,
        displayedComponents: Components = [.hourAndMinute, .date]
    ) {
        self.init(selection: selection, in: range, displayedComponents: displayedComponents) { Text(key) }
    }
    init(
        _ key: LocalizedStringKey,
        selection: Binding<Date>,
        in range: PartialRangeFrom<Date>,
        displayedComponents: Components = [.hourAndMinute, .date]
    ) {
        self.init(selection: selection, in: range, displayedComponents: displayedComponents) { Text(key) }
    }
}

nonisolated extension Stepper where Label == Text {
    init<V: Strideable>(_ key: LocalizedStringKey, value: Binding<V>, in bounds: ClosedRange<V>, step: V.Stride = 1) {
        self.init(value: value, in: bounds, step: step) { Text(key) }
    }
}

nonisolated extension GroupBox where Label == Text {
    init(_ key: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content) { Text(key) }
    }
}

nonisolated extension ContentUnavailableView where Label == SwiftUI.Label<Text, Image>, Description == Text?,
    Actions == EmptyView
{
    init(_ key: LocalizedStringKey, systemImage: String, description: Text? = nil) {
        self.init { SwiftUI.Label(key, systemImage: systemImage) } description: { description }
    }
}

nonisolated extension Text {
    func accessibilityLabel(_ key: LocalizedStringKey) -> Text {
        accessibilityLabel(Text(key))
    }
}

nonisolated extension View {
    func accessibilityLabel(_ key: LocalizedStringKey)
        -> ModifiedContent<Self, AccessibilityAttachmentModifier>
    {
        accessibilityLabel(Text(key))
    }
    func accessibilityValue(_ key: LocalizedStringKey)
        -> ModifiedContent<Self, AccessibilityAttachmentModifier>
    {
        accessibilityValue(Text(key))
    }
    func accessibilityHint(_ key: LocalizedStringKey)
        -> ModifiedContent<Self, AccessibilityAttachmentModifier>
    {
        accessibilityHint(Text(key))
    }
    func accessibilityAction(named key: LocalizedStringKey,
                             _ handler: @escaping () -> Void) -> ModifiedContent<Self, AccessibilityAttachmentModifier>
    {
        accessibilityAction(named: Text(key), handler)
    }
}

nonisolated extension ModifiedContent where Modifier == AccessibilityAttachmentModifier {
    func accessibilityLabel(_ key: LocalizedStringKey)
        -> ModifiedContent<Content, Modifier>
    {
        accessibilityLabel(Text(key))
    }
    func accessibilityValue(_ key: LocalizedStringKey)
        -> ModifiedContent<Content, Modifier>
    {
        accessibilityValue(Text(key))
    }
    func accessibilityHint(_ key: LocalizedStringKey)
        -> ModifiedContent<Content, Modifier>
    {
        accessibilityHint(Text(key))
    }
    func accessibilityAction(named key: LocalizedStringKey,
                             _ handler: @escaping () -> Void) -> ModifiedContent<Content, Modifier>
    {
        accessibilityAction(named: Text(key), handler)
    }
}
