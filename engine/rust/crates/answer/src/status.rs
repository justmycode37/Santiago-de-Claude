//! Why a question is not answered.

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Code {
    InvalidArgument,
    NotFound,
    OutOfRange,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Status {
    pub code: Code,
    pub message: String,
}

impl Status {
    pub fn invalid_argument(m: impl Into<String>) -> Status {
        Status { code: Code::InvalidArgument, message: m.into() }
    }
    pub fn not_found(m: impl Into<String>) -> Status {
        Status { code: Code::NotFound, message: m.into() }
    }
    pub fn out_of_range(m: impl Into<String>) -> Status {
        Status { code: Code::OutOfRange, message: m.into() }
    }
}
impl std::fmt::Display for Status {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}
