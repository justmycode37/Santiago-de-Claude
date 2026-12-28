import XCTest

/// The followed journey on the real Lock Screen and in the real Dynamic Island: iOS draws them in the extension, where not everything a view can do in the app
/// works (a running clock without a width of its own left the whole card empty). Pictures go to the result file; what fails is an island without its clock or its line, and a card that is empty or not black.
///
///     TEST_RUNNER_TRIP_STATES=ride,now:dark:de scripts/dev.sh test -only-testing:SantiagoUITests/LiveActivityLookTests
final class LiveActivityLookTests: XCTestCase {
    private let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    /// The states are `TripSample`'s, each with ":dark" and a language if wanted.
    @MainActor func testItIsDrawnInTheIslandAndOnTheLockScreen() {
        continueAfterFailure = true
        let states = (ProcessInfo.processInfo.environment["TRIP_STATES"] ?? "ride").split(separator: ",")
            .map { $0.split(separator: ":").map(String.init) }
        executionTimeAllowance = 120 *
            Double(states.count) // (two minutes for each at most: they are made one after the other)
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
        for wanted in states {
            let state = wanted[0], isDark = wanted.contains("dark"),
                language = wanted.dropFirst().first { $0 != "dark" } ?? "en", name = wanted.joined(separator: "-")
            XCUIDevice.shared.appearance = isDark ? .dark : .light
            let app = XCUIApplication()
            app.launchEnvironment["SANTIAGO_SCENE"] = "outside-activity:\(state)"
            app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(\(language))"]
            app.launch()
            wait(4)
            XCUIDevice.shared.press(.home)
            wait(state == "stale" ? 75 : 5) // (iOS takes its time to call one old)
            keep("\(name)-island")
            // (held down it opens)
            board.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.03)).press(forDuration: 1.2)
            wait(1.5)
            let open = keep("\(name)-expanded")
            if !["missed", "cancelled", "notime", "arrived"].contains(state) {
                XCTAssertTrue(
                    hasInk(open, CGRect(x: 300, y: 66, width: 84, height: 38)),
                    "\(name): no clock in the island"
                )
                XCTAssertTrue(
                    hasInk(open, CGRect(x: 40, y: 122, width: 260, height: 40)),
                    "\(name): no line in the island"
                )
            }
            XCUIDevice.shared.press(.home)
            wait(1)
            // Notification Centre is the Lock Screen's list.
            board.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.002)).press(
                forDuration: 0.05,
                thenDragTo: board.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.9))
            )
            wait(2)
            // (until that is answered the card is not yet as it will be)
            let allow = board.buttons.matching(NSPredicate(
                format: "label IN %@",
                ["Allow", "Erlauben", "Autoriser", "Consenti"]
            )).firstMatch
            if allow.exists { allow.tap(); wait(1.5) }
            let lock = keep("\(name)-lock"), card = card(in: lock)
            XCTAssertNotNil(card, "\(name): no black card on the Lock Screen")
            if let card { XCTAssertTrue(hasInk(lock, card), "\(name): the card on the Lock Screen is empty") }
            XCUIDevice.shared.press(.home)
        }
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

    /// Something light on the island's black, at that place of the screen (points of an iPhone 17 Pro).
    @MainActor private func hasInk(_ image: UIImage, _ place: CGRect) -> Bool {
        guard let grey = grey(image, place) else { return false }
        let light = Double(grey.filter { $0 > 70 }.count) / Double(grey.count),
            black = Double(grey.filter { $0 < 20 }.count) / Double(grey.count)
        return light > 0.02 && black > 0.4
    }

    /// The black card: the highest stretch of the screen that is black for the most part, below the clock.
    @MainActor private func card(in image: UIImage) -> CGRect? {
        let w = 320, top = 100
        guard let grey = grey(image, CGRect(x: 41, y: top, width: w, height: 700)) else { return nil }
        var best = 0 ..< 0, from: Int?
        for y in 0 ... 700 {
            let isBlack = y < 700 && grey[(y * w) ..< ((y + 1) * w)].filter { $0 < 6 }.count > w * 3 / 10
            if isBlack { from = from ?? y }
            else if let a = from { if y - a > best.count { best = a ..< y }; from = nil }
        }
        return best.count > 80 ? CGRect(x: 41, y: top + best.lowerBound, width: w, height: best.count) : nil
    }

    /// How light it is there, point by point.
    @MainActor private func grey(_ image: UIImage, _ place: CGRect) -> [UInt8]? {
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
        ) else { return nil }
        let k = CGFloat(whole.width) / image.size.width
        guard let part = whole.cropping(to: CGRect(
            x: place.minX * k,
            y: place.minY * k,
            width: place.width * k,
            height: place.height * k
        )) else { return nil }
        c.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        return grey
    }
}
