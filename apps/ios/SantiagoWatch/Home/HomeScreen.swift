import SwiftUI

struct HomeScreen: View {
    @Environment(WatchModel.self) private var model
    var body: some View {
        List {
            NavigationLink(value: WatchPage.trip) { Text(verbatim: model.watchWords.now) }
            ForEach(model.news?.stops ?? [], id: \.uic) { stop in
                NavigationLink(value: WatchPage.board(stop)) { Text(verbatim: stop.name) }
            }
            NavigationLink(value: WatchPage.search) { Text(verbatim: model.watchWords.search) }
        }
        .navigationTitle(Text(verbatim: "Santiago"))
    }
}
