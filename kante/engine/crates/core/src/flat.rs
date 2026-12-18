//! Arrays that are either owned or read in place from a cache file mapped into memory.
//!
//! The big caches (`data/built/*.bin`) are mostly long arrays of small plain records: the walk graph's nodes and
//! edges, the timetable's times, the doors, the search's postings. Read the usual way, each is decoded into the
//! process's own memory, all of it, though a walk or a plan touches a sliver. An [`Arr`] in such a cache is written
//! as its raw bytes ([`crate::io::save`]) and, when the file is read again ([`crate::io::load`]), not decoded at all:
//! it points into the file mapped into memory. The operating system reads a page of the file the first time it is
//! touched, keeps it while there is room, and drops it (it can always read it again) when the memory is needed
//! elsewhere. The process's own (private) memory then holds only what is decoded or built while it runs.
//!
//! An `Arr` derefs to a slice, so code that reads it reads a slice either way. Writing to one that is mapped copies
//! it into memory first ([`Arr::to_mut`]): the build changes its arrays; the server only reads them.
//!
//! Only [`Flat`] types can be read in place: plain data without padding (the bytes in the file are the bytes in
//! memory) on a little-endian machine. Outside `io::save`/`io::load` (serde_json, plain bincode) an `Arr`
//! serialises as a sequence, as a `Vec` does.

use serde::de::{Deserialize, Deserializer};
use serde::ser::{Serialize, Serializer};
use std::cell::RefCell;
use std::fmt;
use std::ops::{Deref, DerefMut};
use std::sync::Arc;

/// Plain data that can be written as its bytes and read back in place.
///
/// # Safety
///
/// The type must be `Copy`, contain no pointers or references, and have no padding bytes (so every byte written is
/// initialised), and every value read back must be one that was written: a file written by [`crate::io::save`] from
/// valid values. Fieldless `#[repr(u8)]`/`#[repr(u16)]` enums qualify under that last rule. Use [`flat_struct!`] for
/// structs: it checks at compile time that the fields add up to the size (no padding).
pub unsafe trait Flat: Copy + Send + Sync + 'static {}

macro_rules! flat_prim {
    ($($t:ty),*) => { $( unsafe impl Flat for $t {} )* };
}
flat_prim!(u8, u16, u32, u64, i8, i16, i32, i64, f32, f64);
unsafe impl<T: Flat, const N: usize> Flat for [T; N] {}

/// Implements [`Flat`] for a struct, listing its fields' types, and checks at compile time that they add up to the
/// struct's size (no padding). A field added without being listed here fails that check.
///
/// ```ignore
/// flat_struct!(LatLon: i32, i32);
/// ```
#[macro_export]
macro_rules! flat_struct {
    ($t:ty : $($ft:ty),+ $(,)?) => {
        const _: () = assert!(std::mem::size_of::<$t>() == 0 $(+ std::mem::size_of::<$ft>())+, concat!("padding in ", stringify!($t)));
        #[allow(dead_code)]
        const _: () = {
            fn f<T: $crate::flat::Flat>() {}
            fn g() {
                $( f::<$ft>(); )+
            }
        };
        // SAFETY: no padding (checked above), every field is Flat.
        unsafe impl $crate::flat::Flat for $t {}
    };
}

/// Implements [`Flat`] for a fieldless enum with an explicit `#[repr(u8)]` (or `u16`, …) of that size.
#[macro_export]
macro_rules! flat_enum {
    ($t:ty : $repr:ty) => {
        const _: () = assert!(std::mem::size_of::<$t>() == std::mem::size_of::<$repr>(), concat!("repr of ", stringify!($t)));
        // SAFETY: a fieldless enum of the size of its repr; values read back are those written (see `Flat`).
        unsafe impl $crate::flat::Flat for $t {}
    };
}

/// A file mapped into memory, read only.
pub struct Mapping {
    map: memmap2::Mmap,
}

impl Mapping {
    /// Maps `file`. The file must not be changed while it is mapped: the caches are written to a new file and renamed
    /// over the old one ([`crate::io::save`]), which leaves a mapping of the old one as it was.
    pub fn open(file: &std::fs::File) -> std::io::Result<Mapping> {
        // SAFETY: see above; the bytes are only read, through `Arr` (whose element types are `Flat`) and slices.
        let map = unsafe { memmap2::Mmap::map(file)? };
        Ok(Mapping { map })
    }
    pub fn bytes(&self) -> &[u8] {
        &self.map
    }
    /// Tells the system that reads will be scattered: it reads only the pages touched, not the ones after them too.
    pub fn advise_random(&self) {
        #[cfg(unix)]
        let _ = self.map.advise(memmap2::Advice::Random);
    }
    /// Advises the OS it may reclaim read-only mapped pages (`MADV_DONTNEED`); re-faulted identically on next access.
    pub fn release(&self) {
        #[cfg(unix)]
        // SAFETY: shared read-only immutable mapping (`Mmap::map`); slices stay valid and re-read identical bytes.
        let _ = unsafe { self.map.unchecked_advise(memmap2::UncheckedAdvice::DontNeed) };
    }
}

enum Repr<T> {
    Owned(Vec<T>),
    Mapped { map: Arc<Mapping>, ptr: *const T, len: usize },
}

/// An array owned (a `Vec`) or read in place from a mapped file. See the module documentation.
pub struct Arr<T: Flat> {
    r: Repr<T>,
}

// SAFETY: a mapped Arr only reads memory that `map` keeps alive and nothing writes; `T: Send + Sync`.
unsafe impl<T: Flat> Send for Arr<T> {}
unsafe impl<T: Flat> Sync for Arr<T> {}

impl<T: Flat> Arr<T> {
    pub const fn new() -> Self {
        Arr { r: Repr::Owned(Vec::new()) }
    }
    pub fn with_capacity(n: usize) -> Self {
        Arr { r: Repr::Owned(Vec::with_capacity(n)) }
    }
    /// The array as a `Vec` to change, copying it out of the mapped file first if it is there.
    pub fn to_mut(&mut self) -> &mut Vec<T> {
        if let Repr::Mapped { .. } = self.r {
            self.r = Repr::Owned(self.as_slice().to_vec());
        }
        match &mut self.r {
            Repr::Owned(v) => v,
            Repr::Mapped { .. } => unreachable!(),
        }
    }
    pub fn into_vec(self) -> Vec<T> {
        match self.r {
            Repr::Owned(v) => v,
            Repr::Mapped { .. } => self.as_slice().to_vec(),
        }
    }
    #[inline]
    pub fn as_slice(&self) -> &[T] {
        match &self.r {
            Repr::Owned(v) => v,
            // SAFETY: `ptr..ptr+len` lies in the mapping (checked when read), aligned for T, and holds T's as written.
            Repr::Mapped { ptr, len, .. } => unsafe { std::slice::from_raw_parts(*ptr, *len) },
        }
    }
    /// Calls [`Mapping::release`] on the backing file (no-op if owned).
    pub fn release(&self) {
        if let Repr::Mapped { map, .. } = &self.r {
            map.release();
        }
    }
    /// Whether it is read in place from a mapped file.
    pub fn is_mapped(&self) -> bool {
        matches!(self.r, Repr::Mapped { .. })
    }
    /// Bytes it takes on the heap (0 when mapped).
    pub fn heap_bytes(&self) -> usize {
        match &self.r {
            Repr::Owned(v) => v.capacity() * std::mem::size_of::<T>(),
            Repr::Mapped { .. } => 0,
        }
    }
    pub fn push(&mut self, x: T) {
        self.to_mut().push(x)
    }
    pub fn pop(&mut self) -> Option<T> {
        self.to_mut().pop()
    }
    pub fn extend_from_slice(&mut self, xs: &[T]) {
        self.to_mut().extend_from_slice(xs)
    }
    pub fn clear(&mut self) {
        *self = Arr::new();
    }
    pub fn truncate(&mut self, n: usize) {
        if n < self.len() {
            self.to_mut().truncate(n)
        }
    }
    pub fn resize(&mut self, n: usize, x: T) {
        self.to_mut().resize(n, x)
    }
    pub fn reserve(&mut self, n: usize) {
        self.to_mut().reserve(n)
    }
    pub fn insert(&mut self, i: usize, x: T) {
        self.to_mut().insert(i, x)
    }
    pub fn remove(&mut self, i: usize) -> T {
        self.to_mut().remove(i)
    }
    pub fn retain(&mut self, f: impl FnMut(&T) -> bool) {
        self.to_mut().retain(f)
    }
    pub fn dedup(&mut self)
    where
        T: PartialEq,
    {
        self.to_mut().dedup()
    }
    pub fn shrink_to_fit(&mut self) {
        if let Repr::Owned(v) = &mut self.r {
            v.shrink_to_fit()
        }
    }
    pub fn capacity(&self) -> usize {
        match &self.r {
            Repr::Owned(v) => v.capacity(),
            Repr::Mapped { len, .. } => *len,
        }
    }
    pub fn append(&mut self, other: &mut Vec<T>) {
        self.to_mut().append(other)
    }
    pub fn drain<R: std::ops::RangeBounds<usize>>(&mut self, r: R) -> std::vec::Drain<'_, T> {
        self.to_mut().drain(r)
    }
}

impl<T: Flat> Default for Arr<T> {
    fn default() -> Self {
        Arr::new()
    }
}

impl<T: Flat> Clone for Arr<T> {
    fn clone(&self) -> Self {
        match &self.r {
            Repr::Owned(v) => Arr { r: Repr::Owned(v.clone()) },
            Repr::Mapped { map, ptr, len } => Arr { r: Repr::Mapped { map: map.clone(), ptr: *ptr, len: *len } },
        }
    }
}

impl<T: Flat> Deref for Arr<T> {
    type Target = [T];
    #[inline]
    fn deref(&self) -> &[T] {
        self.as_slice()
    }
}

impl<T: Flat> DerefMut for Arr<T> {
    #[inline]
    fn deref_mut(&mut self) -> &mut [T] {
        self.to_mut()
    }
}

impl<T: Flat> AsRef<[T]> for Arr<T> {
    fn as_ref(&self) -> &[T] {
        self
    }
}

impl<T: Flat> std::borrow::Borrow<[T]> for Arr<T> {
    fn borrow(&self) -> &[T] {
        self
    }
}

impl<T: Flat + fmt::Debug> fmt::Debug for Arr<T> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.as_slice().fmt(f)
    }
}

impl<T: Flat + PartialEq> PartialEq for Arr<T> {
    fn eq(&self, o: &Self) -> bool {
        self.as_slice() == o.as_slice()
    }
}
impl<T: Flat + Eq> Eq for Arr<T> {}

impl<T: Flat + PartialEq> PartialEq<Vec<T>> for Arr<T> {
    fn eq(&self, o: &Vec<T>) -> bool {
        self.as_slice() == o.as_slice()
    }
}

impl<T: Flat + std::hash::Hash> std::hash::Hash for Arr<T> {
    fn hash<H: std::hash::Hasher>(&self, h: &mut H) {
        self.as_slice().hash(h)
    }
}

impl<T: Flat> From<Vec<T>> for Arr<T> {
    fn from(v: Vec<T>) -> Self {
        Arr { r: Repr::Owned(v) }
    }
}

impl<T: Flat> From<&[T]> for Arr<T> {
    fn from(v: &[T]) -> Self {
        Arr { r: Repr::Owned(v.to_vec()) }
    }
}

impl<T: Flat> From<Arr<T>> for Vec<T> {
    fn from(a: Arr<T>) -> Self {
        a.into_vec()
    }
}

impl<T: Flat> FromIterator<T> for Arr<T> {
    fn from_iter<I: IntoIterator<Item = T>>(it: I) -> Self {
        Arr { r: Repr::Owned(it.into_iter().collect()) }
    }
}

impl<T: Flat> Extend<T> for Arr<T> {
    fn extend<I: IntoIterator<Item = T>>(&mut self, it: I) {
        self.to_mut().extend(it)
    }
}

impl<'a, T: Flat> Extend<&'a T> for Arr<T> {
    fn extend<I: IntoIterator<Item = &'a T>>(&mut self, it: I) {
        self.to_mut().extend(it.into_iter().copied())
    }
}

impl<'a, T: Flat> IntoIterator for &'a Arr<T> {
    type Item = &'a T;
    type IntoIter = std::slice::Iter<'a, T>;
    fn into_iter(self) -> Self::IntoIter {
        self.as_slice().iter()
    }
}

impl<'a, T: Flat> IntoIterator for &'a mut Arr<T> {
    type Item = &'a mut T;
    type IntoIter = std::slice::IterMut<'a, T>;
    fn into_iter(self) -> Self::IntoIter {
        self.to_mut().iter_mut()
    }
}

impl<T: Flat> IntoIterator for Arr<T> {
    type Item = T;
    type IntoIter = std::vec::IntoIter<T>;
    fn into_iter(self) -> Self::IntoIter {
        self.into_vec().into_iter()
    }
}

// ------------------------------------------------------------------------------------------------ files

/// Where [`crate::io::save`] writes the arrays while it serialises the rest: the file, and how far into it.
pub(crate) struct Sink {
    pub w: Box<dyn std::io::Write>,
    pub pos: u64,
}

thread_local! {
    static SINK: RefCell<Option<Sink>> = const { RefCell::new(None) };
    static SOURCE: RefCell<Option<Arc<Mapping>>> = const { RefCell::new(None) };
}

/// Alignment of every array in a file (a cache line; the mapping itself starts on a page).
pub(crate) const ALIGN: u64 = 64;

/// Runs `f` with the arrays it serialises written to `sink`; gives the sink back.
pub(crate) fn with_sink<R>(sink: Sink, f: impl FnOnce() -> R) -> (R, Sink) {
    struct Guard(Option<Option<Sink>>);
    impl Drop for Guard {
        fn drop(&mut self) {
            if let Some(prev) = self.0.take() {
                SINK.with(|s| *s.borrow_mut() = prev);
            }
        }
    }
    let mut guard = Guard(Some(SINK.with(|s| s.borrow_mut().replace(sink))));
    let r = f();
    let sink = SINK.with(|s| std::mem::replace(&mut *s.borrow_mut(), guard.0.take().unwrap())).expect("sink");
    (r, sink)
}

/// Runs `f` with the arrays it deserialises read in place from `map`.
pub(crate) fn with_source<R>(map: Arc<Mapping>, f: impl FnOnce() -> R) -> R {
    struct Guard(Option<Arc<Mapping>>);
    impl Drop for Guard {
        fn drop(&mut self) {
            SOURCE.with(|s| *s.borrow_mut() = self.0.take());
        }
    }
    let _guard = Guard(SOURCE.with(|s| s.borrow_mut().replace(map)));
    f()
}

impl<T: Flat + Serialize> Serialize for Arr<T> {
    fn serialize<S: Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        let placed = SINK.with(|sink| -> Option<std::io::Result<(u64, u64)>> {
            let mut sink = sink.borrow_mut();
            let sink = sink.as_mut()?;
            Some((|| {
                let pad = (ALIGN - sink.pos % ALIGN) % ALIGN;
                sink.w.write_all(&[0u8; ALIGN as usize][..pad as usize])?;
                sink.pos += pad;
                let off = sink.pos;
                // SAFETY: T is Flat: no padding, so every byte of the slice is initialised.
                let bytes = unsafe { std::slice::from_raw_parts(self.as_ptr() as *const u8, std::mem::size_of_val(self.as_slice())) };
                sink.w.write_all(bytes)?;
                sink.pos += bytes.len() as u64;
                Ok((off, self.len() as u64))
            })())
        });
        match placed {
            Some(Ok(at)) => at.serialize(s),
            Some(Err(e)) => Err(serde::ser::Error::custom(e)),
            None => self.as_slice().serialize(s),
        }
    }
}

impl<'de, T: Flat + Deserialize<'de>> Deserialize<'de> for Arr<T> {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        let Some(map) = SOURCE.with(|s| s.borrow().clone()) else {
            return Vec::<T>::deserialize(d).map(Arr::from);
        };
        let (off, len) = <(u64, u64)>::deserialize(d)?;
        if len == 0 {
            return Ok(Arr::new());
        }
        let size = std::mem::size_of::<T>() as u64;
        let end = len.checked_mul(size).and_then(|n| n.checked_add(off));
        let bytes = map.bytes();
        if end.is_none_or(|e| e > bytes.len() as u64) || off % ALIGN != 0 || size == 0 {
            return Err(serde::de::Error::custom(format!("array at {off} of {len} items is not in the file")));
        }
        // SAFETY: in bounds (checked above); the mapping starts on a page, `off` is a multiple of 64 ≥ align_of T.
        let ptr = unsafe { bytes.as_ptr().add(off as usize) } as *const T;
        if std::env::var_os("KANTE_ARRAYS").is_some() {
            eprintln!("ARRAY\t{}\t{}\t{}\t{}", bytes.len(), off, len * size, std::any::type_name::<T>());
        }
        debug_assert!(ptr.is_aligned());
        Ok(Arr { r: Repr::Mapped { map, ptr, len: len as usize } })
    }
}

// ------------------------------------------------------------------------------------------------ strings

/// Strings back to back in one array of bytes, by index: `strs[i]` is a `&str`.
#[derive(Clone, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Strs {
    /// `bytes[off[i] .. off[i + 1]]` is string `i`; empty or starting with 0.
    off: Arr<u32>,
    bytes: Arr<u8>,
}

impl Strs {
    pub fn new() -> Strs {
        Strs::default()
    }
    pub fn push(&mut self, s: impl AsRef<str>) {
        if self.off.is_empty() {
            self.off.push(0);
        }
        self.bytes.extend_from_slice(s.as_ref().as_bytes());
        let end = u32::try_from(self.bytes.len()).expect("strings over 4 GB");
        self.off.push(end);
    }
    #[inline]
    pub fn len(&self) -> usize {
        self.off.len().saturating_sub(1)
    }
    #[inline]
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
    #[inline]
    pub fn get(&self, i: usize) -> Option<&str> {
        let (a, b) = (*self.off.get(i)?, *self.off.get(i + 1)?);
        // written from &str only (push); a file that says otherwise reads as an empty string
        Some(std::str::from_utf8(&self.bytes[a as usize..b as usize]).unwrap_or(""))
    }
    pub fn iter(&self) -> impl ExactSizeIterator<Item = &str> + DoubleEndedIterator + Clone + '_ {
        (0..self.len()).map(|i| &self[i])
    }
    pub fn heap_bytes(&self) -> usize {
        self.off.heap_bytes() + self.bytes.heap_bytes()
    }
    /// The first string (as `Vec<String>::first`).
    pub fn first(&self) -> Option<&str> {
        self.get(0)
    }
    /// The last string (as `Vec<String>::last`).
    pub fn last(&self) -> Option<&str> {
        self.len().checked_sub(1).map(|i| &self[i])
    }
    pub fn to_vec(&self) -> Vec<String> {
        self.iter().map(str::to_string).collect()
    }
}

impl std::ops::Index<usize> for Strs {
    type Output = str;
    #[inline]
    fn index(&self, i: usize) -> &str {
        match self.get(i) {
            Some(s) => s,
            None => panic!("string {i} of {}", self.len()),
        }
    }
}

impl fmt::Debug for Strs {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_list().entries(self.iter()).finish()
    }
}

impl<S: AsRef<str>> FromIterator<S> for Strs {
    fn from_iter<I: IntoIterator<Item = S>>(it: I) -> Self {
        let mut s = Strs::new();
        s.off.push(0);
        for x in it {
            s.push(x.as_ref());
        }
        s
    }
}

impl<S: AsRef<str>> Extend<S> for Strs {
    fn extend<I: IntoIterator<Item = S>>(&mut self, it: I) {
        for x in it {
            self.push(x.as_ref());
        }
    }
}

impl From<Vec<String>> for Strs {
    fn from(v: Vec<String>) -> Strs {
        v.iter().collect()
    }
}

impl<'a> IntoIterator for &'a Strs {
    type Item = &'a str;
    type IntoIter = Box<dyn Iterator<Item = &'a str> + 'a>;
    fn into_iter(self) -> Self::IntoIter {
        Box::new(self.iter())
    }
}

/// One long text read in place, indexed by byte ranges (as the doors' addresses).
#[derive(Clone, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Text(Arr<u8>);

impl Text {
    pub fn new() -> Text {
        Text::default()
    }
    pub fn push_str(&mut self, s: &str) {
        self.0.extend_from_slice(s.as_bytes())
    }
    pub fn heap_bytes(&self) -> usize {
        self.0.heap_bytes()
    }
}

impl Text {
    /// Bytes `a..b` as text (written from `&str` only; a range that is not text reads as empty).
    #[inline]
    pub fn slice(&self, a: usize, b: usize) -> &str {
        self.0.get(a..b).and_then(|b| std::str::from_utf8(b).ok()).unwrap_or("")
    }
    pub fn len(&self) -> usize {
        self.0.len()
    }
    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }
}

impl From<String> for Text {
    fn from(s: String) -> Text {
        Text(Arr::from(s.into_bytes()))
    }
}

impl fmt::Debug for Text {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        String::from_utf8_lossy(&self.0).fmt(f)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nested_sink_and_source_restore_outer() {
        use std::panic::{catch_unwind, AssertUnwindSafe};
        let dir = std::env::temp_dir().join(format!("kante-flat-nest-{}", std::process::id()));
        let (outer_p, inner_p) = (dir.join("outer.bin"), dir.join("inner.bin"));
        struct Outer(Arr<u32>, std::path::PathBuf, Arr<u32>);
        impl Serialize for Outer {
            fn serialize<S: Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
                use serde::ser::SerializeTuple;
                let mut t = s.serialize_tuple(2)?;
                t.serialize_element(&self.0)?;
                crate::io::save(&self.1, "v1", &Arr::from(vec![9u32, 8, 7])).map_err(serde::ser::Error::custom)?;
                let _ = catch_unwind(AssertUnwindSafe(|| with_sink(Sink { w: Box::new(Vec::<u8>::new()), pos: 0 }, || panic!())));
                t.serialize_element(&self.2)?;
                t.end()
            }
        }
        crate::io::save(&outer_p, "v1", &Outer(Arr::from(vec![1, 2]), inner_p.clone(), Arr::from(vec![3, 4]))).unwrap();
        assert_eq!(crate::io::load::<Arr<u32>>(&inner_p, "v1").unwrap().as_slice(), &[9, 8, 7]);
        let (a, b): (Arr<u32>, Arr<u32>) = crate::io::load(&outer_p, "v1").unwrap();
        assert_eq!((a.as_slice(), b.as_slice()), (&[1, 2][..], &[3, 4][..]));
        drop((a, b));
        let (m1, m2) = (
            Arc::new(Mapping::open(&std::fs::File::open(&outer_p).unwrap()).unwrap()),
            Arc::new(Mapping::open(&std::fs::File::open(&inner_p).unwrap()).unwrap()),
        );
        let head = bincode::serialize(&(ALIGN, 2u64)).unwrap();
        with_source(m1, || {
            with_source(m2.clone(), || assert_eq!(bincode::deserialize::<Arr<u32>>(&head).unwrap().as_slice(), &[9, 8]));
            let _ = catch_unwind(AssertUnwindSafe(|| with_source(m2, || panic!())));
            let out: Arr<u32> = bincode::deserialize(&head).unwrap();
            assert!(matches!(out.r, Repr::Mapped { .. }) && out.as_slice() == [1, 2]);
        });
        assert!(SINK.with(|s| s.borrow().is_none()) && SOURCE.with(|s| s.borrow().is_none()));
        let _ = std::fs::remove_dir_all(&dir);
    }
}

