import SwiftUI

struct BoardScreen: View {
    let stop: OutsideStop
    var body: some View { Text(verbatim: stop.name) }
}

struct SearchScreen: View {
    @Environment(WatchModel.self) private var model
    var body: some View { Text(verbatim: model.watchWords.search) }
}
