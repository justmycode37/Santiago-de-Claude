import SwiftUI

/// A stop by its name: said, scribbled or typed. Then its departures, and from there the way to it.
struct SearchScreen: View {
    @Environment(WatchModel.self) private var model
    @State private var found: [OutsideStop]?

    var body: some View {
        @Bindable var model = model
        List {
            TextField(text: $model.typed, prompt: Text(verbatim: model.watchWords.search)) {
                Text(verbatim: model.watchWords.search)
            }
            if let found, !model.typed.isEmpty {
                if found.isEmpty { Says(text: model.watchWords.nothing).plainRow() }
                ForEach(found, id: \.uic) { StopRow(stop: $0) }
            } else {
                ForEach(model.news?.stops ?? [], id: \.uic) { StopRow(stop: $0) }
            }
        }
        .listStyle(.plain)
        .task(id: model.typed) {
            guard !model.typed.isEmpty else { return found = nil }
            guard let pack = await PlatformStore.shared.pack() else { return found = [] }
            found = StopSearch.find(model.typed, in: pack, limit: 12)
        }
    }
}

/// A stop to tap, with what there is to know of it at its end.
struct StopRow: View {
    let stop: OutsideStop
    /// What is said of its name, where not all of it is needed.
    var name: String?
    /// Minutes on foot.
    var walk: Int?
    var symbol: String?
    @Environment(WatchModel.self) private var model

    var body: some View {
        NavigationLink(value: WatchPage.board(stop)) {
            HStack(spacing: 8) {
                FittedLine(text: name ?? stop.name, size: 17, weight: .medium, isTall: true)
                    .accessibilityLabel(Text(verbatim: stop.name))
                Spacer(minLength: 0)
                if let walk { WalkNote(minutes: walk, words: model.words) }
                if let symbol {
                    Image(systemName: symbol).font(.footnote).foregroundStyle(Palette.small).accessibilityHidden(true)
                }
            }
            .frame(minHeight: 30)
        }
        .plainRow()
    }
}
