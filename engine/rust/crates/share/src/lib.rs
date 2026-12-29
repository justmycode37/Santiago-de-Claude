//! How a ride is named so that it is found again after the timetable has changed (`Plan.choose.wanted`).

mod rides;
pub use rides::{line_check, same_line, Ride};

#[cfg(test)]
mod tests {
    use super::{rides::checked, *};

    #[test]
    fn ride_roundtrip_and_line_check() {
        let r = Ride {
            from: "st:Parentch:1:sloid:3000".into(),
            dep: 1_798_461_900,
            to: "st:Parentch:1:sloid:218".into(),
            line: "IC 8".into(),
        };
        let s = Ride::write(std::slice::from_ref(&r));
        assert_eq!(Ride::read(&s), Some(vec![Ride { line: "IC8".into(), ..r }]));
        assert!(same_line("S 3", "S3") && same_line("S3", &checked(line_check("s 3"))));
        assert!(!same_line("S3", "S4") && !same_line("S3", &checked(line_check("S4"))) && !same_line("S3", "~x"));
        assert_eq!(Ride::read("st:1|5|st:2|a|b"), None);
    }
}
