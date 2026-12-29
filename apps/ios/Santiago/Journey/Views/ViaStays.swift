import SwiftUI

/// The stops on the way in a list, each with the stay there; several are moved (held and dragged) and taken off (swiped).
struct ViaStays: View {
    let vias: [JourneyVia]
    /// On a page of its own, whose title says what they are: a single one can be taken off here as well (on the trip's card it has its ✕).
    var isAlone = false
    let change: ([JourneyVia]) -> Void

    var body: some View {
        if let only = vias.first, vias.count == 1, !isAlone {
            Section { stay(at: 0, Text("Minimum stay at the via stop")) } header: {
                Text(verbatim: only.place.title).textCase(nil)
            }
        } else if !vias.isEmpty {
            Section {
                ForEach(vias.rows) { v in
                    stay(at: v.i, Text(verbatim: v.via.place.title))
                        .accessibilityHint("Minimum stay at the via stop")
                        .accessibilityActions {
                            if v.i > 0 { Button("Move the via stop up") { edit { $0.move(at: v.i, to: v.i - 1) } } }
                            if v.i < vias.count - 1 { Button("Move the via stop down") { edit { $0.move(
                                at: v.i,
                                to: v.i + 1
                            ) } } }
                        }
                }
                .onMove { from, to in edit { $0.move(from, before: to) } }
                .onDelete { at in edit { vias in at.sorted(by: >).forEach { vias.drop(at: $0) } } }
                .moveDisabled(vias.count < 2)
            } header: { if !isAlone { Text("Via stops").textCase(nil) } } footer: {
                if vias.count > 1 { Text("Hold a stop and drag it to change the order.") }
            }
        }
    }

    private func edit(_ how: (inout [JourneyVia]) -> Void) {
        Haptics.play(.select)
        var new = vias
        how(&new)
        change(new)
    }

    private func stay(at i: Int, _ label: Text) -> some View {
        ChoicePicker(
            selection: Binding(get: { vias.indices.contains(i) ? vias[i].stayS : 0 }, set: { s in edit { $0.setStay(
                s,
                at: i
            ) } }),
            chosen: Text(verbatim: JourneyVia.stayText(vias[i].stayS))
        ) {
            ForEach(JourneyVia.stays(with: vias[i].stayS, room: vias.room(at: i)), id: \.self) {
                Text(verbatim: JourneyVia.stayText($0)).tag($0)
            }
        } title: { label }
    }
}
