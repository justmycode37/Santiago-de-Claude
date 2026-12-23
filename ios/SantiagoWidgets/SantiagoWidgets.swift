import SwiftUI
import WidgetKit

/// Everything Santiago shows outside the app. Each kind has its folder: `LiveActivity/` for the followed journey; Home Screen widgets
/// and controls get theirs beside it and a line here. What the app compiles too is in `SantiagoShared/`.
@main
struct SantiagoWidgets: WidgetBundle {
    var body: some Widget {
        TripLiveActivity()
    }
}
