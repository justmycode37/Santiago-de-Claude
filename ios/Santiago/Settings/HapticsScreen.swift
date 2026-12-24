#if DEBUG
import SwiftUI

/// Testing tools › Haptics: every meaning, to feel one after the other on an iPhone (docs/design.md). In English, as all the tools say.
struct HapticsScreen: View {
    var body: some View {
        SetPage(Text(verbatim: "Haptics")) {
            SetGroup {
                ForEach(Haptic.all, id: \.self) { h in
                    Button { Haptics.play(h) } label: { SetRow(nil, Text(verbatim: String(describing: h))) }.buttonStyle(.setRow)
                }
            }
            SetFoot(Text(verbatim: "With Haptic feedback off in Settings only getOff is felt."))
        }
        .onAppear { Haptics.prepare(.getOff) }
    }
}
#endif
