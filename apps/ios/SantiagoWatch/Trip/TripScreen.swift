import SwiftUI

struct TripScreen: View {
    @Environment(WatchModel.self) private var model
    var body: some View { Text(verbatim: model.watchWords.now) }
}
