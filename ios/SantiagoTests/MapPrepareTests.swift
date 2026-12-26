import Foundation
import Testing
@testable import Santiago

/// The picture that has the first map's programs made before there is one (`MapWarmUp.prepare`).
@Suite(.serialized) struct MapPrepareTests {
    /// All of the ground's own areas, lines and names are in it, what they look like goes by the same properties, and nothing would be fetched.
    @Test(arguments: [MapStyle.light, .dark, .satellite]) func whatIsPreparedIsTheGroundWithNothingToFetch(style: MapStyle) throws {
        func read(_ d: Data) throws -> [String: Any] { try #require(JSONSerialization.jsonObject(with: d) as? [String: Any]) }
        let ground = try #require(style.url), json = try Data(contentsOf: ground), land = try #require(MapStyle.toPrepare(json))
        #expect(!String(decoding: land, as: UTF8.self).contains(":\\/\\/") && !String(decoding: land, as: UTF8.self).contains("://"))
        let made = try read(land), all = try #require(try read(json)["layers"] as? [[String: Any]]), layers = try #require(made["layers"] as? [[String: Any]])
        #expect(made["sprite"] == nil && made["glyphs"] == nil && (made["sources"] as? [String: Any])?.keys.sorted() == ["land"])
        for l in all where l["type"] as? String == "line" {
            let same = try #require(layers.first { $0["id"] as? String == l["id"] as? String })
            #expect(same["source"] as? String == "land" && same["filter"] == nil && same["minzoom"] == nil)
            #expect((same["paint"] as? NSDictionary) == (l["paint"] as? NSDictionary))
        }
    }

    /// MapLibre comes to an end with it, without a network. (It is not cancelled, and the map behind Now waits for it.)
    @Test func thePreparedPictureIsDrawn() async throws {
        let ground = try #require(MapStyle.light.url), file = await MapWarmUp.written(ground), land = try #require(file)
        let isDrawn = await MapWarmUp.draws(land, zoom: 15, pitch: 50)
        #expect(isDrawn)
    }
}
