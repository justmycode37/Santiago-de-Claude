import Foundation

/// A number and its unit on one line, where a row wraps: "3 h", "15 min", "850 m"; between "3 h" and "15 min" it may still break.
/// For the screen only: the texts themselves, VoiceOver's too, keep their plain spaces.
nonisolated enum NumberUnit {
    static func tied(_ s: String) -> String {
        s.replacing(#/(\d) (?=\p{L})/#) { "\($0.1)\u{A0}" }
    }
}
