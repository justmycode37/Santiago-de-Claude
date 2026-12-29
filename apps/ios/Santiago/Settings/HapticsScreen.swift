#if DEBUG
    import SwiftUI

    /// Testing tools › Haptics: every meaning, to feel one after the other on an iPhone (docs/design.md). In English, as all the tools say.
    struct HapticsScreen: View {
        var body: some View {
            GroupedList {
                Section {
                    ForEach(Haptic.all, id: \.self) { h in
                        Button { Haptics.play(h) } label: { Text(verbatim: String(describing: h)).frame(
                            maxWidth: .infinity,
                            alignment: .leading
                        ).contentShape(Rectangle()) }
                    }
                } footer: {
                    Text(verbatim: "With Haptic feedback off in Settings only getOff is felt.")
                }
            }
            .tint(.primary)
            .navigationTitle(Text(verbatim: "Haptics"))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { Haptics.prepare(.getOff) }
        }
    }
#endif
