import SwiftUI
import Testing
@testable import Santiago

/// Words in the colours that say something can be read on every ground they stand on, also with Increase Contrast, whose grounds are darker
/// (at night lighter).
@MainActor struct PaletteTests {
    @Test(arguments: [UIUserInterfaceStyle.light, .dark], [UIAccessibilityContrast.normal, .high])
    func wordsCanBeRead(style: UIUserInterfaceStyle, contrast: UIAccessibilityContrast) {
        let traits = UITraitCollection { $0.userInterfaceStyle = style; $0.accessibilityContrast = contrast }
        func tone(_ c: Color) -> Tone {
            Tone(UIColor(c).resolvedColor(with: traits))
        }
        let sheet = tone(Palette.sheet)
        for (name, words) in [
            "accent": Palette.accent,
            "alert": Palette.alert,
            "warn": Palette.warn,
            "small": Palette.small
        ] {
            for (on, ground) in [
                "tile": Palette.tile,
                "quiet": Palette.quiet,
                "page": Palette.page,
                "card": Palette.card,
                "sheet": Palette.sheet
            ] {
                let ratio = tone(words).contrast(to: tone(ground).over(sheet))
                #expect(ratio >= 4.5, "\(name) on \(on): \(ratio)")
            }
        }
        let ratio = tone(Palette.onAccent).contrast(to: tone(Palette.accent))
        #expect(ratio >= 4.5, "on the accent: \(ratio)")
        for (name, ground) in ["accentGround": Palette.accentGround, "alertGround": Palette.alertGround] {
            let ratio = tone(.white).contrast(to: tone(ground))
            #expect(ratio >= 4.5, "white on \(name): \(ratio)")
        }
    }

    /// A colour's parts, and WCAG's contrast.
    private struct Tone {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0

        init(_ c: UIColor) {
            c.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        }

        func over(_ ground: Tone) -> Tone {
            var mixed = self
            for part in [\Tone.red, \.green, \.blue] {
                mixed[keyPath: part] = self[keyPath: part] * alpha + ground[keyPath: part] * (1 - alpha)
            }
            mixed.alpha = 1
            return mixed
        }

        func contrast(to other: Tone) -> CGFloat {
            let (a, b) = (light, other.light)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }

        private var light: CGFloat {
            func linear(_ c: CGFloat) -> CGFloat {
                c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
    }
}
