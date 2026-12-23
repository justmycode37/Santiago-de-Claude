// LOGIC_TEST
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Santiago

struct TileStoreTests {
    /// A service that counts what it is asked and answers what it is told.
    private nonisolated final class Service: @unchecked Sendable {
        private let lock = NSLock()
        private var asks: [String] = [], reply: (Data, Int)?
        init(_ data: Data?, _ status: Int = 200) { reply = data.map { ($0, status) } }
        var asked: [String] { lock.withLock { asks } }
        func says(_ data: Data?, _ status: Int = 200) { lock.withLock { reply = data.map { ($0, status) } } }
        func answer(_ url: URL) throws -> (Data, Int) {
            try lock.withLock {
                asks.append(url.absoluteString)
                guard let reply else { throw URLError(.notConnectedToInternet) }
                return reply
            }
        }
    }

    /// A picture of its own for each number, `extra` bytes larger than it need be.
    private static func picture(_ n: Int, extra: Int = 0) -> Data {
        TileStore.png(width: 4 + n, height: 4) { g in g.setFillColor(gray: 0.5, alpha: 1); g.fill(CGRect(x: 0, y: 0, width: 2, height: 2)) }! + Data(count: extra)
    }
    private let one = picture(1), two = picture(2)

    private let folder = FileManager.default.temporaryDirectory.appending(path: "tiles-\(UUID().uuidString)")
    private func store(_ s: Service, freshFor: TimeInterval = 100, emptyFor: TimeInterval = 100, limit: Int = 1_000_000) -> TileStore {
        TileStore(name: "t", template: "https://example.org/{z}/{x}/{y}.png", freshFor: freshFor, emptyFor: emptyFor, limit: limit, in: folder) { try s.answer($0) }
    }
    private let k = TileStore.Key(z: 14, x: 8540, y: 5800)

    @Test func aTileIsAskedForOnceAndKept() async {
        let s = Service(one)
        #expect(await store(s).tile(k) == one)
        s.says(nil) // no connection, and a new start of the app
        #expect(await store(s).tile(k) == one)
        #expect(s.asked == ["https://example.org/14/8540/5800.png"])
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func withoutAConnectionItIsAskedForAgain() async {
        let s = Service(nil), tiles = store(s)
        #expect(await tiles.tile(k) == nil)
        s.says(one, 503)
        #expect(await tiles.tile(k) == nil)
        s.says(two)
        #expect(await tiles.tile(k) == two)
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func outsideTheCountryThereIsNone() async {
        let s = Service(Data([9]), 400), tiles = store(s)
        #expect(await tiles.tile(k) == Data())
        #expect(await tiles.tile(k) == Data())
        #expect(s.asked.count == 1)
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func thatThereIsNoneIsNotBelievedForLong() async {
        let s = Service(Data([9]), 404), tiles = store(s, emptyFor: -1)
        #expect(await tiles.tile(k) == Data())
        s.says(nil)
        #expect(await tiles.tile(k) == Data())
        s.says(one)
        #expect(await tiles.tile(k) == one)
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func onlyWholePicturesAreKept() async throws {
        // (a page that says something else, and a picture that broke off)
        let s = Service(Data("<html>later</html>".utf8)), tiles = store(s)
        #expect(await tiles.tile(k) == nil)
        s.says(one.dropLast(one.count / 2))
        #expect(await tiles.tile(k) == nil)
        s.says(one)
        #expect(await tiles.tile(k) == one)
        // one damaged on the phone is fetched again
        try Data([1, 2, 3]).write(to: folder.appending(path: "Tiles/t/14-8540-5800"))
        s.says(two)
        #expect(await tiles.tile(k) == two && s.asked.count == 4)
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func oneThatWasThereIsNotGivenUpInPassing() async {
        let s = Service(one), tiles = store(s, freshFor: -1)
        _ = await tiles.tile(k)
        s.says(Data(), 404)
        for _ in 0..<3 { #expect(await tiles.tile(k) == one); try? await Task.sleep(for: .milliseconds(10)) }
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func anOldOneIsShownAndFetchedAgain() async {
        let s = Service(one), tiles = store(s, freshFor: -1)
        _ = await tiles.tile(k)
        s.says(two)
        #expect(await tiles.tile(k) == one)
        var now: Data?
        for _ in 0..<200 where now != two { try? await Task.sleep(for: .milliseconds(5)); now = await tiles.tile(k) }
        #expect(now == two)
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func theOldestGoWhenThereIsTooMuch() async throws {
        let s = Service(Self.picture(1, extra: 900)), tiles = store(s, limit: 5000)
        for n in 0..<12 { _ = await tiles.tile(.init(z: 14, x: n, y: 0)) }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Tiles/t").path)
        #expect(files.count <= 5 && files.contains("14-11-0") && !files.contains("14-0-0"))
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func nearerThanTheServiceGoesItsLastTileIsEnlarged() throws {
        // a tile whose upper right quarter is red
        let tile = try #require(TileStore.png(width: 8, height: 8) { g in
            g.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            g.fill(CGRect(x: 4, y: 4, width: 4, height: 4))
        })
        func red(_ x: Int, _ y: Int) throws -> Bool {
            let key = TileStore.Key(z: 17, x: 20 + x, y: 40 + y)
            #expect(key.parent(1) == TileStore.Key(z: 16, x: 10, y: 20))
            let part = try #require(TileStore.part(of: tile, for: key, up: 1))
            let source = try #require(CGImageSourceCreateWithData(part as CFData, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == 8 && image.height == 8)
            var pixel = [UInt8](repeating: 0, count: 4)
            let g = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            g.draw(image, in: CGRect(x: -4, y: -4, width: 8, height: 8))
            return pixel[3] > 200
        }
        #expect(try red(1, 0))
        #expect(try !red(0, 0) && !red(0, 1) && !red(1, 1))
    }
}
