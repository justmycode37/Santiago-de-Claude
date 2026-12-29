//! The name of a ride: the station where one gets on, when it leaves there by the timetable, the station where one gets off, and its line. A trip's own number is
//! another one with each new timetable, twice a week; these stay.

/// (a prime: about one character of a link)
pub const CHECKS: u32 = 61;
const MARK: char = '~';

/// "st:…|1798461900|st:…|IC8". Of a line a link has only the check: "~17".
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Ride {
    pub from: String,
    /// By the timetable, in seconds since 1970. The minute counts.
    pub dep: u32,
    pub to: String,
    pub line: String,
}

/// The line without what is only written: "S 3" is "S3".
fn plain(line: &str) -> String {
    line.chars().filter(|c| c.is_alphanumeric()).flat_map(char::to_lowercase).collect()
}
pub fn line_check(line: &str) -> u32 {
    plain(line).bytes().fold(0x811c_9dc5_u32, |h, b| (h ^ u32::from(b)).wrapping_mul(0x0100_0193)) % CHECKS
}
#[cfg(test)]
pub fn checked(check: u32) -> String {
    format!("{MARK}{check}")
}
/// `line`: as it is called; `named`: as a ride has it.
pub fn same_line(line: &str, named: &str) -> bool {
    match named.strip_prefix(MARK) {
        Some(check) => check.parse() == Ok(line_check(line)),
        None => plain(line) == plain(named),
    }
}

impl Ride {
    /// None: one of them is none.
    pub fn read(rides: &str) -> Option<Vec<Ride>> {
        let one = |r: &str| {
            let [from, dep, to, line] = r.split('|').collect::<Vec<_>>().try_into().ok()?;
            let is_station = |s: &str| s.starts_with("st:");
            (is_station(from) && is_station(to)).then_some(())?;
            Some(Ride { from: from.into(), dep: dep.parse().ok()?, to: to.into(), line: line.into() })
        };
        rides.split(' ').filter(|r| !r.is_empty()).map(one).collect()
    }
    pub fn write(rides: &[Ride]) -> String {
        rides.iter().map(ToString::to_string).collect::<Vec<_>>().join(" ")
    }
    pub fn check(&self) -> Option<u32> {
        match self.line.strip_prefix(MARK) {
            Some(check) => check.parse().ok().filter(|&c| c < CHECKS),
            None => Some(line_check(&self.line)),
        }
    }
}
impl std::fmt::Display for Ride {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        let line: String = self.line.chars().filter(|c| !c.is_whitespace() && *c != '|').collect();
        write!(f, "{}|{}|{}|{line}", self.from, self.dep, self.to)
    }
}
