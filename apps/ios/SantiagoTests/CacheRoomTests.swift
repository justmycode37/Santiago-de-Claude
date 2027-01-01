// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// What the app keeps in memory on iPhones with little of it.
struct CacheRoomTests {
    /// The system says a little less than what the iPhone is sold with.
    @Test func anIPhoneHasTheRoomOfItsMemory() {
        #expect(CacheRoom.of(memory: 3_100_000_000) == .of3 && CacheRoom.of(memory: 2_950_000_000) == .of3)
        #expect(CacheRoom.of(memory: 3_950_000_000) == .of4 && CacheRoom.of(memory: 4_294_967_296) == .of4)
        for gb in [6.0, 8, 12, 16] { #expect(CacheRoom.of(memory: UInt64(gb * 0.93e9)) == .large, "\(gb) GB") }
    }

    @Test func withMuchMemoryAllIsAsItWas() {
        let r = CacheRoom.large
        #expect(r.places == 40_000_000 && r.explore == 32_000_000)
        #expect(r.icons == 0 && r.names == 0, "no limit but their number")
    }

    @Test func lessMemoryIsNeverMoreRoom() {
        for (a, b) in [(CacheRoom.of3, CacheRoom.of4), (.of4, .large)] {
            #expect(a.places < b.places && a.explore < b.explore)
            #expect(b.icons == 0 || a.icons < b.icons)
            #expect(b.names == 0 || a.names < b.names)
            #expect(a.icons > 0 && a.names > 0)
        }
    }
}
