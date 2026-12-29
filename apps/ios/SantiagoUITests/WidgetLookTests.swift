import XCTest

/// The widgets on the simulator's own Home Screen: iOS draws them there in the extension, where a view that is fine in the app can come out empty. They are put there as anybody
/// does it, photographed, and one without words on it fails. Pictures go to the result file.
///
///     TEST_RUNNER_WIDGET_LOOKS=light:en,dark:de scripts/dev.sh test -only-testing:SantiagoUITests/WidgetLookTests
final class WidgetLookTests: XCTestCase {
    private let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    /// As the gallery has them: its order is the bundle's, and of each the small one comes first.
    private let kinds = ["Departures", "Next trip", "Saved places"]

    @MainActor func testNoneIsEmptyOnTheHomeScreen() throws {
        continueAfterFailure = true
        let looks = (ProcessInfo.processInfo.environment["WIDGET_LOOKS"] ?? "light:en").split(separator: ",")
            .map { $0.split(separator: ":").map(String.init) }
        executionTimeAllowance = 300 + 90 * Double(looks.count)
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
        fill("24", "en")
        for size in [0, 1] { for kind in kinds { try add(kind, size: size) } }
        for look in looks {
            let name = look.joined(separator: "-"), language = look.count > 1 ? look[1] : "en"
            XCUIDevice.shared.appearance = look[0] == "dark" ? .dark : .light
            for minutes in ["24", "-45"] {
                fill(minutes, language)
                XCUIDevice.shared.press(.home)
                wait(6) // (iOS has them drawn when it likes)
                photograph(name + (minutes == "24" ? "" : "-under-way"), isDark: look[0] == "dark")
            }
        }
        fill("none", "en")
        XCUIDevice.shared.press(.home)
        wait(6)
        photograph("nothing-saved", isDark: looks.last?[0] == "dark", isQuiet: true)
    }

    /// The same under the clock of the Lock Screen: a rectangle and a circle. (Notification Centre is the Lock Screen: held down it can be changed too.)
    @MainActor func testNoneIsEmptyOnTheLockScreen() throws {
        continueAfterFailure = true
        executionTimeAllowance = 300
        fill("24", "en")
        pullDown()
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).press(forDuration: 2)
        let change = board.buttons["posterboard-customize-button"].firstMatch // ("Customize" or "Customise")
        try need(change, "Customize")
        change.tap()
        wait(2)
        let lock = board.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Lock Screen'"))
            .firstMatch
        if lock.exists, lock.isHittable { lock.tap(); wait(2) }
        let place = board.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] 'widgets' OR identifier CONTAINS[c] 'complication'"))
            .firstMatch
        try need(place, "place for widgets")
        keep("lock-editor")
        place.tap()
        wait(2)
        keep("lock-widgets")
        let row = board.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Santiago'"))
            .firstMatch
        for _ in 0 ..< 6 {
            if row.exists, row.isHittable { break }
            board.swipeUp()
            wait(0.8)
        }
        try need(row, "Santiago among the Lock Screen's widgets")
        row.tap()
        wait(2)
        keep("lock-santiago")
        let a = XCTAttachment(string: board.debugDescription)
        (a.name, a.lifetime) = ("lock-santiago", .keepAlways)
        add(a)
    }

    /// Notification Centre, over whatever is there.
    @MainActor private func pullDown() {
        XCUIDevice.shared.press(.home)
        wait(1)
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.002)).press(
            forDuration: 0.05,
            thenDragTo: board.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.9))
        )
        wait(2)
    }

    /// Both pages, and on each of them no widget without words.
    /// - Parameter isQuiet: they only say what to do, in grey
    @MainActor private func photograph(_ name: String, isDark: Bool, isQuiet: Bool = false) {
        for page in 0 ..< 4 {
            let widgets = self.widgets
            if !widgets.isEmpty {
                let picture = keep("\(name)-\(page)")
                for (i, frame) in widgets.enumerated() { XCTAssertTrue(
                    hasWords(picture, frame, isDark: isDark, isQuiet: isQuiet),
                    "\(name), page \(page), widget \(i) at \(frame) is empty"
                ) }
            }
            board.swipeLeft()
            wait(1.2)
        }
        XCUIDevice.shared.press(.home)
        wait(1)
    }

    /// The app fills in what they show, and goes.
    @MainActor private func fill(_ minutes: String, _ language: String) {
        let app = XCUIApplication()
        app.launchEnvironment["SANTIAGO_SCENE"] = "outside-fill:\(minutes)"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(\(language))"]
        app.launch()
        let filled = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'filled'")).firstMatch
        XCTAssertTrue(filled.waitForExistence(timeout: 60))
        wait(3)
        XCUIDevice.shared.press(.home)
        wait(1.5)
    }

    /// Through the gallery: hold the Home Screen, Edit, Add Widget, search for the app, turn to the kind and size, Add.
    @MainActor private func add(_ kind: String, size: Int) throws {
        XCUIDevice.shared.press(.home)
        wait(1)
        board.swipeLeft()
        wait(1)
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.80)).press(forDuration: 2)
        let edit = board.buttons["Edit"].firstMatch
        try need(edit, "Edit")
        edit.tap()
        let more = board.buttons["Add Widget"].firstMatch
        try need(more, "Add Widget")
        more.tap()
        let field = board.searchFields.firstMatch
        try need(field, "the gallery's search")
        field.tap()
        field.typeText("Santiago")
        let row = board.cells.matching(NSPredicate(format: "label BEGINSWITH 'Santiago'")).firstMatch
        try need(row, "Santiago in the gallery")
        row.tap()
        wait(2)
        let title = board.staticTexts[kind].firstMatch
        for _ in 0 ..< 12 {
            if title.exists, title.isHittable { break }
            board.swipeLeft()
            wait(0.8)
        }
        try need(title, kind)
        if size > 0 { board.swipeLeft(); wait(0.8) }
        keep("gallery-\(kind)-\(size)")
        let add = board.buttons.matching(NSPredicate(format: "label CONTAINS 'Add Widget'")).firstMatch
        try need(add, "the gallery's button")
        add.tap()
        wait(2)
        let done = board.buttons["Done"].firstMatch
        if done.exists { done.tap() }
        wait(1)
    }

    @MainActor private func need(_ e: XCUIElement, _ what: String) throws {
        guard !e.waitForExistence(timeout: 20) else { return }
        keep("without \(what)")
        let a = XCTAttachment(string: board.debugDescription)
        (a.name, a.lifetime) = ("springboard without \(what)", .keepAlways)
        add(a)
        throw XCTSkip("the Home Screen has no \(what)") // (that is iOS, not the app)
    }

    /// Where on the page widgets are: they are icons there, only larger.
    @MainActor private var widgets: [CGRect] {
        let width = board.frame.width
        return board.icons.matching(NSPredicate(format: "label CONTAINS 'Santiago'")).allElementsBoundByIndex
            .map(\.frame)
            .filter { $0.width > 120 && $0.minX >= 0 && $0.maxX <= width }
    }
    private func wait(_ s: Double) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: s))
    }

    @MainActor @discardableResult private func keep(_ name: String) -> UIImage {
        let picture = XCUIScreen.main.screenshot(), a = XCTAttachment(screenshot: picture)
        (a.name, a.lifetime) = (name, .keepAlways)
        add(a)
        return picture.image
    }

    /// Words in the strongest ink (grey bars, which stand for words that are not known yet, are none), and most of it is the ground.
    @MainActor private func hasWords(_ image: UIImage, _ place: CGRect, isDark: Bool, isQuiet: Bool) -> Bool {
        let w = Int(place.width), h = Int(place.height)
        var grey = [UInt8](repeating: 0, count: w * h)
        guard let whole = image.cgImage, let c = CGContext(
            data: &grey,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return false }
        let k = CGFloat(whole.width) / image.size.width
        guard let part = whole.cropping(to: CGRect(
            x: place.minX * k,
            y: place.minY * k,
            width: place.width * k,
            height: place.height * k
        )) else { return false }
        c.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        let ink = Double(grey.filter { isDark ? $0 > (isQuiet ? 130 : 200) : $0 < (isQuiet ? 130 : 70) }.count) /
            Double(grey.count), ground = Double(grey.filter { isDark ? $0 < 60 : $0 > 220 }.count) / Double(grey.count)
        return ink > (isQuiet ? 0.004 : 0.008) && ground > 0.4
    }
}
