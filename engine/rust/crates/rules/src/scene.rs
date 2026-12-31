//! The station viewer of a host that draws it itself (Android's) is asked in bytes: `SC1`, 130 and its command. The test
//! door only carries lines, so it can also send them in base64.
use base64::{engine::general_purpose::STANDARD, Engine};
use serde::Deserialize;
use serde_json::Value;

const VIEWER: [u8; 4] = 130u32.to_le_bytes();

#[derive(Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Question {
    Buffer(String),
}

impl Question {
    pub fn answer(self) -> Value {
        let Self::Buffer(data) = self;
        let out = STANDARD.decode(data).ok().and_then(|data| prepare(&data));
        out.map(|out| Value::String(STANDARD.encode(out))).unwrap_or_default()
    }
}

pub(super) fn prepare(bytes: &[u8]) -> Option<Vec<u8>> {
    bytes.strip_prefix(&VIEWER).map(kante_station::architecture::viewer::prepare)
}

#[cfg(test)]
#[test]
fn it_answers_the_same_through_the_test_door() {
    let ask = [&VIEWER[..], b"{}"].concat();
    let direct = crate::answer_bytes(&[b"\0SC1".as_slice(), &ask].concat());
    let pipe = serde_json::json!({"scene": {"buffer": STANDARD.encode(&ask)}});
    let answer: Value = serde_json::from_str(&crate::answer(&pipe.to_string())).unwrap();
    assert!(!direct.is_empty() && answer["is"] == STANDARD.encode(&direct));
    assert!(crate::answer_bytes(b"\0SC1\x01\0\0\0").is_empty());
}
