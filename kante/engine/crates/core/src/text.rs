//! Text normalisation shared by the geocoder and by label matching.

/// Lower-case, strip diacritics (ä→a, é→e, ß→ss …) and collapse every run of
/// non-alphanumeric characters into a single space. `"Zürich, Bahnhofstrasse 3a"`
/// becomes `"zurich bahnhofstrasse 3a"`.
pub fn normalize(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut space = true;
    for ch in s.chars() {
        // Combining marks (decomposed "Zu\u{308}rich"): drop them, as the composed letters lose theirs.
        if is_mark(ch) {
            continue;
        }
        let push = |c: char, out: &mut String| {
            if !is_mark(c) {
                out.push(c);
            }
        };
        let folded: &str = match ch {
            'ä' | 'à' | 'á' | 'â' | 'ã' | 'å' | 'Ä' | 'À' | 'Á' | 'Â' | 'Ã' | 'Å' => "a",
            'ö' | 'ò' | 'ó' | 'ô' | 'õ' | 'ø' | 'Ö' | 'Ò' | 'Ó' | 'Ô' | 'Õ' | 'Ø' => "o",
            'ü' | 'ù' | 'ú' | 'û' | 'Ü' | 'Ù' | 'Ú' | 'Û' => "u",
            'é' | 'è' | 'ê' | 'ë' | 'É' | 'È' | 'Ê' | 'Ë' => "e",
            'í' | 'ì' | 'î' | 'ï' | 'Í' | 'Ì' | 'Î' | 'Ï' => "i",
            'ç' | 'Ç' => "c",
            'ñ' | 'Ñ' => "n",
            'ý' | 'ÿ' | 'Ý' | 'Ÿ' => "y",
            'ž' | 'ż' | 'ź' | 'Ž' | 'Ż' | 'Ź' => "z",
            'š' | 'ś' | 'ș' | 'ş' | 'Š' | 'Ś' | 'Ș' | 'Ş' => "s",
            'ł' | 'ľ' | 'ĺ' | 'Ł' | 'Ľ' | 'Ĺ' => "l",
            'č' | 'ć' | 'Č' | 'Ć' => "c",
            'ř' | 'Ř' => "r",
            'ě' | 'ę' | 'Ě' | 'Ę' => "e",
            'ň' | 'ń' | 'Ň' | 'Ń' => "n",
            'ą' | 'ă' | 'Ą' | 'Ă' => "a",
            'ő' | 'Ő' => "o",
            'ű' | 'ů' | 'Ű' | 'Ů' => "u",
            'ț' | 'ţ' | 'ť' | 'Ț' | 'Ţ' | 'Ť' => "t",
            'ď' | 'Ď' => "d",
            'ğ' | 'Ğ' => "g",
            'ı' => "i",
            'đ' | 'Đ' => "d",
            'ß' | 'ẞ' => "ss",
            'æ' | 'Æ' => "ae",
            'œ' | 'Œ' => "oe",
            _ => "",
        };
        if !folded.is_empty() {
            for c in folded.chars() {
                push(c, &mut out);
            }
            space = false;
        } else if ch.is_alphanumeric() {
            for c in ch.to_lowercase() {
                push(c, &mut out);
            }
            space = false;
        } else if !space {
            out.push(' ');
            space = true;
        }
    }
    while out.ends_with(' ') {
        out.pop();
    }
    out
}

/// A combining mark ("\u{308}" after the "u" of a decomposed "ü").
pub fn is_mark(c: char) -> bool {
    matches!(c, '\u{300}'..='\u{36f}' | '\u{1ab0}'..='\u{1aff}' | '\u{1dc0}'..='\u{1dff}' | '\u{20d0}'..='\u{20ff}' | '\u{fe20}'..='\u{fe2f}')
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn norm() {
        assert_eq!(normalize("Zürich, Bahnhofstrasse 3a"), "zurich bahnhofstrasse 3a");
        assert_eq!(normalize("  Genève-Aéroport "), "geneve aeroport");
        assert_eq!(normalize("Bern, Bärenplatz"), "bern barenplatz");
        // Decomposed (NFD) input folds like the composed letters.
        assert_eq!(normalize("Zu\u{308}rich"), "zurich");
        assert_eq!(normalize("Gene\u{300}ve-Ae\u{301}roport"), "geneve aeroport");
        assert_eq!(normalize("\u{308}a"), "a");
        assert_eq!(normalize("STRAẞE"), "strasse");
        assert_eq!(normalize("Hýbner Žižkov Šibenik Łoka"), "hybner zizkov sibenik loka");
        // Composed and decomposed spellings of other accented letters agree too.
        assert_eq!(normalize("Dvořák Čapek Łódź"), normalize("Dvor\u{30c}a\u{301}k C\u{30c}apek Ło\u{301}dz\u{301}"));
        assert_eq!(normalize("Dvořák Čapek"), "dvorak capek");
        // Lower-casing İ adds a mark of its own.
        assert_eq!(normalize("İstanbul Işık Đakovo"), "istanbul isik dakovo");
    }
}
