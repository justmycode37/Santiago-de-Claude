import SwiftUI

/// The stations that can be walked through in 3D, by name: a tap opens one over everything.
struct StationsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var all: [Station3DCatalog.Entry] = []

    private var shown: [Station3DCatalog.Entry] {
        let q = Station3DCatalog.fold(query)
        return q.isEmpty ? all : all.filter { Station3DCatalog.fold($0.name).contains(q) }
    }

    var body: some View {
        List {
            if shown.isEmpty, !all.isEmpty { SheetNote("No station of that name", symbol: "cube.transparent").sheetRow() }
            ForEach(shown) { station in
                Button { app.open(.station3D(station.key)) } label: { Text(verbatim: station.name).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading) }
                    .buttonStyle(.row)
                    .sheetRow()
            }
        }
        .sheetList()
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 6) {
                SheetHeader(Text("Stations in 3D"), onClose: close)
                TextField("Search for a station", text: $query)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(Palette.quiet, in: Capsule())
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            }
        }
        .ownHeader()
        .accessibilityAction(.escape, close)
        .task { all = Station3DCatalog.entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
    }

    private func close() { app.path.removeAll { $0 == .stations3D } }
}
