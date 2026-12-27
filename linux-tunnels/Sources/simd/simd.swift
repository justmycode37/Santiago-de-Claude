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
