import SwiftUI

/// The stops on the way of the trip that is followed: without one the search for it, else the list, changed as a whole. "Done" plans on from where they
/// are (`TrackingStore.changeVias`).
struct TripViasSheet: View {
    let ahead: TrackingStore.ViasAhead
    let done: ([JourneyVia]) -> Void
    /// The next one is to be a spot on the map, after these.
    let onMap: ([JourneyVia]) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var vias: [JourneyVia]
    @State private var isAdding = false

    init(
        ahead: TrackingStore.ViasAhead,
        done: @escaping ([JourneyVia]) -> Void,
        onMap: @escaping ([JourneyVia]) -> Void
    ) {
        (self.ahead, self.done, self.onMap) = (ahead, done, onMap)
        _vias = State(initialValue: ahead.vias)
    }

    var body: some View {
        if ahead.vias.isEmpty {
            picker { vias in
                Haptics.play(.select)
                done(vias)
            }
        } else {
            list
        }
    }

    private var list: some View {
        NavigationStack {
            GroupedList {
                ViaStays(vias: vias, isAlone: true) { vias = $0 }
                if vias.count < JourneyVia.most {
                    Section { Button("Add a via stop", systemImage: "plus") { isAdding = true } }
                }
            }
            .navigationTitle(Text("Via stops"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { Haptics.play(.select); done(vias); dismiss() } label: {
                        Image(systemName: "checkmark").foregroundStyle(Palette.onAccent)
                    }
                    .tint(Palette.accent)
                    .accessibilityLabel("Done")
                    .disabled(JourneyVia.chain(vias) == .chain(ahead.vias))
                }
            }
            .sheet(isPresented: $isAdding) { picker { vias = $0 } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// One more, after the last.
    private func picker(_ picked: @escaping ([JourneyVia]) -> Void) -> some View {
        PlacePicker(
            end: .via(vias.count),
            stationsOnly: !app.journeys.features.contains("via_place"),
            onMap: { onMap(vias) }
        ) { place in
            guard let place else { return }
            var all = vias
            all.put(JourneyEnd(place), at: all.count)
            picked(all)
        }
    }
}
