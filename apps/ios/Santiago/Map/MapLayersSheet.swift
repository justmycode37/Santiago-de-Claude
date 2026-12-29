import SwiftUI

/// How the map looks and what is on it: the small sheet behind the layers button.
struct MapLayersSheet: View {
    @Environment(AppModel.self) private var app
    /// As tall as what is in it, once that is there.
    @State private var height: CGFloat?
    @State private var first: FirstHeight

    /// - Parameter measure: how tall it will be, asked once before it comes up, so that it does not grow or shrink on its way in
    init(measure: @escaping () -> CGFloat) {
        _first = State(initialValue: FirstHeight(measure))
    }

    var body: some View {
        ScrollView {
            MapLayers().onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .softEdges()
        .haptic(.select, trigger: app.map.style)
        .presentationDetents([.height(height ?? first.value)])
        .presentationDragIndicator(.visible)
    }

    static func height(app: AppModel, addons: Addons, outdoors: Outdoors, size: DynamicTypeSize) -> CGFloat {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let content = MapLayers().environment(app).environment(addons).environment(outdoors).dynamicTypeSize(size)
        return UIHostingController(rootView: content).sizeThatFits(in: CGSize(
            width: window?.bounds.width ?? 390,
            height: .greatestFiniteMagnitude
        )).height
    }
}

/// Measured when it is asked for the first time: the sheet itself is made anew with every change of the app under it.
private final class FirstHeight {
    private let measure: () -> CGFloat
    private(set) lazy var value = measure()

    init(_ measure: @escaping () -> CGFloat) {
        self.measure = measure
    }
}

private struct MapLayers: View {
    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons
    @Environment(Outdoors.self) private var outdoors
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        @Bindable var app = app
        @Bindable var settings = app.settings
        let map = app.map
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Map").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                CloseButton { dismiss() }
            }
            .padding(.bottom, 14)
            (typeSize
                .isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10)))
            {
                look("Normal", "map", isOn: map.style == .standard) { map.style = .standard }
                look("Satellite", "globe.europe.africa", isOn: map.style == .satellite) { map.style = .satellite }
            }
            .padding(.bottom, 10)
            Toggle("Look across in 3D", isOn: Binding { map.is3D } set: { if $0 != map.is3D { map.toggle3D() } })
                .frame(minHeight: 52)
            Toggle("Live vehicles", isOn: $settings.settings.liveVehicles).frame(minHeight: 52)
            if addons.isEnabled(.events) || addons.isEnabled(.places) {
                Toggle(isOn: $app.overlaysOn) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Events and places")
                        if let hint { Text(verbatim: hint.text).font(.footnote).foregroundStyle(.secondary).fixedSize(
                            horizontal: false,
                            vertical: true
                        ) }
                    }
                }
                .frame(minHeight: 52)
            }
            if app.overlaysOn, addons.isEnabled(.places) { PlaceGroupsList(store: app.settings) }
            if let here = outdoors.mapHere { // (of the slopes you are on)
                Button {
                    if here.map.isPicture { outdoors.nextMap = here }
                    else { openURL(here.map.url) } // (over everything, once this sheet has gone)
                    dismiss()
                } label: { Label("Piste map", systemImage: "map").frame(
                    maxWidth: .infinity,
                    minHeight: 52,
                    alignment: .leading
                ).contentShape(Rectangle()) }
                    .buttonStyle(PressFade())
                    .accessibilityHint(here.map.isPicture ? Text(verbatim: "") : Text("Opens in the browser"))
            }
        }
        .toggleStyle(AccentSwitch())
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 8)
    }

    /// Why the switch is on and the map shows nothing.
    private var hint: OverlayHint? {
        guard app.overlaysOn else { return nil }
        return OverlayHint(
            showsTrip: app.showsJourney,
            hidden: app.settings.settings.mapHidden,
            events: addons.isEnabled(.events),
            places: addons.isEnabled(.places),
            zoom: app.map.zoom
        )
    }

    private func look(_ title: LocalizedStringKey, _ symbol: String, isOn: Bool,
                      action: @escaping () -> Void) -> some View
    {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title2)
                Text(title).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(isOn ? Palette.accentInk : .primary)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 76)
            .background(Palette.quiet, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay { if isOn { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(
                Palette.accent,
                lineWidth: 2
            ) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
