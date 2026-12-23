import XCTest
@testable import Santiago

/// Operators' texts in the language of the app (English in the tests), by a translator of the test's own.
final class OperatorTextsTests: XCTestCase {
    private let german = "Zwischen Bern und Thun ist die Strecke unterbrochen. Reisende benützen die Ersatzbusse."

    func testTheLanguagesOfTheCountryAreToldApart() {
        XCTAssertEqual(OperatorTexts.language(of: german), .german)
        XCTAssertEqual(OperatorTexts.language(of: "La ligne est interrompue entre Lausanne et Vevey en raison d'un accident."), .french)
        XCTAssertEqual(OperatorTexts.language(of: "La linea è interrotta tra Lugano e Chiasso a causa di un guasto."), .italian)
        XCTAssertEqual(OperatorTexts.language(of: "The line is closed between Bern and Thun."), .english)
    }

    func testAForeignTextIsTranslatedOnce() async {
        var asked = 0
        let texts = OperatorTexts { text, from, _ in asked += 1; return .some("\(from.languageCode?.identifier ?? ""): \(text.prefix(8))") }
        XCTAssertEqual(texts.shown(german), german, "as it was written until then")
        await texts.translate(german)
        await texts.translate(german)
        XCTAssertEqual(texts.shown(german), "de: Zwischen")
        XCTAssertTrue(texts.isTranslated(german))
        XCTAssertEqual(asked, 1)
        let english = "The line is closed between Bern and Thun."
        await texts.translate(english)
        XCTAssertEqual(asked, 1, "nothing to translate")
        XCTAssertFalse(texts.needsLanguages(english))
    }

    func testLanguagesTheIPhoneHasToFetchAreOffered() async {
        var has = false
        let texts = OperatorTexts { _, _, _ in has ? .some("There") : .some(nil) }
        await texts.translate(german)
        XCTAssertTrue(texts.needsLanguages(german))
        XCTAssertEqual(texts.shown(german), german)
        has = true
        await texts.translate(german)
        XCTAssertFalse(texts.needsLanguages(german))
        XCTAssertEqual(texts.shown(german), "There")
        let none = OperatorTexts { _, _, _ in nil }
        await none.translate(german)
        XCTAssertFalse(none.needsLanguages(german), "a language it does not know is not offered")
    }
}
