import SwiftUI

/// The journeys kept on the device, by departure (docs/search-history.md "Saved journeys"): tapping one finds its rides again.
struct SavedJourneysList: View {
    @Environment(JourneyStore.self) private var store
    @State private var all = false
    /// What the rows take: the list is a part of the sheet and does not scroll by itself.
    @State private var height = 0.0

    var body: some View {
        let list = store.saved.list()
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SheetHeading("Saved journeys") {
                    if list.count > SavedJourneyLog.shown {
                        Button(all ? "Show less" : "Show all") { withAnimation(.snappy) { all.toggle() } }
                            .foregroundStyle(Palette.accentInk)
                    }
                }
                let shown = all ? list : Array(list.prefix(SavedJourneyLog.shown))
                List(shown) { saved in
                    row(saved)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                        .listRowBackground(Color.clear)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 36 }
                        .swipeActions { remove(saved).tint(Palette.alertGround) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
                .onScrollGeometryChange(for: Double.self) { $0.contentSize.height } action: { _, h in height = h }
                .frame(height: max(height, Double(shown.count) * 64))
                .padding(.horizontal, -20)
            }
        }
    }

    private func row(_ saved: SavedJourney) -> some View {
        HStack(spacing: 0) {
            Button { store.open(saved: saved) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "bookmark.fill").foregroundStyle(Palette.accentInk).rowSymbol(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: saved.title).foregroundStyle(.primary).lineLimit(2)
                        Text(verbatim: saved.subtitle(now: AppClock.now)).font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
            Button { Haptics.play(.toggle(false)); withAnimation(.snappy) { store.saved.remove(saved.id) } } label: {
                Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).frame(
                    width: 44,
                    height: 44
                ).contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
            .padding(.trailing, -14)
            .accessibilityLabel(Text("Remove \(saved.title) from saved journeys"))
        }
        .contextMenu { remove(saved) }
    }

    private func remove(_ saved: SavedJourney) -> some View {
        Button("Remove from saved journeys", systemImage: "bookmark.slash", role: .destructive) {
            withAnimation(.snappy) { store.saved.remove(saved.id) }
        }
    }
}
