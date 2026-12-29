// LOGIC_TEST
import Foundation
import ImageIO
import Testing
@testable import Santiago

/// A place's photo is decoded only when its file says that it is as large as a photo can be.
struct PictureSizeTests {
    /// A black picture as a PNG file: very short for its size.
    private static func png(_ width: Int, _ height: Int) throws -> Data {
        func word(_ v: UInt32) -> Data {
            withUnsafeBytes(of: v.bigEndian) { Data($0) }
        }
        func part(_ name: String, _ body: Data) -> Data {
            let named = Data(name.utf8) + body
            var crc = ~UInt32(0)
            for byte in named {
                crc ^= UInt32(byte)
                for _ in 0 ..< 8 { crc = crc & 1 == 1 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1 }
            }
            return word(UInt32(body.count)) + named + word(~crc)
        }
        let rows = Data(count: height * (1 + (width + 7) / 8)) // (one bit a pixel)
        var packed = Data([0x78, 0x9C])
        packed.append(try (rows as NSData).compressed(using: .zlib) as Data)
        packed.append(word(UInt32(rows.count % 65521) << 16 | 1)) // (Adler-32 of so many zeros)
        var file = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        file.append(part("IHDR", word(UInt32(width)) + word(UInt32(height)) + Data([1, 0, 0, 0, 0])))
        file.append(part("IDAT", packed))
        file.append(part("IEND", Data()))
        return file
    }

    /// Nil when the file says no size.
    private static func isSane(_ file: Data) throws -> Bool? {
        let source = try #require(CGImageSourceCreateWithData(file as CFData, nil))
        return PictureSize.stated(source).map { PictureSize.isSane(width: $0.width, height: $0.height) }
    }

    @Test func aPhotoIsDecoded() throws {
        #expect(try Self.isSane(Self.png(400, 300)) == true)
        #expect(try Self.isSane(Self.png(10_000, 10_000)) == true, "as large as one may be")
    }

    @Test func aShortFileWithAHugePictureIsNot() throws {
        let file = try Self.png(10_001, 10_000)
        #expect(file.count < 100_000)
        #expect(try Self.isSane(file) == false)
    }

    @Test func aFileThatSaysNoSizeIsNot() throws {
        #expect(try Self.isSane(Data("no picture".utf8)) == nil)
        #expect(try Self.isSane(Self.png(400, 300).prefix(30)) == nil)
    }

    @Test func sizes() {
        // (cameras and phones of 12 to 61 million pixels, a wide panorama)
        for (w, h) in [(4032, 3024), (3024, 4032), (9504, 6336), (16_000, 4000), (1, 1), (100_000_000, 1)] { #expect(
            PictureSize.isSane(width: w, height: h),
            "\(w) × \(h)"
        ) }
        for (w, h) in [(0, 10), (10, 0), (-5, -5), (60_000, 60_000), (Int.max, Int.max), (Int.max, 1), (1, Int.max)] {
            #expect(
                !PictureSize.isSane(width: w, height: h),
                "\(w) × \(h)"
            )
        }
    }

    private static func address(_ n: Int) throws -> URL {
        try #require(URL(string: "https://example.org/\(n).jpg"))
    }

    @Test func aRefusedPictureIsKnownUntilItIsForgotten() throws {
        let refused = RefusedPictures(), url = try Self.address(1), other = try Self.address(2)
        #expect(!refused.has(url))
        refused.add(url)
        #expect(refused.has(url))
        #expect(!refused.has(other))
        refused.forget()
        #expect(!refused.has(url))
    }

    @Test func onlyTheLastRefusedPicturesAreKnown() throws {
        let refused = RefusedPictures(), most = RefusedPictures.most
        let urls = try (0 ... most).map { try Self.address($0) }
        for url in urls.dropLast() { refused.add(url) }
        refused.add(urls[most - 1]) // (known already: none goes for it)
        #expect(refused.has(urls[0]))
        refused.add(urls[most])
        #expect(!refused.has(urls[0]))
        #expect(refused.has(urls[1]))
        #expect(refused.has(urls[most]))
    }

    @Test func manyTasksMayRefuseAtOnce() async throws {
        let refused = RefusedPictures(), urls = try (0 ..< 200).map { try Self.address($0) }
        await withTaskGroup(of: Void.self) { group in
            for url in urls { group.addTask { refused.add(url) } }
        }
        #expect(urls.allSatisfy { refused.has($0) })
    }
}
