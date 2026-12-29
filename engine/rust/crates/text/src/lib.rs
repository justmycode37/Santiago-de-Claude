//! Diacritic-folding lowercase alphanumeric text normalization. A crate of its own, without dependencies: the AR
//! camera's matching (`kante-sight`) needs it in every app, where the rest of `kante-core` is not wanted.

pub fn normalize(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut space = true;
    for ch in s.chars() {
        if is_mark(ch) {
            continue;
        }
        let folded = match ch {
            'ä' | 'à' | 'á' | 'â' | 'ã' | 'å' | 'Ä' | 'À' | 'Á' | 'Â' | 'Ã' | 'Å' | 'ą' | 'ă' | 'Ą' | 'Ă' => {
                "a"
            }
            'ö' | 'ò' | 'ó' | 'ô' | 'õ' | 'ø' | 'Ö' | 'Ò' | 'Ó' | 'Ô' | 'Õ' | 'Ø' | 'ő' | 'Ő' => "o",
            'ü' | 'ù' | 'ú' | 'û' | 'Ü' | 'Ù' | 'Ú' | 'Û' | 'ű' | 'ů' | 'Ű' | 'Ů' => "u",
            'é' | 'è' | 'ê' | 'ë' | 'É' | 'È' | 'Ê' | 'Ë' | 'ě' | 'ę' | 'Ě' | 'Ę' => "e",
            'í' | 'ì' | 'î' | 'ï' | 'Í' | 'Ì' | 'Î' | 'Ï' | 'ı' => "i",
            'ç' | 'Ç' | 'č' | 'ć' | 'Č' | 'Ć' => "c",
            'ñ' | 'Ñ' | 'ň' | 'ń' | 'Ň' | 'Ń' => "n",
            'ý' | 'ÿ' | 'Ý' | 'Ÿ' => "y",
            'ž' | 'ż' | 'ź' | 'Ž' | 'Ż' | 'Ź' => "z",
            'š' | 'ś' | 'ș' | 'ş' | 'Š' | 'Ś' | 'Ș' | 'Ş' => "s",
            'ł' | 'ľ' | 'ĺ' | 'Ł' | 'Ľ' | 'Ĺ' => "l",
            'ř' | 'Ř' => "r",
            'ț' | 'ţ' | 'ť' | 'Ț' | 'Ţ' | 'Ť' => "t",
            'ď' | 'Ď' | 'đ' | 'Đ' => "d",
            'ğ' | 'Ğ' => "g",
            'ß' | 'ẞ' => "ss",
            'æ' | 'Æ' => "ae",
            'œ' | 'Œ' => "oe",
            _ => "",
        };
        if !folded.is_empty() {
            out.push_str(folded);
            space = false;
        } else if ch.is_alphanumeric() {
            out.extend(ch.to_lowercase().filter(|&c| !is_mark(c)));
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

pub fn is_mark(c: char) -> bool {
    matches!(c, '\u{300}'..='\u{36f}' | '\u{1ab0}'..='\u{1aff}' | '\u{1dc0}'..='\u{1dff}' | '\u{20d0}'..='\u{20ff}' | '\u{fe20}'..='\u{fe2f}')
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ascii_and_case_folding() {
        assert_eq!(normalize("Bern HB 12"), "bern hb 12");
        assert_eq!(normalize("ZURICH"), "zurich");
        assert_eq!(normalize("S12 / IC81"), "s12 ic81");
        assert_eq!(normalize(""), "");
        assert_eq!(normalize("   \t\n  "), "");
    }

    #[test]
    fn german_french_italian_and_european_diacritics() {
        assert_eq!(normalize("Zürich Örlikon Ägeri"), "zurich orlikon ageri");
        assert_eq!(normalize("ÄÖÜäöü"), "aouaou");
        assert_eq!(normalize("Genève-Aéroport, Neuchâtel, François, Noël"), "geneve aeroport neuchatel francois noel");
        assert_eq!(normalize("éèêëàâçîïôùûÿÉÈÊËÀÂÇÎÏÔÙÛŸ"), "eeeeaaciiouuyeeeeaaciiouuy");
        assert_eq!(normalize("Bellinzona, Città, Perché, Così, Più, È"), "bellinzona citta perche cosi piu e");
        assert_eq!(
            normalize("Český Žižkov Łódź Říčany Ťažký Đakovo Ğümüş Işık"),
            "cesky zizkov lodz ricany tazky dakovo gumus isik"
        );
    }

    #[test]
    fn ligatures_expand_to_ascii_digraphs() {
        assert_eq!(normalize("Straße"), "strasse");
        assert_eq!(normalize("GROẞE"), "grosse");
        assert_eq!(normalize("BÆR bær"), "baer baer");
        assert_eq!(normalize("Cœur Œuvre"), "coeur oeuvre");
        assert_eq!(normalize("ßẞæÆœŒ"), "ssssaeaeoeoe");
    }

    #[test]
    fn combining_marks_are_stripped() {
        assert_eq!(normalize("Zu\u{0308}rich"), "zurich");
        assert_eq!(normalize("Gene\u{0300}ve"), "geneve");
        assert_eq!(normalize("A\u{0301}e\u{0302}c\u{0327}"), "aec");
        // Turkish dotted capital I lowercases to 'i' + combining dot above (U+0307).
        assert_eq!(normalize("İstanbul"), "istanbul");
        // Combining marks across all handled Unicode blocks.
        assert_eq!(normalize("a\u{1ab0}b\u{1dc0}c\u{20d0}d\u{fe20}"), "abcd");
        assert_eq!(normalize("\u{0301}\u{0308}"), "");

        for m in [
            '\u{0300}', '\u{036f}', '\u{1ab0}', '\u{1aff}', '\u{1dc0}', '\u{1dff}', '\u{20d0}', '\u{20ff}', '\u{fe20}',
            '\u{fe2f}',
        ] {
            assert!(is_mark(m), "expected U+{:04X} to be a mark", m as u32);
        }
        for c in ['a', '0', ' ', 'ä', '\u{02ff}', '\u{0370}'] {
            assert!(!is_mark(c), "expected {c:?} not to be a mark");
        }
    }

    #[test]
    fn punctuation_and_whitespace_collapse() {
        assert_eq!(normalize("  --Bern,  HB / Gleis (4)!  \t\n "), "bern hb gleis 4");
        assert_eq!(normalize("Crêt-d'y-Bau"), "cret d y bau");
        assert_eq!(normalize("---...!!!"), "");
        assert_eq!(normalize("\u{0301}  a\u{0308}--b\u{0300}  \u{0302}"), "a b");
    }
}
