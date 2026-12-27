/// For an Intel Mac only, which has no Float16: the same 2 bytes, with as much arithmetic as the tests ask of it.
nonisolated struct Half: BitwiseCopyable, Sendable, SignedNumeric, Comparable, ExpressibleByFloatLiteral, CustomStringConvertible {
    var bits: UInt16
    init(_ v: Float) {
        let b = v.bitPattern, sign = UInt16((b >> 16) & 0x8000), a = abs(v)
        if a.isNaN { bits = sign | 0x7e00 } else if a >= 65520 { bits = sign | 0x7c00 } else if a < 0x1p-14 { bits = sign | UInt16((a * 0x1p24).rounded(.toNearestOrEven)) } else {
            let e = a.exponent, m = Int(((a.significand - 1) * 1024).rounded(.toNearestOrEven))
            bits = sign | UInt16((Int(e) + 15) << 10 + m)
        }
    }
    init(_ v: Double) { self.init(Float(v)) }
    init(integerLiteral v: Int) { self.init(Float(v)) }
    init(floatLiteral v: Double) { self.init(Float(v)) }
    init?<T: BinaryInteger>(exactly v: T) { self.init(Float(v)) }
    var value: Float {
        let e = Int((bits >> 10) & 31), m = Float(bits & 1023), s: Float = bits & 0x8000 == 0 ? 1 : -1
        if e == 31 { return m == 0 ? s * .infinity : .nan }
        return e == 0 ? s * m * 0x1p-24 : s * Float(sign: .plus, exponent: e - 15, significand: 1 + m / 1024)
    }
    var magnitude: Half { Half(abs(value)) }
    var description: String { "\(value)" }
    static func == (a: Half, b: Half) -> Bool { a.value == b.value }
    static func < (a: Half, b: Half) -> Bool { a.value < b.value }
    static func + (a: Half, b: Half) -> Half { Half(a.value + b.value) }
    static func - (a: Half, b: Half) -> Half { Half(a.value - b.value) }
    static func * (a: Half, b: Half) -> Half { Half(a.value * b.value) }
    static func *= (a: inout Half, b: Half) { a = a * b }
}
nonisolated extension Float { init(_ v: Half) { self = v.value } }
nonisolated extension Double { init(_ v: Half) { self = Double(v.value) } }
