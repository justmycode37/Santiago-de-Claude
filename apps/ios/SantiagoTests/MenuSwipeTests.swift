import UIKit
import XCTest
@testable import Santiago

/// Which movements of a finger bring the side menu in: across from anywhere on the page, but not where a row has to scroll.
final class MenuSwipeTests: XCTestCase {
    /// A finger at a place that goes a way, as the recognizer sees it when it decides.
    private final class Finger: UIPanGestureRecognizer {
        var at = CGPoint.zero, speed = CGPoint.zero
        override func location(in view: UIView?) -> CGPoint {
            at
        }
        override func velocity(in view: UIView?) -> CGPoint {
            speed
        }
    }

    private let menu = MenuState(), page = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 800)), finger = Finger()
    private let chips = UIScrollView(frame: CGRect(x: 0, y: 100, width: 400, height: 50))
    private lazy var swipe: MenuSwipe.Coordinator = {
        let c = MenuSwipe.Coordinator()
        (c.menu, c.isAllowed) = (menu, true)
        return c
    }()

    override func setUp() {
        chips.contentSize = CGSize(width: 900, height: 50)
        page.addSubview(chips)
        page.addGestureRecognizer(finger)
    }

    private func begins(_ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat = 0) -> Bool {
        (finger.at, finger.speed) = (CGPoint(x: x, y: y), CGPoint(x: dx, y: dy))
        return swipe.gestureRecognizerShouldBegin(finger)
    }

    func testFromTheEdgeAndFromTheMiddle() {
        XCTAssertTrue(begins(2, 400, 300))
        XCTAssertTrue(begins(200, 400, 300, 40))
        XCTAssertTrue(begins(380, 300, 300))
    }

    func testListsScrollAndTheOtherWayIsNotItsOwn() {
        XCTAssertFalse(begins(200, 400, 60, 300), "down the list")
        XCTAssertFalse(begins(200, 400, -300), "nothing to close")
        swipe.isAllowed = false
        XCTAssertFalse(begins(200, 400, 300), "the map moves, and an opened page goes back")
    }

    func testARowOfChipsGoesBackFirst() {
        chips.contentOffset.x = 120
        XCTAssertFalse(begins(200, 120, 300), "it still has something on that side")
        chips.contentOffset.x = 0
        XCTAssertTrue(begins(200, 120, 300), "it is at its beginning")
    }

    /// A card of the Now page: a swipe on it is its own, but for one from the edge of the screen. (Its rules: NowModelTests.)
    func testACardGoesFirstButNotFromTheEdge() {
        let card = CardFinger(), swipe = CardSwipe()
        (card.swipe, card.menu) = (swipe, menu)
        func takes(_ x: CGFloat, _ dx: CGFloat, _ dy: CGFloat = 0) -> Bool {
            (finger.at, finger.speed) = (CGPoint(x: x, y: 300), CGPoint(x: dx, y: dy))
            return card.gestureRecognizerShouldBegin(finger)
        }
        XCTAssertTrue(card.gestureRecognizer(finger, shouldBeRequiredToFailBy: MenuPan()), "the menu waits for it")
        XCTAssertTrue(card.gestureRecognizer(finger, shouldBeRequiredToFailBy: chips.panGestureRecognizer))
        XCTAssertTrue(takes(200, 300) && takes(200, -300))
        XCTAssertFalse(takes(10, 300))
        XCTAssertTrue(begins(10, 300, 300), "the menu's")
        XCTAssertFalse(takes(200, 40, 300), "the page scrolls")
        XCTAssertTrue(swipe.hasMoved, "and nothing is tapped as it ends")
        menu.open()
        XCTAssertFalse(takes(200, -300), "it lies over the cards")
    }

    /// Deleted by a second swipe, or gone by itself, an open card leaves none open: the others would only close it, tap after tap.
    func testAnOpenCardThatGoesLeavesNoneOpen() {
        let swipes = CardSwipes(), a = CardSwipe(), b = CardSwipe()
        swipes.settle(a, open: true, still: true)
        swipes.close(a, still: true)
        XCTAssertTrue(swipes.open === a, "a finger that moves it on does not close it")
        swipes.gone(b)
        XCTAssertTrue(swipes.open === a)
        swipes.gone(a)
        XCTAssertNil(swipes.open)
        swipes.settle(a, open: true, still: true)
        swipes.settle(b, open: true, still: true)
        XCTAssertTrue(swipes.open === b)
        XCTAssertEqual(a.x, 0, "one at a time")
    }

    /// "Undo" while the card is still on its way out: it must not come back out of sight, and deaf.
    func testACardThatComesBackBeginsAnew() {
        let swipes = CardSwipes(), old = swipes.of("home")
        XCTAssertTrue(swipes.of("home") === old)
        swipes.settle(old, open: true, still: true)
        old.leave {}
        XCTAssertTrue(old.isLeaving)
        swipes.forget("home")
        XCTAssertNil(swipes.open)
        let new = swipes.of("home")
        XCTAssertFalse(new === old)
        XCTAssertFalse(new.isLeaving)
        XCTAssertEqual(new.x, 0)
        new.fingerDown(goesAtOnce: false)
        new.finger(moved: -300)
        XCTAssertEqual(
            new.fingerUp(speed: 0),
            .open,
            "a saved address goes only with the bin, also before it is measured"
        )
    }

    func testTheTabsKeepTheFinger() {
        XCTAssertFalse(begins(100, 760, 300))
    }

    func testOpenItGoesBackOutFromAnywhere() {
        menu.open()
        XCTAssertTrue(begins(300, 400, -300))
        XCTAssertTrue(begins(100, 760, -300))
        XCTAssertFalse(begins(200, 400, 300))
    }

    func testRightToLeftIsMirrored() {
        swipe.isRightToLeft = true
        XCTAssertTrue(begins(380, 400, -300))
        XCTAssertFalse(begins(200, 400, 300))
        chips.contentOffset.x = 0
        XCTAssertFalse(begins(200, 120, -300), "the row ends on the other side")
        chips.contentOffset.x = 500
        XCTAssertTrue(begins(200, 120, -300))
    }

    func testItSaysWhenTheFingerPassesTheMiddle() {
        menu.fingerDown()
        menu.finger(moved: MenuProgress.width * 0.4, isRightToLeft: false)
        XCTAssertFalse(menu.wouldOpen)
        menu.finger(moved: MenuProgress.width * 0.6, isRightToLeft: false)
        XCTAssertTrue(menu.wouldOpen)
        menu.finger(moved: MenuProgress.width * 0.4, isRightToLeft: false)
        XCTAssertFalse(menu.wouldOpen)
        menu.fingerUp(speed: 2000, isRightToLeft: false)
        XCTAssertTrue(menu.wouldOpen && menu.isOpen, "a flick opens it all the same")
    }
}
