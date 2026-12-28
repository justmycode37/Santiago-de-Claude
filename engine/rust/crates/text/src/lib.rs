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
