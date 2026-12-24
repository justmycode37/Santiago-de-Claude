// Written by scripts/build-web-look.mjs from the web app: change it there and run the script.
import SwiftUI

extension WebShadow {
    /// 0 2px 12px #0b162623, 0 0 0 1px #0b162609
    static let shadow = WebShadow(light: [.init(x: 0, y: 2, blur: 12, spread: 0, color: 0x0B1626, opacity: 0.137), .init(x: 0, y: 0, blur: 0, spread: 1, color: 0x0B1626, opacity: 0.035)],
                                    dark: [.init(x: 0, y: 6, blur: 24, spread: 0, color: 0x000000, opacity: 0.45), .init(x: 0, y: 1, blur: 3, spread: 0, color: 0x000000, opacity: 0.3)])
    /// 0 -4px 24px #10172a1a
    static let shadow2 = WebShadow(light: [.init(x: 0, y: -4, blur: 24, spread: 0, color: 0x10172A, opacity: 0.102)],
                                     dark: [.init(x: 0, y: -1, blur: 2, spread: 0, color: 0x000000, opacity: 0.5), .init(x: 0, y: -6, blur: 20, spread: 0, color: 0x000000, opacity: 0.4)])
}

extension WebCurve {
    static let sheetSlide = WebCurve(0.22, 0.8, 0.22, 1, duration: 0.32)
    static let spring = WebCurve(0.32, 0.72, 0, 1)
    static let bounce = WebCurve(0.34, 1.45, 0.64, 1)
    static let ease = WebCurve(0.2, 0.8, 0.2, 1)
}
