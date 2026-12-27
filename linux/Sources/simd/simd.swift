import Foundation
@inlinable public func simd_dot(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.x + a.y * b.y }
@inlinable public func simd_dot(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { a.x * b.x + a.y * b.y }
@inlinable public func simd_dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
@inlinable public func simd_dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { a.x * b.x + a.y * b.y + a.z * b.z }
@inlinable public func simd_length_squared(_ a: SIMD2<Double>) -> Double { simd_dot(a, a) }
@inlinable public func simd_length_squared(_ a: SIMD2<Float>) -> Float { simd_dot(a, a) }
@inlinable public func simd_length_squared(_ a: SIMD3<Double>) -> Double { simd_dot(a, a) }
@inlinable public func simd_length_squared(_ a: SIMD3<Float>) -> Float { simd_dot(a, a) }
@inlinable public func simd_length(_ a: SIMD2<Double>) -> Double { simd_dot(a, a).squareRoot() }
@inlinable public func simd_length(_ a: SIMD2<Float>) -> Float { simd_dot(a, a).squareRoot() }
@inlinable public func simd_length(_ a: SIMD3<Double>) -> Double { simd_dot(a, a).squareRoot() }
@inlinable public func simd_length(_ a: SIMD3<Float>) -> Float { simd_dot(a, a).squareRoot() }
@inlinable public func simd_distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { simd_length(a - b) }
@inlinable public func simd_distance(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { simd_length(a - b) }
@inlinable public func simd_distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { simd_length(a - b) }
@inlinable public func simd_distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { simd_length(a - b) }
@inlinable public func simd_distance_squared(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { simd_length_squared(a - b) }
@inlinable public func simd_distance_squared(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { simd_length_squared(a - b) }
@inlinable public func simd_distance_squared(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { simd_length_squared(a - b) }
@inlinable public func simd_distance_squared(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { simd_length_squared(a - b) }
@inlinable public func simd_normalize(_ a: SIMD2<Double>) -> SIMD2<Double> { a / simd_length(a) }
@inlinable public func simd_normalize(_ a: SIMD2<Float>) -> SIMD2<Float> { a / simd_length(a) }
@inlinable public func simd_normalize(_ a: SIMD3<Double>) -> SIMD3<Double> { a / simd_length(a) }
@inlinable public func simd_normalize(_ a: SIMD3<Float>) -> SIMD3<Float> { a / simd_length(a) }
@inlinable public func simd_cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD3<Double> { SIMD3(0, 0, a.x * b.y - a.y * b.x) }
@inlinable public func simd_cross(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD3<Float> { SIMD3(0, 0, a.x * b.y - a.y * b.x) }
@inlinable public func simd_cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> { SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
@inlinable public func simd_cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
@inlinable public func simd_min(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> { SIMD2(min(a.x, b.x), min(a.y, b.y)) }
@inlinable public func simd_min(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float> { SIMD2(min(a.x, b.x), min(a.y, b.y)) }
@inlinable public func simd_min(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> { SIMD3(min(a.x, b.x), min(a.y, b.y), min(a.z, b.z)) }
@inlinable public func simd_min(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { SIMD3(min(a.x, b.x), min(a.y, b.y), min(a.z, b.z)) }
@inlinable public func simd_max(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> { SIMD2(max(a.x, b.x), max(a.y, b.y)) }
@inlinable public func simd_max(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float> { SIMD2(max(a.x, b.x), max(a.y, b.y)) }
@inlinable public func simd_max(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> { SIMD3(max(a.x, b.x), max(a.y, b.y), max(a.z, b.z)) }
@inlinable public func simd_max(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { SIMD3(max(a.x, b.x), max(a.y, b.y), max(a.z, b.z)) }
@inlinable public func simd_abs(_ a: SIMD2<Double>) -> SIMD2<Double> { SIMD2(abs(a.x), abs(a.y)) }
@inlinable public func simd_abs(_ a: SIMD2<Float>) -> SIMD2<Float> { SIMD2(abs(a.x), abs(a.y)) }
@inlinable public func simd_abs(_ a: SIMD3<Double>) -> SIMD3<Double> { SIMD3(abs(a.x), abs(a.y), abs(a.z)) }
@inlinable public func simd_abs(_ a: SIMD3<Float>) -> SIMD3<Float> { SIMD3(abs(a.x), abs(a.y), abs(a.z)) }
@inlinable public func simd_abs(_ a: SIMD4<Double>) -> SIMD4<Double> { SIMD4(abs(a.x), abs(a.y), abs(a.z), abs(a.w)) }
@inlinable public func simd_abs(_ a: SIMD4<Float>) -> SIMD4<Float> { SIMD4(abs(a.x), abs(a.y), abs(a.z), abs(a.w)) }
@inlinable public func simd_reduce_max(_ a: SIMD2<Double>) -> Double { max(a.x, a.y) }
@inlinable public func simd_reduce_max(_ a: SIMD2<Float>) -> Float { max(a.x, a.y) }
@inlinable public func simd_reduce_max(_ a: SIMD3<Double>) -> Double { max(a.x, a.y, a.z) }
@inlinable public func simd_reduce_max(_ a: SIMD3<Float>) -> Float { max(a.x, a.y, a.z) }
@inlinable public func simd_reduce_max(_ a: SIMD4<Double>) -> Double { max(a.x, a.y, a.z, a.w) }
@inlinable public func simd_reduce_max(_ a: SIMD4<Float>) -> Float { max(a.x, a.y, a.z, a.w) }

@inlinable public func simd_min(_ a: SIMD2<Int32>, _ b: SIMD2<Int32>) -> SIMD2<Int32> { pointwiseMin(a, b) }
@inlinable public func simd_min(_ a: SIMD3<Int32>, _ b: SIMD3<Int32>) -> SIMD3<Int32> { pointwiseMin(a, b) }
@inlinable public func simd_max(_ a: SIMD2<Int32>, _ b: SIMD2<Int32>) -> SIMD2<Int32> { pointwiseMax(a, b) }
@inlinable public func simd_max(_ a: SIMD3<Int32>, _ b: SIMD3<Int32>) -> SIMD3<Int32> { pointwiseMax(a, b) }
@inlinable public func simd_clamp(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> SIMD3<Double> { pointwiseMin(pointwiseMax(a, b), c) }
@inlinable public func simd_clamp(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> SIMD2<Double> { pointwiseMin(pointwiseMax(a, b), c) }
@inlinable public func simd_mix(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ t: SIMD2<Double>) -> SIMD2<Double> { a + (b - a) * t }
@inlinable public func simd_mix(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ t: SIMD2<Float>) -> SIMD2<Float> { a + (b - a) * t }
