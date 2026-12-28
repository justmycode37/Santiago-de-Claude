import SwiftUI

/// A line of parts ("Wheelchair accessible · Eurokey · Baby changing") that may need several lines: where it breaks after a part the dot is not
/// drawn, so none is left hanging at the end. The text keeps it, for VoiceOver and for the width. In every language in its own order (`LineOrder`).
struct PartsText: View {
    let line: String
    /// One more part at its end that looks its own way.
    var last: Text?
    init(_ line: String, last: Text? = nil) {
        (self.line, self.last) = (line, last)
    }

    var body: some View {
        let shown = LineOrder.line(LineOrder.kept(line))
        let mark = Text(verbatim: "\u{A0}· ").customAttribute(Dot())
        var text = Text(verbatim: ""), from = shown.startIndex
        for dot in shown.matches(of: #/[ \u{A0}]· /#) {
            // (the dot stays with the part before it: a line never begins with one)
            let part = Text(verbatim: String(shown[from ..< dot.range.lowerBound]))
            text = Text("\(text)\(part)\(mark)")
            from = dot.range.upperBound
        }
        text = Text("\(text)\(Text(verbatim: String(shown[from...])))")
        if let last { text = Text("\(text)\(mark)\(last)") }
        return text.textRenderer(NoDotAtTheEnd())
    }

    nonisolated private struct Dot: TextAttribute {}

    nonisolated private struct NoDotAtTheEnd: TextRenderer {
        func draw(layout: Text.Layout, in context: inout GraphicsContext) {
            for line in layout {
                // (from left to right as they stand: the end of a line of Arabic is the first)
                let ink = line.indices.filter { line[$0][Dot.self] == nil && line[$0].typographicBounds.width > 0 }
                for i in line.indices {
                    if line[i][Dot.self] != nil, !(ink.contains { $0 < i } && ink.contains { $0 > i }) { continue }
                    context.draw(line[i])
                }
            }
        }
    }
}
