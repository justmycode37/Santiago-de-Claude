// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// What iOS noted of a crash: it stays on the iPhone, a few of the newest, until somebody shares it.
struct CrashShelfTests {
    private let shelf = CrashShelf(folder: FileManager.default.temporaryDirectory
        .appending(path: "crashes-\(UUID())/deep"))
    private func at(_ s: Double) -> Date {
        Date(timeIntervalSince1970: 1_798_000_000 + s)
    }
    private func json(_ n: Int) -> Data {
        Data(#"{"n":\#(n)}"#.utf8)
    }

    @Test func nothingIsOfferedBeforeACrash() {
        #expect(!shelf.hasReport)
        shelf.keep(json(1), .hang, at: at(0))
        #expect(!shelf.hasReport, "it stood still, and went on")
        shelf.keep(json(1), .crash, at: at(1))
        #expect(shelf.hasReport)
    }

    @Test func theNewestAreKeptAndEachOnce() throws {
        for n in 1 ...
            8 { shelf.keep(json(n), .crash, at: at(Double(n))); shelf.keep(json(n), .crash, at: at(Double(n))) }
        shelf.keep(json(0), .crash, at: at(-1000)) // (one that comes late is not newer for that)
        for n in 1 ... 9 { shelf.keep(json(n), .ends, at: at(Double(100 + n))) }
        let all = try #require(try JSONSerialization.jsonObject(with: shelf.report([
            "1.0 (15)",
            "memory 612 MB"
        ])) as? [String: Any])
        #expect(
            (all["crash"] as? [[String: Int]])?.compactMap { $0["n"] } == [8, 7, 6, 5, 4],
            "the many counts do not push a crash out"
        )
        #expect((all["ends"] as? [[String: Int]])?.compactMap { $0["n"] } == [9, 8])
        #expect((all["app"] as? [String]) == ["1.0 (15)", "memory 612 MB"])
    }

    @Test func whatIsBrokenOrTooLargeDoesNoHarm() throws {
        shelf.keep(Data(), .crash, at: at(0))
        shelf.keep(Data(count: CrashShelf.largest + 1), .crash, at: at(1))
        #expect(!shelf.hasReport)
        shelf.keep(Data("{half".utf8), .crash, at: at(2))
        shelf.keep(json(3), .crash, at: .distantPast)
        shelf.keep(json(4), .crash, at: .distantFuture)
        let all = try #require(try JSONSerialization.jsonObject(with: shelf.report([])) as? [String: Any])
        #expect((all["crash"] as? [[String: Int]])?.compactMap { $0["n"] } == [4, 3])
    }

    /// As MetricKit writes it.
    @Test func onlyAnEndThatShouldNotBeCounts() {
        func ends(front: String, behind: String) -> Data {
            Data(#"{"foregroundExitData":{"cumulativeNormalAppExitCount":4,"cumulativeAppWatchdogExitCount":0\#(front)},"backgroundExitData":{"cumulativeNormalAppExitCount":2,"cumulativeMemoryPressureExitCount":7\#(behind)}}"#
                .utf8)
        }
        #expect(
            !CrashShelf.isUnusual(ends(front: "", behind: "")),
            "put away by hand, or ended in the background for the memory of others"
        )
        #expect(
            CrashShelf.isUnusual(ends(front: #","cumulativeMemoryResourceLimitExitCount":1"#, behind: "")),
            "it needed too much memory: no crash is written of that"
        )
        #expect(CrashShelf.isUnusual(ends(front: "", behind: #","cumulativeSuspendedWithLockedFileExitCount":1"#)))
        #expect(!CrashShelf.isUnusual(Data("no".utf8)))
    }
}
