import SwiftUI
import XCTest
@testable import Santiago

/// How the sheet moves by itself, frame by frame: the web's curve and time (`--sheet-slide` in travel.css), and `dismissSheet` in src/app/sheet.ts.
final class SheetMotionTests: XCTestCase {
    private var window: UIWindow!

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
    }

    struct Shown: View {
        @Bindable var state: State
        @Observable final class State { var detent = SheetDetent.low; var isLeaving = false; var isGone = false; var isOnTop = true; var hasFoot = false; var height = 874.0; var safeBottom = 34.0 }
        var body: some View {
            BottomSheet(kind: .home, space: SheetSpace(screen: CGSize(width: 402, height: state.height), safeTop: 62, safeBottom: state.safeBottom), detent: $state.detent,
                        isLeaving: state.isLeaving, isOnTop: state.isOnTop, onGone: { state.isGone = true }) {
                if state.hasFoot { Color.clear.sheetFoot { Text(verbatim: "Start").frame(height: 60) } } else { Color.clear }
            }.ignoresSafeArea()
        }
    }

    /// `cubic-bezier(x1, y1, x2, y2)` at a part of its time, as CSS has it.
    private func curve(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, at x: Double) -> Double {
        func bezier(_ a: Double, _ b: Double, _ t: Double) -> Double { 3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * b + t * t * t }
        var low = 0.0, high = 1.0
        for _ in 0..<40 { let t = (low + high) / 2; if bezier(x1, x2, t) < x { low = t } else { high = t } }
        return bezier(y1, y2, (low + high) / 2)
    }

    /// Where the sheet is seen, with the time, until it has rested for a while.
    private func watch(_ panel: UIView) async throws -> [(time: Double, y: Double)] {
        var seen: [(time: Double, y: Double)] = []
        let start = CACurrentMediaTime()
        while CACurrentMediaTime() - start < 0.7 {
            seen.append((CACurrentMediaTime(), Double(panel.layer.presentation()?.affineTransform().ty ?? panel.transform.ty)))
            try await Task.sleep(for: .milliseconds(8))
        }
        return seen
    }

    /// What was seen lies on the curve. Where it began is not known to the frame: the start that fits best is taken, within two frames of the first move.
    private func fits(_ seen: [(time: Double, y: Double)], from: Double, to: Double, duration: Double, _ shape: (Double) -> Double, _ line: UInt = #line) throws {
        let first = try XCTUnwrap(seen.first { abs($0.y - from) > 0.5 }, "it never moved", line: line).time
        let worst = (-50...5).map { ms in
            let start = first + Double(ms) / 1000
            return seen.map { abs(from + (to - from) * shape(min(1, max(0, ($0.time - start) / duration))) - $0.y) }.max() ?? .infinity
        }.min() ?? .infinity
        XCTAssertGreaterThan(seen.count { abs($0.y - from) > 0.5 && abs($0.y - to) > 0.5 }, 5, "too few looks to say", line: line)
        // (a look can be a frame old: at its fastest the sheet goes 40 points in one)
        XCTAssertLessThan(worst, 45, "points off the curve", line: line)
        XCTAssertEqual(seen.last?.y ?? 0, to, accuracy: 0.5, line: line)
    }

    /// The sheet's view once it has come up: in it first what moves, then the foot.
    private func sheet(_ state: Shown.State) async throws -> UIView {
        window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        let host = UIHostingController(rootView: Shown(state: state))
        window.rootViewController = host
        window.isHidden = false
        func sheet(_ c: UIViewController) -> BottomSheetController? { c as? BottomSheetController ?? c.children.lazy.compactMap { sheet($0) }.first }
        for _ in 0..<100 where sheet(host)?.view.subviews.first == nil { try await Task.sleep(for: .milliseconds(20)) }
        let view = try XCTUnwrap(sheet(host)?.view)
        try await Task.sleep(for: .seconds(1))
        return view
    }

    /// It is closed while the screen has no size yet, as the app starts: it says that it has gone all the same, each time.
    func testASheetClosedBeforeTheScreenHasASizeIsGone() async throws {
        let state = Shown.State()
        state.height = 0
        _ = try await sheet(state)
        for _ in 0..<2 {
            XCTAssertFalse(state.isGone)
            state.isLeaving = true
            for _ in 0..<100 where !state.isGone { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(state.isGone)
            state.isLeaving = false
            try await Task.sleep(for: .milliseconds(100))
            state.isGone = false
        }
    }

    /// The sheet comes back while it is still going: so does the button at its foot.
    func testTheFootComesBackWithTheSheet() async throws {
        let state = Shown.State()
        state.hasFoot = true
        let view = try await sheet(state)
        XCTAssertEqual(view.subviews.count, 2)
        let foot = try XCTUnwrap(view.subviews.last)
        XCTAssertEqual(foot.transform, .identity)
        state.isLeaving = true
        for _ in 0..<40 where foot.transform.ty == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertGreaterThan(foot.transform.ty, 0, "it goes down with the sheet")
        state.isLeaving = false
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(state.isGone)
        XCTAssertTrue(view.subviews.last === foot)
        XCTAssertEqual(foot.transform, .identity)
    }

    /// What the system keeps free below changes while the button is there: it goes along with that, and is not left standing in the middle of the screen.
    func testTheFootKeepsClearOfWhatIsBelowIt() async throws {
        let state = Shown.State()
        (state.hasFoot, state.safeBottom) = (true, 342)
        let view = try await sheet(state), foot = try XCTUnwrap(view.subviews.last)
        for safeBottom in [342.0, 34, 90] {
            state.safeBottom = safeBottom
            for _ in 0..<100 where abs(foot.bounds.height - 60 - safeBottom) > 0.5 { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(foot.bounds.height, 60 + safeBottom, accuracy: 0.5)
        }
    }

    /// VoiceOver reads a row that lies below the edge of the screen: the sheet comes up for it, unless something lies over it.
    func testItComesUpForWhatIsReadBelowTheScreen() async throws {
        let state = Shown.State()
        let view = try await sheet(state)
        func read(at y: CGFloat) async throws {
            let row = UIAccessibilityElement(accessibilityContainer: view)
            row.accessibilityFrame = CGRect(x: 0, y: y, width: 300, height: 44)
            NotificationCenter.default.post(name: UIAccessibility.elementFocusedNotification, object: nil, userInfo: [UIAccessibility.focusedElementUserInfoKey: row])
            try await Task.sleep(for: .milliseconds(100))
        }
        let edge = window.bounds.maxY
        try await read(at: edge - 60)
        XCTAssertEqual(state.detent, .low, "it is seen")
        state.isOnTop = false
        try await Task.sleep(for: .milliseconds(100))
        try await read(at: edge + 60)
        XCTAssertEqual(state.detent, .low, "a row of the page over it")
        state.isOnTop = true
        try await Task.sleep(for: .milliseconds(100))
        try await read(at: edge + 60)
        XCTAssertEqual(state.detent, .full)
    }

    func testItMovesOnTheWebsCurve() async throws {
        let state = Shown.State()
        let view = try await sheet(state), panel = try XCTUnwrap(view.subviews.first)
        let low = Double(panel.transform.ty)
        state.detent = .full
        try fits(try await watch(panel), from: low, to: 126, duration: 0.32) { curve(0.22, 0.8, 0.22, 1, at: $0) }
        state.isLeaving = true
        try fits(try await watch(panel), from: 126, to: 874 + 24, duration: 0.22) { curve(0.4, 0, 0.7, 1, at: $0) }
        XCTAssertTrue(state.isGone)
    }
}
