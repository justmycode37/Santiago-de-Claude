import Foundation

/// How full a train is expected to be, per class, from where you board: the occupancy forecast (SBB, BLS, SOB, Thurbo,
/// zb) as transport.opendata.ch's station board passes it on (capacity1st / capacity2nd: 1 few, 2 some, 3 many). It
/// is one figure per class for the whole train, not per coach: no open source has coach-level occupancy.
nonisolated enum TrainCrowd {
    struct Forecast: Hashable, Sendable { var first: Int?; var second: Int? }

    private struct Board: Decodable {
        struct Entry: Decodable {
            struct Stop: Decodable {
                struct Prognosis: Decodable { var capacity1st: LooseString?; var capacity2nd: LooseString? }
                var departure: String?
                var platform: String?
                var prognosis: Prognosis?
            }
            var name: String?
            var number: String?
            var category: String?
            var stop: Stop?
            var capacity1st: LooseString?
            var capacity2nd: LooseString?
        }
        var stationboard: [Entry]?
    }

    static func level(_ s: LooseString?) -> Int? {
        // (Int(exactly:): "1e999" and "nan" are numbers to Double, and Int() of them stops the app)
        guard let v = s.flatMap({ Int($0.value) ?? Double($0.value).flatMap { Int(exactly: $0.rounded(.towardZero)) } }), (1...3).contains(v) else { return nil }
        return v
    }

    /// The forecast for train `number` leaving `uic` at `departure`; nil when the board does not have it.
    static func forecast(uic: String, number: String, departure: Date, session: URLSession = SearchHTTP.session) async -> Forecast? {
        try? await ask(uic: uic, number: number, departure: departure, session: session)
    }

    /// The same, and throws where the board could not be had.
    static func ask(uic: String, number: String, departure: Date, session: URLSession = SearchHTTP.session) async throws -> Forecast? {
        guard let num = Int(number), num > 0 else { return nil }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(identifier: "Europe/Zurich")
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        var c = URLComponents(string: "https://transport.opendata.ch/v1/stationboard")!
        c.queryItems = [URLQueryItem(name: "id", value: uic), URLQueryItem(name: "datetime", value: fmt.string(from: departure.addingTimeInterval(-60))),
                        URLQueryItem(name: "limit", value: "40"), URLQueryItem(name: "transportations[]", value: "train")]
        guard let url = c.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        let board = try JSONDecoder().decode(Board.self, from: await session.data(for: req).0)
        return pick(board.stationboard ?? [], number: num)
    }

    private static func pick(_ entries: [Board.Entry], number: Int) -> Forecast? {
        guard let hit = entries.first(where: { Int($0.name ?? "") == number || Int($0.number ?? "") == number }) else { return nil }
        let f = Forecast(first: level(hit.stop?.prognosis?.capacity1st ?? hit.capacity1st), second: level(hit.stop?.prognosis?.capacity2nd ?? hit.capacity2nd))
        return f.first == nil && f.second == nil ? nil : f
    }
}
