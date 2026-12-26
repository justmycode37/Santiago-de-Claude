import SwiftUI

/// Settings › Saved places (src/app/saved-places-ui.ts `renderSettings`): Home, Work and the starred ones, each with its buttons. Their order,
/// and your journeys, are on the search's own page (`SavedPlacesScreen`).
struct SavedPlacesGroup: View {
    @Environment(SearchStore.self) private var search
    @State private var renaming: String?
    @State private var removing: SavedPlace?
    @State private var edited: SavedPlace?
    @State private var hasFailed = false

    var body: some View {
        SetHead("Saved places").opens(.saved)
        SetGroup {
            ForEach([SavedRole.home, .work], id: \.self) { role($0, search.saved.get($0)) }
            ForEach(search.saved.favs) { fav($0) }
        }
        .alert(Text("Remove this saved place?"), isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, presenting: removing) { s in
            Button("Remove", role: .destructive) { search.saved.remove(s.id); hasFailed = false }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $edited) { SavedPlaceEditor(place: $0) }
        SetFoot("Home, Work and the places you star. Kept on this device; clearing the search history keeps them.")
        if hasFailed { SetFoot(Text(verbatim: SearchStore.cannotChange)) }
    }

    private func role(_ role: SavedRole, _ s: SavedPlace?) -> some View {
        SavedPlaceRow(icon: role == .home ? WebIcon.Saved.home : WebIcon.Saved.work, note: s.map { Text(verbatim: $0.p.title) } ?? Text("Not set")) {
            Text(role.word)
        } acts: {
            if let s {
                act("Change", role.word) { search.assignFromPage(role) }
                act("Remove", role.word) { removing = s }
            } else { act("Set", role.word) { search.assignFromPage(role) } }
        }
    }

    private func fav(_ s: SavedPlace) -> some View {
        SavedPlaceRow(icon: WebIcon.Saved.fav, note: detail(s)) {
            if renaming == s.id {
                NameField(name: s.label) { name in
                    if let name { hasFailed = !search.saved.rename(s.id, name) }
                    renaming = nil
                }
            } else { Text(verbatim: s.label) }
        } acts: {
            if renaming != s.id { act("Rename", s.label) { renaming = s.id } }
            act("Remove", s.label) { removing = s }
        }
        .contextMenu { Button("Name and symbol", systemImage: "pencil") { edited = s } }
        .accessibilityAction(named: "Name and symbol") { edited = s }
    }

    private func detail(_ s: SavedPlace) -> Text? {
        let sub = s.name == nil ? s.p.sub : s.p.title
        return sub.isEmpty ? nil : Text(verbatim: sub)
    }

    private func act(_ title: LocalizedStringKey, _ name: LocalizedStringKey, _ run: @escaping () -> Void) -> some View { act(title, Text(name), run) }
    private func act(_ title: LocalizedStringKey, _ name: String, _ run: @escaping () -> Void) -> some View { act(title, Text(verbatim: name), run) }
    private func act(_ title: LocalizedStringKey, _ name: Text, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(title).type(15).lineLimit(1).fixedSize().padding(.horizontal, 10).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
            .buttonStyle(.setButton)
            .accessibilityLabel(Text("\(Text(title)), \(name)"))
    }
}

/// One of them (`.saved-place`): the buttons go under a name that is too long beside them.
private struct SavedPlaceRow<Title: View, Acts: View>: View {
    let icon: WebIcon
    let note: Text?
    @ViewBuilder let title: Title
    @ViewBuilder let acts: Acts

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { words.fixedSize(horizontal: true, vertical: false); Spacer(minLength: 0); buttons }
            VStack(alignment: .trailing, spacing: 0) { words.frame(maxWidth: .infinity, alignment: .leading); buttons }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
    }

    private var words: some View {
        HStack(spacing: 10) {
            IconTile(icon: icon)
            VStack(alignment: .leading, spacing: 2) {
                title.type(17, line: 21.25).foregroundStyle(Palette.barText)
                if let note { note.type(13, line: 17.55).foregroundStyle(Palette.barSecondary) }
            }
            .lineLimit(1)
        }
    }

    private var buttons: some View { HStack(spacing: 2) { acts }.padding(.trailing, -10) }
}

/// The name, written over in its row (`.saved-rename`): kept by Return and by a tap elsewhere.
private struct NameField: View {
    /// nil: it stays as it was.
    let done: (String?) -> Void
    @State private var name: String
    @State private var selection: TextSelection?
    @State private var isDone = false
    @FocusState private var isFocused: Bool

    init(name: String, done: @escaping (String?) -> Void) {
        self.done = done
        _name = State(initialValue: name)
    }

    var body: some View {
        TextField(text: $name, selection: $selection) { Text("New name") }
            .focused($isFocused)
            .submitLabel(.done)
            .padding(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
            .frame(minWidth: 180, minHeight: 44)
            .background(Palette.pressed, in: RoundedRectangle(cornerRadius: 8, style: .circular))
            .overlay { if isFocused { RoundedRectangle(cornerRadius: 8, style: .circular).strokeBorder(Palette.userBlue, lineWidth: 2) } }
            .padding(.leading, -8)
            .onAppear { isFocused = true }
            .onChange(of: name) { _, new in if new.count > SavedLog.maxName { name = String(new.prefix(SavedLog.maxName)) } }
            .onSubmit { finish(name) }
            .onKeyPress(.escape) { finish(nil); return .handled }
            .onChange(of: isFocused) { _, isFocused in
                guard isFocused else { return finish(name) }
                // (the field sets the cursor itself as it gets the keyboard, after the name; the first letter is to take its place)
                Task { selection = TextSelection(range: name.startIndex..<name.endIndex) }
            }
    }

    private func finish(_ name: String?) {
        guard !isDone else { return }
        isDone = true
        done(name)
    }
}
