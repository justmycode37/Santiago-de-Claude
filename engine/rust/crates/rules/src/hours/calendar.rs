// Reduce only the date selectors.
// The existing places reader handles the week, public holidays and clock times.
const MONTHS: [&str; 12] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
pub(super) const WEEK: [&str; 7] = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"];

#[derive(Clone, Copy)]
pub(super) struct Calendar {
    pub(super) year: i32,
    pub(super) month: usize,
    pub(super) day: i32,
}

// Day zero is a Monday (1 January 1).
pub(super) fn first(year: i32, month: usize) -> i32 {
    let y = year - 1;
    let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    365 * y + y / 4 - y / 100
        + y / 400
        + [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334, 365][month - 1]
        + i32::from(month > 2 && leap)
}

pub(super) fn easter(y: i32) -> i32 {
    let (a, b, c) = (y % 19, y / 100, y % 100);
    let h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30;
    let l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7;
    let n = h + l - 7 * ((a + 11 * h + 22 * l) / 451) + 114;
    first(y, (n / 31) as usize) + n % 31
}

fn nth(year: i32, month: usize, day: &str, n: i32) -> Option<i32> {
    let w = WEEK.iter().position(|&d| d == day)? as i32;
    let start = first(year, month);
    let last = first(year, month + 1) - 1;
    match n {
        1..=5 => Some(start + (w - start).rem_euclid(7) + 7 * (n - 1)),
        -5..=-1 => Some(last - (last - w).rem_euclid(7) + 7 * (n + 1)),
        _ => None,
    }
}

fn number(s: &str) -> Option<(i32, &str)> {
    let rest = s.trim_start_matches(|c: char| c.is_ascii_digit());
    if rest.strip_prefix(':').is_some_and(|r| r.starts_with(|c: char| c.is_ascii_digit())) {
        return None;
    }
    Some((s[..s.len() - rest.len()].parse().ok()?, rest))
}

// A month, day, nth weekday or Easter, optionally shifted by a number of days.
// Remember the month across "Dec 25,26" and "Jun 2-5".
fn point(s: &mut &str, year: i32, month: &mut usize, named: &mut bool) -> Option<(i32, i32)> {
    let mut year = year;
    if let Some((y, rest)) = number(s).filter(|(y, _)| (1000..=9999).contains(y)) {
        year = y;
        *named = true;
        *s = rest.trim_start();
    }
    let (mut from, mut to) = if let Some(rest) = s.strip_prefix("easter") {
        *s = rest;
        (easter(year), easter(year))
    } else {
        let explicit = MONTHS.iter().position(|m| s.starts_with(m));
        if let Some(i) = explicit {
            *month = i + 1;
            *s = s[3..].trim_start();
        }
        if *month == 0 {
            return None;
        }
        let start = first(year, *month);
        let end = first(year, *month + 1) - 1;
        if let Some((d, rest)) = number(s) {
            if !(1..=31).contains(&d) {
                return None;
            }
            *s = rest;
            let at = (start + d - 1).min(end);
            (at, at)
        } else if s.get(2..3) == Some("[") {
            let (n, rest) = s[3..].split_once(']')?;
            let at = nth(year, *month, &s[..2], n.parse().ok()?)?;
            *s = rest;
            (at, at)
        } else if explicit.is_some() {
            (start, end)
        } else {
            return None;
        }
    };
    *s = s.trim_start();
    if s.starts_with(['+', '-']) {
        if let Some((shift, rest)) = number(&s[1..]).filter(|(_, r)| r.starts_with(" day")) {
            let delta = if s.starts_with('-') { -shift } else { shift };
            if shift > 366 {
                return None;
            }
            from += delta;
            to += delta;
            *s = rest[4..].trim_start_matches('s').trim_start();
        }
    }
    Some((from, to))
}

#[derive(PartialEq, Eq, PartialOrd, Ord, Clone, Copy)]
enum Reach {
    Year,
    Season,
    Day,
}

fn starts_date(s: &str) -> bool {
    MONTHS.iter().any(|m| s.starts_with(m)) || s.starts_with("easter") || number(s).is_some_and(|(n, _)| n >= 1000)
}

// A remark about guided tours or last entry leaves the public hours intact.
// A visit by arrangement alone is not a walk-in opening.
fn with_remark<'a>(rest: &'a str, remark: &str, reach: Reach) -> Option<&'a str> {
    if rest.eq_ignore_ascii_case("off") || rest.eq_ignore_ascii_case("closed") {
        return Some("off");
    }
    let notes = [
        "führung",
        "guided",
        "visite guid",
        "visites guid",
        "last entry",
        "letzter einlass",
        "dernière entrée",
        "ultima entrata",
        "sommerzeit",
        "winterzeit",
    ];
    if remark.is_empty() || notes.iter().any(|w| remark.starts_with(w)) {
        return Some(rest);
    }
    if !rest.is_empty() {
        return None;
    }
    if ["geschlossen", "closed", "fermé", "chiuso", "chiusa"].iter().any(|w| remark.contains(w)) {
        return Some("off");
    }
    let booking = [
        "vereinbarung",
        "absprache",
        "anfrage",
        "anmeldung",
        "nur mit einer führung",
        "rendez-vous",
        "sur demande",
        "appointment",
        "booking",
        "appuntamento",
        "prenotazione",
    ];
    booking.iter().any(|w| remark.contains(w)).then_some(if reach == Reach::Year { "" } else { "off" })
}

impl Calendar {
    // None means the date selector could not be read. No match skips the rule.
    fn dates<'a>(self, mut s: &'a str, named: &mut bool) -> Option<(Option<Reach>, &'a str)> {
        if !starts_date(s) {
            return Some((Some(Reach::Year), s));
        }
        let today = first(self.year, self.month) + self.day - 1;
        let mut applies = None;
        let mut month = 0;
        loop {
            let specified = number(s).filter(|(n, _)| (1000..=9999).contains(n));
            let year = specified.map_or(self.year, |(n, _)| n);
            let (a, mut b) = point(&mut s, year, &mut month, named)?;
            let mut reach = if a == b { Reach::Day } else { Reach::Season };
            if let Some(end) = s.strip_prefix('-') {
                let end = end.trim_start();
                s = end;
                let start_month = month;
                b = point(&mut s, year, &mut month, named)?.1;
                if b < a && specified.is_some() {
                    s = end;
                    month = start_month;
                    b = point(&mut s, year + 1, &mut month, named)?.1;
                    if b < a {
                        return None;
                    }
                }
                reach = Reach::Season;
            }
            if (a..=b).contains(&today) || (b < a && (today >= a || today <= b)) {
                applies = applies.max(Some(reach));
            }
            let Some(next) = s.strip_prefix(',') else { break };
            if !starts_date(next) && number(next).is_none() {
                break;
            }
            s = next;
        }
        Some((applies, s.trim_start_matches(':').trim_start()))
    }

    // Keep the other weekdays in a list such as "Tu,Th,Su[1,3]".
    fn weekdays(self, s: &str) -> Option<String> {
        if !s.contains('[') {
            return Some(s.to_owned());
        }
        let (mut head, rest) = s.split_once(' ')?;
        let mut kept = Vec::new();
        while !head.is_empty() {
            if head.get(2..3) == Some("[") {
                let (which, tail) = head[3..].split_once(']')?;
                let mut matches = false;
                for n in which.split(',') {
                    matches |= nth(self.year, self.month, &head[..2], n.parse().ok()?)?
                        == first(self.year, self.month) + self.day - 1;
                }
                if matches {
                    kept.push(&head[..2]);
                }
                head = tail.trim_start_matches(',');
            } else {
                let (day, tail) = head.split_once(',').unwrap_or((head, ""));
                if day.contains('[') {
                    return None;
                }
                kept.push(day);
                head = tail;
            }
        }
        Some(if kept.is_empty() { String::new() } else { format!("{} {rest}", kept.join(",")) })
    }

    // "off" is a known closure. Omit unknown answers so they keep their warning.
    pub(super) fn week(self, value: &str) -> Option<String> {
        if !(1000..=9999).contains(&self.year) || !(1..=12).contains(&self.month) || !(1..=31).contains(&self.day) {
            return None;
        }
        // Only unread values come here. Do not turn a malformed week into an opening.
        if !value.contains(['"', '[', '|']) && !MONTHS.iter().chain(["easter"].iter()).any(|w| value.contains(w)) {
            return None;
        }
        let mut kept = Vec::new();
        let mut shut = None;
        let mut named = false;
        let mut unsure = false;
        let mut remarks = Vec::new();
        let mut text = String::new();
        for (i, part) in value.split('"').enumerate() {
            if i % 2 == 0 {
                text.push_str(part);
            } else {
                remarks.push(part.to_lowercase());
                text.push('"');
            }
        }
        let text = text.split("||").next()?.replace('–', "-").replace(" [", "[").replace(", ", ",");
        let mut remarks = remarks.into_iter();
        for part in text.split(';') {
            let mut rules: Vec<String> = Vec::new();
            for piece in part.split(',').map(str::trim) {
                if let Some(prev) = rules.last_mut() {
                    if !starts_date(piece) || !(prev.contains(':') || prev.ends_with("off") || prev.ends_with("closed"))
                    {
                        prev.push(',');
                        prev.push_str(piece);
                        continue;
                    }
                }
                rules.push(piece.to_owned());
            }
            for rule in rules {
                let remark = if rule.contains('"') { remarks.next()? } else { String::new() };
                let (reach, rest) = self.dates(rule.trim(), &mut named)?;
                let Some(reach) = reach else { continue };
                if shut.is_some_and(|r| r > reach) {
                    continue;
                }
                let rest = rest.trim_end_matches('"').trim();
                let Some(rest) = with_remark(rest, &remark, reach) else {
                    unsure = true;
                    continue;
                };
                if rest == "off" {
                    kept.clear();
                    shut = Some(reach);
                    unsure = false;
                    continue;
                }
                let weekly = self.weekdays(rest)?;
                if weekly.is_empty() {
                    continue;
                }
                if ["SH", "week", "sun", "dawn", "dusk", "open"].iter().any(|w| weekly.contains(w)) {
                    unsure = true;
                    continue;
                }
                shut = None;
                if WEEK.iter().any(|d| weekly.starts_with(d)) || weekly.starts_with("PH") {
                    kept.push(weekly);
                } else {
                    kept.clear();
                    unsure = false;
                    kept.push(if reach == Reach::Day { format!("Mo-Su,PH {weekly}") } else { weekly });
                }
            }
        }
        if unsure {
            return None;
        }
        if shut.is_some() || kept.iter().all(|h| !h.contains(':') && h != "24/7") {
            return (shut.is_some() || !named).then(|| "off".into());
        }
        Some(kept.join("; "))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn seasonal_hours_respect_exceptions_and_leave_uncertain_visits_unconfirmed() {
        let week = |month, day, h| Calendar { year: 2027, month, day }.week(h);
        let winter = "Dec 25,26,31,Jan 01 off; Tu-Su,PH 10:00-17:00; easter +1 day,Aug 01 11:00-17:00";
        assert_eq!(week(12, 26, winter).as_deref(), Some("off"));
        assert_eq!(week(3, 29, winter).as_deref(), Some("Mo-Su,PH 11:00-17:00"));
        let summer = "Mar Su[-1]-Oct Su[-1] -1 day: 09:00-19:00";
        assert_eq!(week(10, 30, summer).as_deref(), Some("09:00-19:00"));
        assert_eq!(week(10, 31, summer).as_deref(), Some("off"));
        assert_eq!(week(1, 17, "Su[1,3] 14:00-17:00").as_deref(), Some("Su 14:00-17:00"));
        assert_eq!(week(1, 10, "Su[1,3] 14:00-17:00").as_deref(), Some("off"));
        assert_eq!(week(1, 10, "2026 Dec-Jan 10:00-16:00").as_deref(), Some("10:00-16:00"));
        assert_eq!(week(1, 10, "2025 Dec-Jan 10:00-16:00"), None);
        assert_eq!(week(3, 2, "Mar-Oct: Mo,We-Su 10:00-17:00, Tu off").as_deref(), Some("Mo,We-Su 10:00-17:00,Tu off"));
        for h in
            ["Tu-Sa 14:00-17:00; Su 10:00-12:00; 14:00-17:00", "Jan 09:00-sunset", "Jan SH off", r#""see website""#]
        {
            assert_eq!(week(1, 10, h), None);
        }
    }

    #[test]
    fn calendar_examples() {
        let check = |text: &str, examples: &[(i32, &str)]| {
            for &(date, expected) in examples {
                let day = Calendar { year: date / 10000, month: (date / 100 % 100) as usize, day: date % 100 };
                assert_eq!(day.week(text).as_deref().unwrap_or("?"), expected, "{date}: {text}");
            }
        };
        check(
            "Apr-Oct 10:00-18:00; Nov-Mar 10:00-17:00",
            &[
                (20270114, "10:00-17:00"),
                (20270331, "10:00-17:00"),
                (20270401, "10:00-18:00"),
                (20271031, "10:00-18:00"),
                (20271101, "10:00-17:00"),
                (20271231, "10:00-17:00"),
            ],
        );
        check("Apr-Oct: Mo-Su,PH 10:00-18:00; Nov-Mar: Mo-Su,PH 11:00-17:00", &[(20270114, "Mo-Su,PH 11:00-17:00")]);
        check(
            "Mar, Apr, Sep, Oct: 08:00-18:00; May-Aug: 08:00-18:30; Jan, Feb, Nov, Dec: 08:00-17:30",
            &[(20270228, "08:00-17:30"), (20270430, "08:00-18:00"), (20270601, "08:00-18:30")],
        );
        check("May-Oct : We,Th,Sa,Su 15:00-17:00", &[(20270715, "We,Th,Sa,Su 15:00-17:00"), (20270114, "off")]);
        check(
            "Mar-Nov We-Fr 14:00-18:00; Mar-Nov Sa,Su 11:00-18:00",
            &[(20270715, "We-Fr 14:00-18:00; Sa,Su 11:00-18:00"), (20270214, "off")],
        );
        check("08:00-18:00; Oct-Mar 08:00-17:00", &[(20270715, "08:00-18:00"), (20270114, "08:00-17:00")]);
        check(
            "Jun-Oct 14:00-17:00; Jul 15-Aug 31 11:00-17:00; Mo off",
            &[(20270620, "14:00-17:00; Mo off"), (20270715, "11:00-17:00; Mo off"), (20270114, "off")],
        );
        check("Su[1] 14:00-17:00; Aug off", &[(20270801, "off"), (20270704, "Su 14:00-17:00")]);
        check(
            "Dec 21-Mar 20: Mo-Th 09:00-18:00; Dec 21-Mar 20: Fr-Su 09:00-22:00; Mar 21-Dec 20: Mo-Su 09:00-sunset",
            &[
                (20261220, "?"),
                (20261221, "Mo-Th 09:00-18:00; Fr-Su 09:00-22:00"),
                (20270114, "Mo-Th 09:00-18:00; Fr-Su 09:00-22:00"),
                (20270321, "?"),
            ],
        );
        check(
            "Tu-Su 10:00-17:00; Apr 1-Oct 15: Mo 13:00-17:00, Tu-Su 10:00-17:00; Dec 25 - Jan 15: closed",
            &[(20261225, "off"), (20270114, "off"), (20270116, "Tu-Su 10:00-17:00")],
        );
        check(
            "Apr 01-Oct 24: Mo-Su 08:00-19:00; Oct 25-Mar 31: Mo-Su 08:00-17:00",
            &[(20271024, "Mo-Su 08:00-19:00"), (20271025, "Mo-Su 08:00-17:00")],
        );
        check(
            "Apr 01 -Nov 01 Mo-Sa 09:00-11:30, 13:30-17:00; Nov 02 -Mar 31 Mo-Sa 09:00-11:30",
            &[(20271101, "Mo-Sa 09:00-11:30,13:30-17:00"), (20271102, "Mo-Sa 09:00-11:30")],
        );
        check(
            "Tu, Th, Sa, Su[1] 14:00-17:00; Nov 1-Dec 27, Apr 30-May 31: closed",
            &[
                (20261224, "off"),
                (20270501, "off"),
                (20261229, "Tu,Th,Sa 14:00-17:00"),
                (20270103, "Tu,Th,Sa,Su 14:00-17:00"),
            ],
        );
        check(
            "Apr-Oct Tu-Su, PH10:00-18:00; Nov-Mar Tu-Su, PH 10:00-17:00; Dec 24, 25, 31 off; Jan 01 off",
            &[(20261224, "off"), (20261231, "off"), (20270101, "off"), (20261227, "Tu-Su,PH 10:00-17:00")],
        );
        check(
            "Dec 25,26,31,Jan 01 off; Tu-Su,PH 10:00-17:00; easter +1 day,easter +50 days,Aug 01 10:00-17:00",
            &[
                (20261225, "off"),
                (20270101, "off"),
                (20270114, "Tu-Su,PH 10:00-17:00"),
                (20270329, "Mo-Su,PH 10:00-17:00"),
                (20270517, "Mo-Su,PH 10:00-17:00"),
                (20270801, "Mo-Su,PH 10:00-17:00"),
            ],
        );
        check(
            "easter -7 days-Nov 01: Tu-Sa 10:00-12:00,13:30-17:00; easter -7 days-Nov 01: Su,PH 11:00-17:00",
            &[(20270320, "off"), (20270321, "Tu-Sa 10:00-12:00,13:30-17:00; Su,PH 11:00-17:00")],
        );
        check(
            "Oct Su[-1]-Mar Su[-1] -1 day: Mo-Su,PH 09:00-16:00; Mar Su[-1]-Oct Su[-1] -1 day: Mo-Su,PH 09:00-19:00",
            &[
                (20270114, "Mo-Su,PH 09:00-16:00"),
                (20270327, "Mo-Su,PH 09:00-16:00"),
                (20270328, "Mo-Su,PH 09:00-19:00"),
                (20271031, "Mo-Su,PH 09:00-16:00"),
            ],
        );
        check(
            "Apr-Oct: Su[1,3] 14:00-17:00",
            &[(20270404, "Su 14:00-17:00"), (20270411, "off"), (20270418, "Su 14:00-17:00")],
        );
        check(
            "Tu-Su 10:00-17:00; We [1] 10:00-20:00; Mo off",
            &[(20270106, "Tu-Su 10:00-17:00; We 10:00-20:00; Mo off"), (20270113, "Tu-Su 10:00-17:00; Mo off")],
        );
        check(
            "Apr-Oct 09:00-18:00 \"Sommerzeit\"; Nov-Mar 10:00-17:00 \"Winterzeit\"; Dec 25 off; Jan 1 off",
            &[(20270114, "10:00-17:00"), (20261225, "off")],
        );
        check("Tu-Su 10:00-17:00 \"Führungen und Extraöffnungen auf Anfrage\"", &[(20270114, "Tu-Su 10:00-17:00")]);
        check("Apr-Oct 10:00-17:00; Nov-Mar \"Gebäude geschlossen, Gebiet zugänglich\"", &[(20270114, "off")]);
        check(
            "Feb 1-Dec 15: Su 14:00-17:00 || \"Führungen jederzeit auf Anfrage\"",
            &[(20270114, "off"), (20270207, "Su 14:00-17:00")],
        );
        check(
            "Su[1] 14:00-16:00; Jun-Oct \"nur auf Voranmeldung\"",
            &[(20270704, "off"), (20270502, "Su 14:00-16:00")],
        );
        check(
            "2026 Apr 17-2026 Nov 29 Tu,We,Fr,Sa,Su 12:00-18:00; 2026 Apr 17-2026 Nov 29 Th 12:00-20:00; Mo off",
            &[(20260715, "Tu,We,Fr,Sa,Su 12:00-18:00; Th 12:00-20:00; Mo off")],
        );
        check("Dec 25 off; Nov-Mar Mo-Su,PH 11:00-17:00", &[(20261225, "off"), (20261227, "Mo-Su,PH 11:00-17:00")]);
        check("Dec 25 off; Tu-Su,PH 11:00-17:00", &[(20261225, "off")]);
        check("Nov-Mar off; Dec 25 11:00-17:00", &[(20261225, "Mo-Su,PH 11:00-17:00"), (20261227, "off")]);
        check("Dec 24-26 off; Dec 26 11:00-17:00", &[(20261224, "off"), (20261226, "Mo-Su,PH 11:00-17:00")]);
        check("Oct-Mar off; Jan 10:00-16:00", &[(20270114, "10:00-16:00"), (20270214, "off")]);
        for h in [
            "\"nach Vereinbarung\"",
            "\"sur rendez-vous\"",
            "\"on appointment\"",
            "closed \"Aktuell geschlossen. Private Führungen sind auf Anfrage möglich.\"",
        ] {
            check(h, &[(20270114, "off")]);
        }
        for h in [
            "open \"select days only, see website\"",
            "\"je nach Ausstellung verschieden, siehe birsfeldermuseum.ch\"",
            "Mo-Tu,Th-Fr,Su off; We,Sa 14:00-17:00; SH off",
            "Mo-Su 10:00-sunset",
            "week 1-20 Mo-Fr 10:00-12:00",
            "Jan-Foo 10:00-12:00",
            "Mar 40-May 10 10:00-12:00",
            "10:00",
            "",
            "2023 Apr 01-Oct 29: Tu-Su 10:00-17:00; Mo off",
            "2026 Apr 17-2026 Nov 29 Tu,We,Fr,Sa,Su 12:00-18:00; 2026 Apr 17-2026 Nov 29 Th 12:00-20:00; Mo off",
        ] {
            check(h, &[(20270114, "?")]);
        }
    }
}
