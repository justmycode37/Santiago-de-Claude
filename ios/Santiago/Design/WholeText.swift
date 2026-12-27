import SwiftUI

/// Draws a text as it was measured. iOS 26 measures German with hyphens and then draws it without in a list, so that the last
/// words of a longer text do not fit and end in "…"; with a renderer of its own it is laid out once, for both.
private struct AsMeasured: TextRenderer {
    /// (the hyphen of a word that breaks at the very end stands a little beyond the text, and would be cut there)
    var displayPadding: EdgeInsets { EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout { context.draw(line) }
    }
}

extension View {
    /// For a text of more than one line that has to be there whole.
    func wholeText() -> some View { textRenderer(AsMeasured()).fixedSize(horizontal: false, vertical: true) }
}
