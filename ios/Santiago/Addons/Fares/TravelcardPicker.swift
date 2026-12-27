import SwiftUI

/// "Travelcard": none, Half Fare or GA; until somebody has said which it says so, and "No travelcard" is not taken for an answer.
struct TravelcardPicker: View {
    @Binding var card: Travelcard?
    /// In Settings each row has one.
    var symbol: String?

    var body: some View {
        Picker(selection: $card) {
            if card == nil { Text("Not set").tag(Travelcard?.none) }
            ForEach(Travelcard.allCases) { Text($0.label).tag(Travelcard?.some($0)) }
        } label: {
            if let symbol { SettingLabel(title: "Travelcard", symbol: symbol) } else { Text("Travelcard") }
        }
    }
}

extension Travelcard {
    var label: LocalizedStringKey {
        switch self {
        case .none: "No travelcard"
        case .halfFare: "Half Fare"
        case .ga: "GA"
        }
    }
}
