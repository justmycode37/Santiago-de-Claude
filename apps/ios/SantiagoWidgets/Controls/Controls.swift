import AppIntents
import SwiftUI
import WidgetKit

// The controls for Control Center, the Lock Screen and the Action button: each opens the app.

#if !os(watchOS)
    struct SearchControl: ControlWidget {
        var body: some ControlWidgetConfiguration {
            StaticControlConfiguration(kind: "app.omniroute.santiago.control.search") {
                ControlWidgetButton(action: SearchIntent()) {
                    Label { Text(verbatim: OutsideStore.shared.state.words.search) } icon: {
                        Image(systemName: "magnifyingglass")
                    }
                }
            }
            .displayName("Search")
            .description("Opens the search of Santiago.")
        }
    }
#endif

struct TripHomeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.omniroute.santiago.control.home") {
            ControlWidgetButton(action: TripHomeIntent()) {
                Label { Text(verbatim: OutsideStore.shared.state.words.tripHome) } icon: {
                    Image(symbol: AppSymbol.house)
                }
            }
        }
        .displayName("Trip home")
        .description("Plans the trip home from where you are.")
    }
}

struct NearbyDeparturesControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.omniroute.santiago.control.departures") {
            ControlWidgetButton(action: NearbyDeparturesIntent()) {
                Label { Text(verbatim: OutsideStore.shared.state.words.near) } icon: { Image(systemName: "tram") }
            }
        }
        .displayName("Departures near you")
        .description("Shows the departures of the stop nearest to you.")
    }
}
