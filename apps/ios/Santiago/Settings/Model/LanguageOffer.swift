import Foundation

/// For somebody whose iPhone is in a language that is not one of the app's own four: that the app has theirs too, said in that
/// language. The sentences are here, as nothing is asked of Google before a language is chosen.
nonisolated struct LanguageOffer: Equatable, Sendable {
    let language: AppLanguage
    let text: String

    /// - Parameters:
    ///   - chosen: the language of the settings: whoever has chosen one knows
    ///   - device: the iPhone's languages; the first counts
    init?(chosen: String?, device: [String]) {
        guard chosen == nil, let language = AppLanguage.of(device.first), !language.isOwn,
              let text = Self.sentences[language.code] ?? language.ownName else { return nil }
        (self.language, self.text) = (language, text)
    }

    /// "The app is also available in …", by the language's code. For any other its own name says it.
    static let sentences: [String: String] = [
        "ar": "التطبيق متاح أيضًا بالعربية",
        "bg": "Приложението е налично и на български",
        "bs": "Aplikacija je dostupna i na bosanskom",
        "cs": "Aplikace je k dispozici i v češtině",
        "da": "Appen findes også på dansk",
        "el": "Η εφαρμογή είναι διαθέσιμη και στα ελληνικά",
        "es": "La app también está disponible en español",
        "fa": "این برنامه به فارسی هم در دسترس است",
        "fi": "Sovellus on saatavilla myös suomeksi",
        "hi": "यह ऐप हिन्दी में भी उपलब्ध है",
        "hr": "Aplikacija je dostupna i na hrvatskom",
        "hu": "Az alkalmazás magyarul is elérhető",
        "iw": "האפליקציה זמינה גם בעברית",
        "ja": "このアプリは日本語でも使えます",
        "ko": "이 앱은 한국어로도 사용할 수 있습니다",
        "mk": "Апликацијата е достапна и на македонски",
        "nl": "De app is ook beschikbaar in het Nederlands",
        "no": "Appen finnes også på norsk",
        "pl": "Aplikacja jest dostępna także po polsku",
        "pt": "O app também está disponível em português",
        "pt-PT": "A app também está disponível em português",
        "ro": "Aplicația este disponibilă și în română",
        "ru": "Приложение доступно и на русском языке",
        "sk": "Aplikácia je dostupná aj v slovenčine",
        "sl": "Aplikacija je na voljo tudi v slovenščini",
        "sq": "Aplikacioni ofrohet edhe në shqip",
        "sr": "Апликација је доступна и на српском",
        "sv": "Appen finns även på svenska",
        "ta": "இந்தச் செயலி தமிழிலும் கிடைக்கிறது",
        "th": "แอปนี้มีภาษาไทยด้วย",
        "tr": "Uygulama Türkçe olarak da kullanılabilir",
        "uk": "Застосунок доступний також українською",
        "vi": "Ứng dụng cũng có bằng tiếng Việt",
        "zh-CN": "本应用也提供简体中文版",
        "zh-TW": "本應用程式也提供繁體中文版",
    ]
}
