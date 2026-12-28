import SwiftUI

/// Which places are on the map, in the layers sheet: one line that opens to the groups, each with a tick. The same choice as Settings › Map layers.
struct PlaceGroupsList: View {
    let store: SettingsStore
    @AppStorage("santiago.placeGroupsOpen") private var isOpen = false

    var body: some View {
        let shown = MapGroup.placeGroups.filter(store.settings.shows).count
        DisclosureGroup(isExpanded: $isOpen) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(MapGroup.placeGroups) { row($0) }
                Text("Icons show when you zoom in. Tap one for its card.").font(.footnote).foregroundStyle(.secondary)
                    .padding(
                        .vertical,
                        8
                    )
            }
        } label: {
            HStack {
                Text("Places").foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text("\(shown) of \(MapGroup.placeGroups.count)").foregroundStyle(.secondary)
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .tint(.secondary)
    }

    private func row(_ group: MapGroup) -> some View {
        let isOn = store.settings.shows(group), title = LocalizedStringKey(group.label)
        return Button { Haptics.play(.toggle(!isOn)); store.settings.show(group, !isOn) } label: {
            HStack(spacing: 12) {
                SettingIcon(symbol: PlaceGlyph.symbol(group.glyph))
                Text(title).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Palette.accentInk)
                    .opacity(isOn ? 1 : 0)
            }
            .foregroundStyle(isOn ? .primary : .secondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
        .accessibilityRepresentation { Toggle(
            title,
            isOn: Binding { store.settings.shows(group) } set: { store.settings.show(group, $0) }
        ) }
    }
}
