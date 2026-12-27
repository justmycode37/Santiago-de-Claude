import Foundation
public typealias F = BinaryFloatingPoint
@inlinable public func simd_dot<T: F>(_ a: SIMD2<T>, _ b: SIMD2<T>) -> T { a.x * b.x + a.y * b.y }
@inlinable public func simd_dot<T: F>(_ a: SIMD3<T>, _ b: SIMD3<T>) -> T { a.x * b.x + a.y * b.y + a.z * b.z }
@inlinable public func simd_length_squared<T: F>(_ a: SIMD2<T>) -> T { simd_dot(a, a) }
@inlinable public func simd_length_squared<T: F>(_ a: SIMD3<T>) -> T { simd_dot(a, a) }
@inlinable public func simd_length<T: F>(_ a: SIMD2<T>) -> T { simd_dot(a, a).squareRoot() }
@inlinable public func simd_length<T: F>(_ a: SIMD3<T>) -> T { simd_dot(a, a).squareRoot() }
@inlinable public func simd_distance<T: F>(_ a: SIMD2<T>, _ b: SIMD2<T>) -> T { simd_length(a - b) }
@inlinable public func simd_distance<T: F>(_ a: SIMD3<T>, _ b: SIMD3<T>) -> T { simd_length(a - b) }
@inlinable public func simd_distance_squared<T: F>(_ a: SIMD2<T>, _ b: SIMD2<T>) -> T { simd_length_squared(a - b) }
@inlinable public func simd_distance_squared<T: F>(_ a: SIMD3<T>, _ b: SIMD3<T>) -> T { simd_length_squared(a - b) }
@inlinable public func simd_normalize<T: F>(_ a: SIMD2<T>) -> SIMD2<T> { a / simd_length(a) }
@inlinable public func simd_normalize<T: F>(_ a: SIMD3<T>) -> SIMD3<T> { a / simd_length(a) }
@inlinable public func simd_cross<T: F>(_ a: SIMD2<T>, _ b: SIMD2<T>) -> SIMD3<T> { SIMD3(0, 0, a.x * b.y - a.y * b.x) }
@inlinable public func simd_cross<T: F>(_ a: SIMD3<T>, _ b: SIMD3<T>) -> SIMD3<T> { SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
@inlinable public func simd_min<T: F>(_ a: SIMD2<T>, _ b: SIMD2<T>) -> SIMD2<T> { SIMD2(min(a.x, b.x), min(a.y, b.y)) }
@inlinable public func simd_min<T: F>(_ a: SIMD3<T>, _ b: SIMD3<T>) -> SIMD3<T> { SIMD3(min(a.x, b.x), min(a.y, b.y), min(a.z, b.z)) }
@inlinable public func simd_max<T: F>(_ a: SIMD2<T>, _ b: SIMD2<T>) -> SIMD2<T> { SIMD2(max(a.x, b.x), max(a.y, b.y)) }
@inlinable public func simd_max<T: F>(_ a: SIMD3<T>, _ b: SIMD3<T>) -> SIMD3<T> { SIMD3(max(a.x, b.x), max(a.y, b.y), max(a.z, b.z)) }
@inlinable public func simd_abs<T: F>(_ a: SIMD2<T>) -> SIMD2<T> { SIMD2(abs(a.x), abs(a.y)) }
@inlinable public func simd_abs<T: F>(_ a: SIMD3<T>) -> SIMD3<T> { SIMD3(abs(a.x), abs(a.y), abs(a.z)) }
@inlinable public func simd_abs<T: F>(_ a: SIMD4<T>) -> SIMD4<T> { SIMD4(abs(a.x), abs(a.y), abs(a.z), abs(a.w)) }
@inlinable public func simd_reduce_max<T: F>(_ a: SIMD2<T>) -> T { max(a.x, a.y) }
@inlinable public func simd_reduce_max<T: F>(_ a: SIMD3<T>) -> T { max(a.x, a.y, a.z) }
@inlinable public func simd_reduce_max<T: F>(_ a: SIMD4<T>) -> T { max(a.x, a.y, a.z, a.w) }

@inlinable public func simd_min(_ a: SIMD2<Int32>, _ b: SIMD2<Int32>) -> SIMD2<Int32> { pointwiseMin(a, b) }
@inlinable public func simd_min(_ a: SIMD3<Int32>, _ b: SIMD3<Int32>) -> SIMD3<Int32> { pointwiseMin(a, b) }
@inlinable public func simd_max(_ a: SIMD2<Int32>, _ b: SIMD2<Int32>) -> SIMD2<Int32> { pointwiseMax(a, b) }
@inlinable public func simd_max(_ a: SIMD3<Int32>, _ b: SIMD3<Int32>) -> SIMD3<Int32> { pointwiseMax(a, b) }
@inlinable public func simd_clamp(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> SIMD3<Double> { pointwiseMin(pointwiseMax(a, b), c) }
@inlinable public func simd_clamp(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> SIMD2<Double> { pointwiseMin(pointwiseMax(a, b), c) }

public struct simd_quatd: Sendable { public var angle: Double, axis: SIMD3<Double>; public init(angle: Double, axis: SIMD3<Double>) { (self.angle, self.axis) = (angle, simd_normalize(axis)) } }
public struct simd_double4x4: Sendable, Equatable {
    public var columns: [SIMD4<Double>]
    public init(_ a: SIMD4<Double>, _ b: SIMD4<Double>, _ c: SIMD4<Double>, _ d: SIMD4<Double>) { columns = [a, b, c, d] }
    public init(diagonal v: SIMD4<Double>) { columns = [SIMD4(v.x, 0, 0, 0), SIMD4(0, v.y, 0, 0), SIMD4(0, 0, v.z, 0), SIMD4(0, 0, 0, v.w)] }
    public init(_ q: simd_quatd) {
        let c = cos(q.angle), s = sin(q.angle), t = 1 - c, a = q.axis
        columns = [SIMD4(t * a.x * a.x + c, t * a.x * a.y + s * a.z, t * a.x * a.z - s * a.y, 0),
                   SIMD4(t * a.x * a.y - s * a.z, t * a.y * a.y + c, t * a.y * a.z + s * a.x, 0),
                   SIMD4(t * a.x * a.z + s * a.y, t * a.y * a.z - s * a.x, t * a.z * a.z + c, 0), SIMD4(0, 0, 0, 1)]
    }
    public subscript(_ c: Int) -> SIMD4<Double> { columns[c] }
    public static func * (m: Self, v: SIMD4<Double>) -> SIMD4<Double> {
        let a = m.columns[0] * v.x, b = m.columns[1] * v.y, c = m.columns[2] * v.z, d = m.columns[3] * v.w
        return a + b + c + d
    }
    public static func * (a: Self, b: Self) -> Self { Self(a * b.columns[0], a * b.columns[1], a * b.columns[2], a * b.columns[3]) }
}
public struct simd_double3x3: Sendable {
    public var rows: [SIMD3<Double>]
    public init(rows: [SIMD3<Double>]) { self.rows = rows }
    public var inverse: simd_double3x3 {
        let a = simd_cross(rows[1], rows[2]), b = simd_cross(rows[2], rows[0]), c = simd_cross(rows[0], rows[1]), d = simd_dot(rows[0], a)
        return simd_double3x3(rows: [SIMD3(a.x, b.x, c.x) / d, SIMD3(a.y, b.y, c.y) / d, SIMD3(a.z, b.z, c.z) / d])
    }
    public static func * (m: Self, v: SIMD3<Double>) -> SIMD3<Double> { SIMD3(simd_dot(m.rows[0], v), simd_dot(m.rows[1], v), simd_dot(m.rows[2], v)) }
}
public struct simd_float4x4: Sendable { public var rows: [SIMD4<Float>]; public init(rows: [SIMD4<Float>]) { self.rows = rows } }
