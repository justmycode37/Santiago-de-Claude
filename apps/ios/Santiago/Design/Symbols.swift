import SwiftUI

extension Image {
    /// A symbol by its name, the app's own or the system's.
    init(symbol: String) {
        self = AppSymbol.isOwn(symbol) ? Image(symbol) : Image(systemName: symbol)
    }
}

extension Label where Title == Text, Icon == Image {
    init(_ title: LocalizedStringKey, symbol: String) {
        self.init { Text(title) } icon: { Image(symbol: symbol) }
    }
}
