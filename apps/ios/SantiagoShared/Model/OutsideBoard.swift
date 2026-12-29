import Foundation

/// A departure as the widgets show it, read from the engine's answer without its 11,000 generated lines (`PbReader`). It is the same as
/// the app's own board makes of it (`DepartureBoard.board`): OutsideBoardTests compares the two.
nonisolated struct OutsideDeparture: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case platform, bay, pier }

    /// When it is expected to leave and when it was planned to, in Unix seconds (0: not known).
    var dep: UInt32
    var aimed: UInt32
    var live: Bool
    var cancelled: Bool
    var category: String
    var number: String
    var `operator`: String
    /// Where it goes: its headsign, else the direction.
    var to: String
    /// "7", "7AB", "H"; nil at a stop without them.
    var platform: String?
    /// The planned one, where it leaves from another today.
    var planned: String?
    var kind: Kind
    /// Whether `to` is its headsign: only that tells lines of the same number apart.
    var isSigned = true

    var date: Date { Date(timeIntervalSince1970: TimeInterval(dep)) }
    var line: ShownLine { ShownLine(category: category, number: number, operator: `operator`, to: isSigned ? to : "") }
    var late: Int { live && aimed > 0 ? max(0, OutsideClock.delay(dep, aimed)) : 0 }
    var time: String { OutsideClock.hm(date) }

    /// All of it in one sentence, for VoiceOver.
    func spoken(_ w: OutsideWords) -> String {
        var parts = [time, "\(w.mode(line.mode)) \(line.label)", OutsideWords.fill(w.to, to)]
        if cancelled { parts.append(w.cancelled) } else if late > 0 { parts.append(OutsideWords.fill(
            w.late,
            String(late)
        )) }
        if let platform { parts.append("\(w.noun(kind)) \(platform)"); if let planned { parts.append(OutsideWords.fill(
            w.instead,
            planned
        )) } }
        return parts.joined(separator: ", ")
    }
}

nonisolated enum OutsideClock {
    static func delay(_ expected: UInt32, _ planned: UInt32) -> Int {
        Int(expected / 60) - Int(planned / 60)
    }
    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Europe/Zurich")
        f.dateFormat = "HH:mm"
        return f
    }()
    /// "14:05" in Swiss time, as everywhere in the app.
    static func hm(_ d: Date) -> String {
        format.string(from: d)
    }
    /// "Thu 31 Dec", as the app says it (`SwissTime.day`), in the language of whoever runs this.
    static func day(_ d: Date,
                    locale: Locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")) -> String
    {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "Europe/Zurich")
        if locale.language.languageCode == .english {
            f.locale = Locale(identifier: "en_GB")
            f.dateFormat = "EEE d MMM"
        } else {
            f.locale = locale
            f.setLocalizedDateFormatFromTemplate("EEEdMMM")
        }
        return f.string(from: d)
    }
    /// From 23 to 5 o'clock, when little runs.
    static func isNight(_ d: Date) -> Bool {
        Int(hm(d).prefix(2)).map { $0 >= 23 || $0 < 5 } ?? false
    }
}

/// A stop's board as a widget keeps it: the last answer, when it came, and what has gone wrong since.
nonisolated struct KeptBoard: Codable, Equatable, Sendable {
    var departures: [OutsideDeparture] = []
    /// When they were read; nil: never yet.
    var at: Date?
    /// When it was asked last, and how often in a row that failed.
    var tried: Date
    var fails = 0
    /// The engine does not know the stop.
    var isUnknown = false
    /// The last failure was the network's, not the engine's.
    var isOffline = false
    /// How often in a row an answer said nothing new.
    var same = 0
    /// They are by the timetable alone: there was no live data. nil: there was, or nobody has looked.
    var isPlan: Bool?

    /// The board after an ask.
    func after(_ answer: Result<[OutsideDeparture], Error>, now: Date) -> KeptBoard {
        switch answer {
        case .success(let d):
            var b = KeptBoard(
                departures: d.filter { $0.date < now.addingTimeInterval(Self.keepsS) },
                at: now,
                tried: now
            )
            let old = upcoming(now), new = b.upcoming(now)
            if fails == 0, at != nil, new.count >= old.count, zip(old, new).allSatisfy(==) { b.same = same + 1 }
            return b
        case .failure(let e):
            var b = self
            (b.tried, b.fails, b.isUnknown, b.isOffline, b.same) = (
                now,
                fails + 1,
                (e as? OutsideBoardError) == .unknownStop,
                e is URLError,
                0
            )
            return b
        }
    }
    /// What leaves later is not kept.
    static let keepsS = 12 * 3600.0

    /// Those not gone yet, soonest first; one leaving now stays half a minute.
    func upcoming(_ now: Date) -> [OutsideDeparture] {
        departures
            .filter { $0.date >= now.addingTimeInterval(-Self.staysS) }.sorted { $0.dep < $1.dep }
    }
    static let staysS = 30.0

    // MARK: What it says

    /// "As of 09:41", "No connection · as of 09:41". (An engine that gives no answer is not a missing connection: the age says enough.)
    func status(_ w: OutsideWords) -> String {
        if isUnknown { return "" }
        let time = at.map(OutsideClock.hm)
        if fails > 0, isOffline { return time.map { OutsideWords.fill(w.offlineAsOf, $0) } ?? w.offline }
        return time.map { OutsideWords.fill(w.asOf, $0) } ?? ""
    }
    /// In place of the departures, where none is left to show.
    func empty(_ w: OutsideWords) -> String {
        isUnknown ? w.unknown : fails > 0 || at == nil ? w.failed : departures
            .isEmpty ? w.noDepartures : w.ranOut
    }

    // MARK: When

    /// The most pictures made ahead, and how far they are apart at least: an hour or more, long after the next ask should have come.
    static let maxEntries = 60, apartS = 60.0

    /// When the picture changes by itself: now, and each time a departure has gone (within a minute). However late iOS lets the widget ask
    /// again, none that has gone stays: the board that comes with the dates lists only those that go before the last of them, so that nothing
    /// is left in the last picture ("Tap for new departures.").
    func ahead(from now: Date) -> (board: KeptBoard, dates: [Date]) {
        var dates = [now], listed: [OutsideDeparture] = []
        for d in upcoming(now) {
            let gone = d.date.addingTimeInterval(Self.staysS + 1), last = dates.last ?? now
            if gone > last {
                if dates.count == Self.maxEntries { break }
                dates.append(max(gone, last.addingTimeInterval(Self.apartS)))
            }
            listed.append(d)
        }
        var board = self
        if !listed.isEmpty { board.departures = listed }
        return (board, dates)
    }

    /// When to ask again. iOS gives a widget some 40 to 70 asks a day, so: every 20 minutes while delays are known, else every half an hour,
    /// ten minutes later each time nothing was new, and once an hour at night, but sooner where the list ends before. Half an hour before the
    /// first departure where that is a while away, at the latest after three hours; after a failure in 5, 10, 20, 30 minutes.
    func nextAsk(_ now: Date) -> Date {
        if isUnknown { return now.addingTimeInterval(6 * 3600) }
        if fails > 0 { return now.addingTimeInterval(min(5 * pow(2, Double(min(fails, 4) - 1)), 30) * 60) }
        let next = upcoming(now), hour = 3600.0
        guard let first = next.first, let last = next.last else { return now.addingTimeInterval(hour) }
        let least = next.contains(where: \.live) ? 20 * 60.0 : 30 * 60
        let every = OutsideClock.isNight(now) ? hour : min(least + Double(same) * 600, hour)
        let ends = last.date.timeIntervalSince(now) + Self.staysS
        return now.addingTimeInterval(max(
            least,
            min(every, ends),
            min(first.date.timeIntervalSince(now) - 1800, 3 * hour)
        ))
    }
}

nonisolated enum OutsideBoardError: Error, Equatable {
    /// The engine has no stop of that id.
    case unknownStop
    /// No answer, or not one of the engine's.
    case noAnswer(String)
}

/// The one line for all asks of a picture, so that only the first has to connect. Not kept longer: an extension is put to sleep in between, and a line
/// from before that may be dead. Nothing of it is kept on disk, and no cookie follows.
nonisolated struct OutsideLine: Sendable {
    private let session: URLSession
    private let ends: ContinuousClock.Instant

    init(timeoutS: Double = OutsideBoard.timeoutS) {
        session = Self.session(timeoutS: timeoutS)
        ends = ContinuousClock.now + .seconds(timeoutS)
    }

    static func session(timeoutS: Double) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        (config.urlCache, config.httpShouldSetCookies, config.httpCookieAcceptPolicy, config.waitsForConnectivity) = (
            nil,
            false,
            .never,
            false
        )
        config.timeoutIntervalForResource = timeoutS
        return URLSession(configuration: config)
    }

    /// Each ask, its body too, has what the ones before it have left of the time; with nothing left it fails at once.
    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let left = ContinuousClock.now.duration(to: ends) / .seconds(1)
        guard left > 0.5 else { throw URLError(.timedOut) }
        var request = request
        request.timeoutInterval = min(request.timeoutInterval, left)
        let ask = request, session = self.session
        // (a request's own timeout begins anew with every byte)
        return try await Self.until(ends) {
            let (bytes, response) = try await session.bytes(for: ask)
            return (try await OutsideBoard.whole(bytes, expected: response.expectedContentLength), response)
        }
    }

    /// What comes of it by then; after that it is given up.
    static func until<T: Sendable>(
        _ end: ContinuousClock.Instant,
        _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(until: end, clock: .continuous)
                throw URLError(.timedOut)
            }
            guard let first = try await group.next() else { throw URLError(.timedOut) }
            return first
        }
    }

    func close() {
        session.invalidateAndCancel()
    }
}

/// Engine/Departures as the widgets ask it: one gRPC-Web call, its protobuf written and read here.
nonisolated enum OutsideBoard {
    static let limit: UInt32 = 200
    /// For all asks of one picture together: a first connection may take 10 to 15 s, and iOS gives a widget about half a minute.
    static let timeoutS = 25.0
    static let maxBytes = 1_000_000

    /// The same over a line of its own.
    static func load(_ stop: OutsideStop, engine: String) async -> Result<[OutsideDeparture], Error> {
        let line = OutsideLine()
        defer { line.close() }
        return await load(stop, engine: engine, send: line.send)
    }

    /// A stop's departures; the id that it has as part of a station first, then the one it has by itself.
    static func load(
        _ stop: OutsideStop,
        engine: String,
        send: (URLRequest) async throws -> (Data, URLResponse)
    ) async -> Result<[OutsideDeparture], Error> {
        await answer(stop, engine: engine, send: send).map(\.departures)
    }
    /// The same, and whether there is any live data at the moment.
    static func answer(
        _ stop: OutsideStop,
        engine: String,
        send: (URLRequest) async throws -> (Data, URLResponse)
    ) async -> Result<(departures: [OutsideDeparture], isLive: Bool), Error> {
        for station in stop.stations {
            guard let request = request(station: station, engine: engine)
            else { return .failure(OutsideBoardError.noAnswer("no address")) }
            do {
                let (data, response) = try await send(request)
                let message = try message(data, response)
                return .success((try departures(message), try isLive(message)))
            } catch OutsideBoardError.unknownStop { continue } catch { return .failure(error) }
        }
        return .failure(OutsideBoardError.unknownStop)
    }

    /// The whole body, unless it is larger than any answer of the engine's: that is given up before it fills the widget's small memory.
    static func whole<S: AsyncSequence>(_ bytes: S, expected: Int64) async throws -> Data where S.Element == UInt8 {
        guard expected <= Int64(maxBytes) else { throw OutsideBoardError.noAnswer("too large") }
        var data = Data()
        for try await b in bytes {
            data.append(b)
            if data.count > maxBytes { throw OutsideBoardError.noAnswer("too large") }
        }
        return data
    }

    static func request(station: String, engine: String) -> URLRequest? {
        var message = PbWriter()
        message.string(1, station) // at.station
        message.varint(4, UInt64(limit)) // limit
        return request("Departures", message, engine: engine)
    }

    /// One call of the engine's.
    static func request(_ call: String, _ message: PbWriter, engine: String) -> URLRequest? {
        guard let base = URL(string: engine), let scheme = base.scheme, ["http", "https"].contains(scheme),
              base.host() != nil else { return nil }
        var r = URLRequest(url: base.appending(path: "kante.v1.Engine/\(call)"), timeoutInterval: timeoutS)
        r.httpMethod = "POST"
        r.setValue("application/grpc-web+proto", forHTTPHeaderField: "Content-Type")
        r.setValue("application/grpc-web+proto", forHTTPHeaderField: "Accept")
        r.setValue("1", forHTTPHeaderField: "X-Grpc-Web")
        let n = message.bytes.count
        r
            .httpBody =
            Data([0, UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)] + message.bytes)
        return r
    }

    static func read(_ data: Data, _ response: URLResponse) throws -> [OutsideDeparture] {
        try departures(try message(
            data,
            response
        ))
    }

    /// The message of an answer, whatever was asked.
    static func message(_ data: Data, _ response: URLResponse) throws -> ArraySlice<UInt8> {
        guard let http = response as? HTTPURLResponse else { throw OutsideBoardError.noAnswer("no response") }
        try check(http.value(forHTTPHeaderField: "grpc-status"))
        guard http.statusCode == 200 else { throw OutsideBoardError.noAnswer("HTTP \(http.statusCode)") }
        // (not the engine: a Wi-Fi's sign-in page, say)
        guard http.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("application/grpc-web") == true,
              data.count <= maxBytes else { throw OutsideBoardError.noAnswer("not the engine's") }
        return try message(in: [UInt8](data))
    }

    /// INVALID_ARGUMENT and NOT_FOUND: the engine has no such stop. Any other is a failure.
    private static func check(_ status: String?) throws {
        guard let s = status?.trimmingCharacters(in: .whitespaces), s != "0" else { return }
        throw ["3", "5"].contains(s) ? OutsideBoardError.unknownStop : OutsideBoardError.noAnswer("grpc-status \(s)")
    }

    /// The message in a gRPC-Web body: frames of a flag, a length and the bytes, the last one the trailers with the status.
    static func message(in body: [UInt8]) throws -> ArraySlice<UInt8> {
        var at = 0, message: ArraySlice<UInt8>?, isWhole = false
        while body.count - at >= 5 {
            let length = body[at + 1 ... at + 4].reduce(0) { $0 << 8 | Int($1) }, from = at + 5
            guard length <= body.count - from else { break }
            let bytes = body[from ..< from + length]
            if body[at] & 0x80 != 0 {
                isWhole = true
                for line in String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline) {
                    let kv = line.split(separator: ":", maxSplits: 1)
                    if kv.count == 2,
                       kv[0].trimmingCharacters(in: .whitespaces)
                           .lowercased() == "grpc-status" { try check(String(kv[1])) }
                }
            } else if message == nil { message = bytes }
            at = from + length
        }
        guard isWhole, at == body.count, let message else { throw OutsideBoardError.noAnswer("cut off") }
        return message
    }

    /// DeparturesResponse: realtime (4).
    static func isLive(_ bytes: ArraySlice<UInt8>) throws -> Bool {
        var r = PbReader(bytes)
        while let f = try r.next() { if f.number == 4 { return f.varint != 0 } }
        return false
    }

    /// DeparturesResponse: quays (2) and departures (3), soonest first.
    static func departures(_ bytes: ArraySlice<UInt8>) throws -> [OutsideDeparture] {
        var r = PbReader(bytes), quays: [String: Quay] = [:], raw: [PbReader] = []
        while let f = try r.next() {
            switch f.number {
            case 2:
                let q = try Quay(f.message())
                if quays[q.id] == nil { quays[q.id] = q }
            case 3: raw.append(try f.message())
            default: break
            }
        }
        return try raw.map { try OutsideDeparture($0, quays: quays) }.enumerated()
            .sorted { ($0.element.dep, $0.offset) < (
                $1.element.dep,
                $1.offset
            ) }.map(\.element)
    }

    /// Quay: id 1, label 5, sectors 6, precision 9 (3: only the station is known).
    struct Quay {
        var id = "", label = "", sectors = "", precision: UInt64 = 0
        static let stationOnly: UInt64 = 3
        init(_ message: PbReader) throws {
            var r = message
            while let f = try r.next() {
                switch f.number {
                case 1: id = try f.string()
                case 5: label = try f.string()
                case 6: sectors = try f.string()
                case 9: precision = f.varint
                default: break
                }
            }
        }
    }
}

nonisolated extension OutsideDeparture {
    /// Departure: line 1 (name 1, category 2, mode 3, operator 4), headsign 2, number 3, dep 7, aimed_dep 8, live 9, cancelled 10, quay_id 11,
    /// planned_label 12, towards 13.
    fileprivate init(_ message: PbReader, quays: [String: OutsideBoard.Quay]) throws {
        var r = message
        var name = "", own = "", mode: UInt64 = 0, op = "", headsign = "", towards = "", trip = "", quayID = "",
            plannedLabel = ""
        var dep: UInt64 = 0, aimed: UInt64 = 0, live = false, cancelled = false
        while let f = try r.next() {
            switch f.number {
            case 1:
                var l = try f.message()
                while let g = try l.next() {
                    switch g.number {
                    case 1: name = try g.string()
                    case 2: own = try g.string()
                    case 3: mode = g.varint
                    case 4: op = try g.string()
                    default: break
                    }
                }
            case 2: headsign = try f.string()
            case 3: trip = try f.string()
            case 7: dep = f.varint
            case 8: aimed = f.varint
            case 9: live = f.varint != 0
            case 10: cancelled = f.varint != 0
            case 11: quayID = try f.string()
            case 12: plannedLabel = try f.string()
            case 13: towards = try f.string()
            default: break
            }
        }
        // (the line as the badges read it, and the platform: as `DepartureBoard.board` has them)
        let upper = own.uppercased(), cat = LineColors.shownCategory(as: LineMode(engine: mode), upper),
            road = mode == 2 || mode == 3
        let rest = !road && !cat.isEmpty && cat == upper && name.uppercased()
            .hasPrefix(cat.uppercased()) ? String(name.dropFirst(cat.count)).trimmingCharacters(in: .whitespaces) : name
        let quay = quays[quayID], label = quay?.label ?? ""
        var platform: String?
        if let quay, !label.isEmpty, quay.precision != OutsideBoard.Quay.stationOnly { platform = label + quay.sectors }
        self.init(
            dep: UInt32(clamping: dep),
            aimed: UInt32(clamping: aimed),
            live: live,
            cancelled: cancelled,
            category: cat,
            number: !rest.isEmpty ? rest : road ? "" : trip,
            operator: op,
            to: headsign.isEmpty ? towards : headsign,
            platform: platform,
            planned: !plannedLabel.isEmpty && PlatformPack.platformKey(plannedLabel) != PlatformPack
                .platformKey(label) ? plannedLabel : nil,
            kind: mode == 5 ? .pier : [2, 3, 4, 10].contains(mode) ? .bay : .platform,
            isSigned: !headsign.isEmpty
        )
    }
}

nonisolated extension LineMode {
    /// The engine's `Mode`; nil where it does not say.
    init?(engine m: UInt64) {
        switch m {
        case 0: return nil
        case 1, 8: self = .train
        case 2, 4: self = .tram
        case 5: self = .boat
        case 6, 7, 9: self = .cable
        default: self = .bus
        }
    }
}

// MARK: - Protobuf

/// Just enough protobuf to read an answer: the fields of a message one after the other. A length past its end or a kind of field the
/// engine does not send throws (a broken answer, not a loop).
nonisolated struct PbReader {
    struct Field {
        var number: Int
        /// The value of a varint field.
        var varint: UInt64 = 0
        /// The bytes of a text or a message.
        var bytes: ArraySlice<UInt8>?
        /// The value of a `uint32`, and of an `int32`: of a broken answer's larger number the last four bytes, as every reader of protobuf takes it.
        var uint32: UInt32 { UInt32(truncatingIfNeeded: varint) }
        var int32: Int32 { Int32(truncatingIfNeeded: varint) }
        func string() throws -> String {
            String(decoding: try payload(), as: UTF8.self)
        }
        func message() throws -> PbReader {
            PbReader(try payload())
        }
        private func payload() throws -> ArraySlice<UInt8> {
            guard let bytes else { throw OutsideBoardError.noAnswer("broken") }
            return bytes
        }
    }

    private var rest: ArraySlice<UInt8>
    init(_ bytes: ArraySlice<UInt8>) {
        rest = bytes
    }

    mutating func next() throws -> Field? {
        guard !rest.isEmpty else { return nil }
        let tag = try varint(), number = Int(truncatingIfNeeded: tag >> 3)
        switch tag & 7 {
        case 0: return Field(number: number, varint: try varint())
        case 1: return Field(number: number, bytes: try take(8))
        case 2: return Field(number: number, bytes: try take(Int(clamping: try varint())))
        case 5: return Field(number: number, bytes: try take(4))
        default: throw OutsideBoardError.noAnswer("broken")
        }
    }

    private mutating func varint() throws -> UInt64 {
        var v: UInt64 = 0, shift: UInt64 = 0
        while let b = rest.popFirst(), shift < 64 {
            v |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { return v }
            shift += 7
        }
        throw OutsideBoardError.noAnswer("broken")
    }

    private mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
        guard n <= rest.count else { throw OutsideBoardError.noAnswer("broken") }
        defer { rest = rest.dropFirst(n) }
        return rest.prefix(n)
    }
}

nonisolated struct PbWriter {
    private(set) var bytes: [UInt8] = []
    mutating func varint(_ field: Int, _ value: UInt64) {
        put(UInt64(field << 3)); put(value)
    }
    mutating func string(_ field: Int, _ s: String) {
        put(field, s.utf8)
    }
    /// A message in this one, also an empty one: it says that it is there.
    mutating func message(_ field: Int, _ m: PbWriter) {
        put(field, m.bytes)
    }
    /// A message that is written already.
    mutating func message(_ field: Int, _ written: Data) {
        put(field, written)
    }
    /// `sfixed32`
    mutating func fixed(_ field: Int, _ value: Int32) {
        put(UInt64(field << 3 | 5))
        bytes += withUnsafeBytes(of: value.littleEndian, Array.init)
    }
    private mutating func put(_ field: Int, _ payload: some Collection<UInt8>) {
        put(UInt64(field << 3 | 2))
        put(UInt64(payload.count))
        bytes += payload
    }
    private mutating func put(_ value: UInt64) {
        var v = value
        while v >= 0x80 { bytes.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
        bytes.append(UInt8(v))
    }
}
