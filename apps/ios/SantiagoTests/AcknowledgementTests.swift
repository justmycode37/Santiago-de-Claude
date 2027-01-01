// LOGIC_TEST
import XCTest
@testable import Santiago

final class AcknowledgementTests: XCTestCase {
    func testALicenceIsReadWithoutTheLineEndsOfItsFile() {
        let file = "## Title\n\n  a. One line,\n     and its end.\n   \n\n### 2.0 More ###\nLast."
        XCTAssertEqual(LicenceText.paragraphs(file), [
            .init(text: "Title", isHeading: true), .init(text: "a. One line, and its end."), .init(
                text: "2.0 More ### Last.",
                isHeading: true
            ),
        ])
    }

    func testTheAppHasTheLicencesItNames() throws {
        func file(_ l: LicenceText) throws -> [LicenceText.Paragraph] {
            let data = try RepoFiles.data("apps/ios/Santiago/Resources/Data/Licences/\(l.rawValue).txt")
            return LicenceText.paragraphs(String(decoding: data, as: UTF8.self))
        }
        let apache = try file(.apache).map(\.text), odbl = try file(.odbl)
        XCTAssertTrue(apache.first?.hasPrefix("Apache License Version 2.0, January 2004") == true)
        XCTAssertTrue(apache.contains("END OF TERMS AND CONDITIONS"))
        XCTAssertEqual(odbl.first, .init(text: "ODC Open Database License (ODbL)", isHeading: true))
        XCTAssertGreaterThan(odbl.count, 90)
        for item in Acknowledgement.software { XCTAssertNotNil(item.text, item.name) }
    }

    func testCommonWordsOfEventsAreTranslatedOthersStay() {
        XCTAssertEqual(EventPhrases.text("gratis"), EventPhrases.text("Free"))
        XCTAssertEqual(EventPhrases.text("20 francs"), "20 francs")
    }
}
