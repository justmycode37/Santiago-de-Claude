//! Trip ids that take 4 bytes a trip (or ~2.2 bytes mapped with run-length-encoded template keys).

use crate::flat::{Arr, Strs};

/// Swiss trip ids mostly differ in the number after ".TA." alone. All others, those with leading zeros too, are kept
/// as they are.
#[derive(Clone, Debug, Default)]
pub struct TripIds {
    pub templates: Vec<(String, String)>,
    pub literal: std::collections::BTreeMap<u32, String>,
    pub keys: Arr<u16>,
    pub numbers: Arr<u16>,
    /// Compact mapped form used by `base.kept`: run-length-encoded template keys + flat template/literal strings.
    /// When `run_start` is non-empty, `id`/`find` read these mapped arrays instead of `keys`/`templates`/`literal`.
    pub run_start: Arr<u32>,
    pub run_key: Arr<u16>,
    pub tpl_prefix: Strs,
    pub tpl_suffix: Strs,
    pub lit_trips: Arr<u32>,
    pub lit_strs: Strs,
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

    pub fn from_compact(
        run_start: Arr<u32>,
        run_key: Arr<u16>,
        numbers: Arr<u16>,
        tpl_prefix: Strs,
        tpl_suffix: Strs,
        lit_trips: Arr<u32>,
        lit_strs: Strs,
    ) -> Self {
        TripIds {
            templates: Vec::new(),
            literal: Default::default(),
            keys: Arr::new(),
            numbers,
            run_start,
            run_key,
            tpl_prefix,
            tpl_suffix,
            lit_trips,
            lit_strs,
        }
    }

    pub fn is_compact(&self) -> bool {
        !self.run_start.is_empty()
    }

    pub fn heap_bytes(&self) -> usize {
        self.keys.heap_bytes()
            + self.numbers.heap_bytes()
            + self.run_start.heap_bytes()
            + self.run_key.heap_bytes()
            + self.tpl_prefix.heap_bytes()
            + self.tpl_suffix.heap_bytes()
            + self.lit_trips.heap_bytes()
            + self.lit_strs.heap_bytes()
            + self.templates.capacity() * std::mem::size_of::<(String, String)>()
            + self.templates.iter().map(|(a, b)| a.capacity() + b.capacity()).sum::<usize>()
            + self.literal.values().map(|s| s.capacity() + 32).sum::<usize>()
    }

    pub fn find(&self, id: &str) -> Option<u32> {
        if self.is_compact() {
            if let Some((prefix, n, suffix)) = parts(id) {
                let n_tpl = self.tpl_prefix.len().min(self.tpl_suffix.len());
                if let Some(key) = (0..n_tpl)
                    .find(|&k| self.tpl_prefix.get(k) == Some(prefix) && self.tpl_suffix.get(k) == Some(suffix))
                {
                    let key = key as u16;
                    let n_trips = self.numbers.len();
                    let n_runs = self.run_start.len().min(self.run_key.len());
                    for (r, &rk) in self.run_key[..n_runs].iter().enumerate() {
                        if rk != key {
                            continue;
                        }
                        let lo = self.run_start[r] as usize;
                        let hi = self.run_start.get(r + 1).map_or(n_trips, |&s| s as usize).min(n_trips);
                        if lo < hi {
                            if let Some(off) = self.numbers[lo..hi].iter().position(|&v| v == n) {
                                return Some((lo + off) as u32);
                            }
                        }
                    }
                }
            }
            return (0..self.lit_trips.len().min(self.lit_strs.len()))
                .find_map(|i| (self.lit_strs.get(i) == Some(id)).then(|| self.lit_trips[i]));
        }
        if let Some((prefix, n, suffix)) = parts(id) {
            if let Some(key) = self.templates.iter().position(|(a, b)| a == prefix && b == suffix) {
                return self
                    .keys
                    .iter()
                    .zip(&self.numbers)
                    .position(|(&k, &v)| k as usize == key && v == n)
                    .map(|i| i as u32);
            }
        }
        self.literal.iter().find_map(|(&i, s)| (s == id).then_some(i))
    }

    pub fn id(&self, trip: u32) -> String {
        let i = trip as usize;
        if self.is_compact() {
            let run = self.run_start.partition_point(|&s| s <= trip).saturating_sub(1);
            let key = self.run_key.get(run).copied().unwrap_or(u16::MAX);
            if key == u16::MAX {
                return self
                    .lit_trips
                    .binary_search(&trip)
                    .ok()
                    .and_then(|j| self.lit_strs.get(j))
                    .unwrap_or("")
                    .to_owned();
            }
            let (prefix, suffix) =
                (self.tpl_prefix.get(key as usize).unwrap_or(""), self.tpl_suffix.get(key as usize).unwrap_or(""));
            let num = self.numbers.get(i).copied().unwrap_or(0);
            return format!("{prefix}.TA.{num}{suffix}");
        }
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
        let ids = ["x.TA.0.z", "x.TA.23.z", "x.TA.0001.z", "x.TA.65536.z", "x.TA.12@13:25", "line", "ü.TA.9🚃"];
        let table = TripIds::encode(ids.into_iter());
        for (i, id) in ids.iter().enumerate() {
            assert_eq!(table.find(id), Some(i as u32));
            assert_eq!(table.id(i as u32), *id);
        }
        // Compact mapped form produces identical results.
        let (mut rs, mut rk) = (Vec::new(), Vec::new());
        for (i, &k) in table.keys.iter().enumerate() {
            if rk.last() != Some(&k) {
                rs.push(i as u32);
                rk.push(k);
            }
        }
        let compact = TripIds::from_compact(
            rs.into(),
            rk.into(),
            table.numbers.clone(),
            table.templates.iter().map(|(a, _)| a.as_str()).collect(),
            table.templates.iter().map(|(_, b)| b.as_str()).collect(),
            table.literal.keys().copied().collect(),
            table.literal.values().map(String::as_str).collect(),
        );
        for (i, id) in ids.iter().enumerate() {
            assert_eq!(compact.find(id), Some(i as u32));
            assert_eq!(compact.id(i as u32), *id);
        }
        assert_eq!(compact.find("missing"), None);
    }
}
