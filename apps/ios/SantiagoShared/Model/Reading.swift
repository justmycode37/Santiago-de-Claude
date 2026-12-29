import Foundation

// iPhone and watch, and an app and what an earlier version of it kept, are not always of the same version: what one of them does not know is left out, and
// everything around it is still read. (A property that is added later is optional, or has its own reading.)

/// One entry of a list: nil where it cannot be read, and the ones after it still can.
nonisolated struct Readable<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

/// An enum of which a later version may know more. The compiler's own reading of a struct goes through the two functions below, so that nothing has to be written
/// out where it is used.
nonisolated protocol OpenCases: RawRepresentable, Decodable where RawValue == String {
    /// In place of one that is not known here, and of one that was not written.
    static var other: Self { get }
}

nonisolated extension KeyedDecodingContainer {
    func decode<T: OpenCases>(_: T.Type, forKey key: Key) throws -> T {
        (try? decode(String.self, forKey: key)).flatMap(T.init(rawValue:)) ?? .other
    }
    /// (one that need not be there is not there)
    func decodeIfPresent<T: OpenCases>(_: T.Type, forKey key: Key) throws -> T? {
        (try? decode(String.self, forKey: key)).flatMap(T.init(rawValue:))
    }

    /// All of a list that can be read, at most so many; empty where there is none.
    func readable<T: Decodable>(_: T.Type = T.self, forKey key: Key, most: Int = .max) -> [T] {
        ((try? decode([Readable<T>].self, forKey: key)) ?? []).lazy.compactMap(\.value).prefix(most).map(\.self)
    }
    /// The same by name.
    func readable<T: Decodable>(byName _: T.Type = T.self, forKey key: Key) -> [String: T]? {
        (try? decode([String: Readable<T>].self, forKey: key))?.compactMapValues(\.value)
    }
}

nonisolated extension OutsidePlace.Role: OpenCases { static var other: Self { .star } }
nonisolated extension OutsideDeparture.Kind: OpenCases { static var other: Self { .platform } }
/// (read only where it need not be there: an unknown trouble is none, and the watch asks for the ride's times itself)
nonisolated extension OutsideJourney.Ride.Trouble: OpenCases { static var other: Self { .cancelled } }
nonisolated extension TripNow.Tone: OpenCases { static var other: Self { .ride } }
nonisolated extension TripNow.Level: OpenCases { static var other: Self { .late } }
nonisolated extension TripNow.Clock: OpenCases { static var other: Self { .arrival } }
