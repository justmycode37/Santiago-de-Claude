import SwiftUI

/// How the map looks and what is on it: the small sheet behind the layers button.
struct MapLayersSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons
    @Environment(Outdoors.self) private var outdoors
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    /// As tall as what is in it.
    @State private var height: CGFloat = 320

    var body: some View {
        @Bindable var app = app
        @Bindable var settings = app.settings
        let map = app.map
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Map").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    CloseButton { dismiss() }
                }
                .padding(.bottom, 14)
                HStack(spacing: 10) {
                    look("Normal", "map", isOn: map.style == .standard) { map.style = .standard }
                    look("Satellite", "globe.europe.africa", isOn: map.style == .satellite) { map.style = .satellite }
                }
                .padding(.bottom, 10)
                Toggle("Look across in 3D", isOn: Binding { map.is3D } set: { if $0 != map.is3D { map.toggle3D() } }).frame(minHeight: 52)
                Toggle("Live vehicles", isOn: $settings.settings.liveVehicles).frame(minHeight: 52)
                if addons.isEnabled(.events) || addons.isEnabled(.places) { Toggle("Events and places", isOn: $app.overlaysOn).frame(minHeight: 52) }
                if app.overlaysOn, addons.isEnabled(.places) { PlaceGroupsList() }
                if let here = outdoors.mapHere { // (of the slopes you are on)
                    Button {
                        dismiss()
                        outdoors.open(here.map, of: here.area, openURL)
                    } label: { Label("Piste map", systemImage: "map").frame(maxWidth: .infinity, minHeight: 52, alignment: .leading).contentShape(Rectangle()) }
                        .buttonStyle(PressFade())
                        .accessibilityHint(here.map.isPicture ? Text(verbatim: "") : Text("Opens in the browser"))
                }
            }
            .toggleStyle(AccentSwitch())
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
    }

    private func look(_ title: LocalizedStringKey, _ symbol: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title2)
                Text(title).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(isOn ? Palette.accentInk : .primary)
            .frame(maxWidth: .infinity, minHeight: 76)
            .background(Palette.quiet, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay { if isOn { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Palette.accent, lineWidth: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
