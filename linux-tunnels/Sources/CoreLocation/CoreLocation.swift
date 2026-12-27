public struct CLLocationCoordinate2D: Sendable { public var latitude: Double, longitude: Double; public init(latitude: Double, longitude: Double) { (self.latitude, self.longitude) = (latitude, longitude) } }
public func CLLocationCoordinate2DIsValid(_ p: CLLocationCoordinate2D) -> Bool { abs(p.latitude) <= 90 && abs(p.longitude) <= 180 }
