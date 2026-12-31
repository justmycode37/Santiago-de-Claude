//! What is written at a pin. "Toilets (Stadt Bern)" stands next to the sign of a toilet: whose it is says more.

#[derive(Clone, Copy, Default, PartialEq, Eq, PartialOrd, Ord, Debug)]
pub(super) enum Tier {
    /// A name of its own.
    #[default]
    Real,
    /// Who runs it.
    Operator,
    /// Only the word for its kind, as its sign says already.
    Kind,
}

pub(super) fn of(name: &str, kinds: &[String]) -> (String, Tier) {
    let name = name.split_whitespace().collect::<Vec<_>>().join(" ");
    let kinds = || kinds.iter().map(|k| k.trim()).filter(|k| !k.is_empty());
    if name.is_empty() {
        return (kinds().next_back().unwrap_or_default().into(), Tier::Kind);
    }
    let lower = name.to_lowercase();
    // ("Defibrillator (AED)" is a word for a kind)
    if kinds().any(|k| k.to_lowercase() == lower) {
        return (name, Tier::Kind);
    }
    match kinds().find_map(|k| operator(&name, k)) {
        Some(who) => (who.into(), Tier::Operator),
        None => (name, Tier::Real),
    }
}

/// Of "Kind (Operator)" the operator, if one pair of brackets holds all the rest.
fn operator<'a>(name: &'a str, kind: &str) -> Option<&'a str> {
    let head = name.get(..kind.len())?;
    if head.to_lowercase() != kind.to_lowercase() {
        return None;
    }
    let inner = name[kind.len()..].strip_prefix(" (")?.strip_suffix(')')?;
    let mut depth = 0;
    for c in inner.chars() {
        depth += i32::from(c == '(') - i32::from(c == ')');
        if depth < 0 {
            return None;
        }
    }
    Some(inner.trim()).filter(|s| depth == 0 && !s.is_empty())
}
