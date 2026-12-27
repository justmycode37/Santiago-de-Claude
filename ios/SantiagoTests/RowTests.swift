import SwiftUI
import XCTest
@testable import Santiago

/// Rows and heads as wide and high as they are drawn, with the letters of the iPhone.
@MainActor
final class RowTests: XCTestCase {
    private func size(_ v: some View, width: CGFloat = 2000, _ type: DynamicTypeSize = .large) -> CGSize {
        UIHostingController(rootView: v.environment(\.dynamicTypeSize, type)).sizeThatFits(in: CGSize(width: width, height: 2000))
    }

    /// The symbol before a row's words has room for itself as the letters grow; at the accessibility sizes the words have the row.
    func testARowsSymbolHasRoom() {
        for symbol in ["calendar", "figure.skiing.downhill", "figure.hiking", "tram.fill"] {
            for type in DynamicTypeSize.allCases {
                let image = Image(systemName: symbol).font(.title3), row = size(HStack(spacing: 0) { image.rowSymbol() }, type).width
                if type.isAccessibilitySize { XCTAssertEqual(row, 0) } else { XCTAssertGreaterThanOrEqual(row, size(image, type).width - 2, "\(symbol) \(type)") }
            }
        }
    }
}
