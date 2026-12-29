//! Trip ids that take 4 bytes a trip.

/// Swiss trip ids mostly differ in the number after ".TA." alone. All others, those with leading zeros too, are kept
/// as they are.
#[derive(Clone, Debug, Default)]
pub struct TripIds {
    pub templates: Vec<(String, String)>, pub literal: std::collections::BTreeMap<u32, String>, pub keys: Vec<u16>, pub numbers: Vec<u16>,
}

fn parts(id: &str) -> Option<(&str, u16, &str)> {
    let (prefix, rest) = id.split_once(".TA.")?;
    let (digits, suffix) = rest.split_at(rest.bytes().take_while(u8::is_ascii_digit).count());
    if digits.len() > 1 && digits.starts_with('0') {
        return None;
    }
    Some((prefix, digits.parse().ok()?, suffix))
}

impl TripIds {
    pub fn encode<'a>(ids: impl Iterator<Item = &'a str>) -> Self {
        let mut table = Self::default();
        let mut keys = std::collections::HashMap::new();
        for (i, id) in ids.enumerate() {
            let pair = parts(id).and_then(|(prefix, n, suffix)| {
                let key = *keys.entry((prefix, suffix)).or_insert_with(|| {
                    if table.templates.len() >= u16::MAX as usize {
                        return u16::MAX;
                    }
                    table.templates.push((prefix.to_owned(), suffix.to_owned()));
                    (table.templates.len() - 1) as u16
                });
                (key != u16::MAX).then_some((key, n))
            });
            let (key, n) = pair.unwrap_or_else(|| {
                table.literal.insert(i as u32, id.to_owned());
                (u16::MAX, 0)
            });
            table.keys.push(key);
            table.numbers.push(n);
        }
        table
    }

    pub fn find(&self, id: &str) -> Option<u32> {
        if let Some((prefix, n, suffix)) = parts(id) {
            if let Some(key) = self
                .templates
                .iter()
                .position(|(a, b)| a == prefix && b == suffix)
            {
                return self
                    .keys
                    .iter()
                    .zip(&self.numbers)
                    .position(|(&k, &v)| k as usize == key && v == n)
                    .map(|i| i as u32);
            }
        }
        self.literal
            .iter()
            .find_map(|(&i, s)| (s == id).then_some(i))
    }

    pub fn id(&self, trip: u32) -> String {
        let i = trip as usize;
        let key = self.keys[i];
        if key == u16::MAX {
            return self.literal.get(&trip).cloned().unwrap_or_default();
        }
        let (prefix, suffix) = &self.templates[key as usize];
        format!("{prefix}.TA.{}{suffix}", self.numbers[i])
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ids_preserve_format() {
        let ids = [
            "x.TA.0.z",
            "x.TA.23.z",
            "x.TA.0001.z",
            "x.TA.65536.z",
            "x.TA.12@13:25",
            "line",
            "ü.TA.9🚃",
        ];
        let table = TripIds::encode(ids.into_iter());
        for (i, id) in ids.iter().enumerate() {
            assert_eq!(table.find(id), Some(i as u32));
            assert_eq!(table.id(i as u32), *id);
        }
    }
}
