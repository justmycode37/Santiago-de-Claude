import SwiftUI

struct WaysScreen: View {
    let place: WatchPlace
    var body: some View { Text(verbatim: place.title) }
}

struct WayScreen: View {
    let journey: OutsideJourney
    var body: some View { Text(verbatim: journey.destination) }
}
