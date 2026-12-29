import SwiftUI

/// One quiet line in the iPhone's language that leads to the Language page (`LanguageOffer`); nothing where the app speaks it already.
struct LanguageOfferLine: View {
    let open: () -> Void
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        if let offer = LanguageOffer(chosen: settings.settings.language, device: LanguageStore.deviceLanguages) {
            Button(action: open) {
                HStack(spacing: 8) {
                    Image(systemName: "globe").accessibilityHidden(true)
                    Text(verbatim: offer.text).multilineTextAlignment(.leading).fixedSize(
                        horizontal: false,
                        vertical: true
                    )
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Palette.accentInk)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.words)
            .environment(\.locale, offer.language.locale) // (its letters, and the voice VoiceOver reads it with)
            .environment(\.layoutDirection, offer.language.isRightToLeft ? .rightToLeft : .leftToRight)
        }
    }
}
