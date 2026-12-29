//! Binary cache storage (`flat`, `io`) and memory accounting (`mem`).

/// Mmap-backed flat arrays (`Arr`, `Strs`, `Text`) read in place from cache files.
pub mod flat {
    use serde::de::{Deserialize, Deserializer};
    use serde::ser::{Serialize, Serializer};
    use std::cell::RefCell;
    use std::fmt;
    use std::ops::{Deref, DerefMut};
    use std::sync::Arc;

    /// Plain data with no pointers that can be stored as raw bytes.
    ///
    /// # Safety
    /// Type must be `Copy`, contain no pointers/references, and every deserialized value must have been written from a
    /// valid value via [`Flat::write_slice`]. Types with padding bytes must override [`Flat::write_slice`] to zero
    /// padding rather than reading uninitialized memory.
    pub unsafe trait Flat: Copy + Send + Sync + 'static {
        /// Writes `slice` as `size_of_val(slice)` initialized bytes (zeroing any padding bytes).
        #[inline]
        fn write_slice(slice: &[Self], w: &mut impl std::io::Write) -> std::io::Result<()> {
            // SAFETY: default impl is only used for types with no uninitialized padding bytes.
            let bytes =
                unsafe { std::slice::from_raw_parts(slice.as_ptr() as *const u8, std::mem::size_of_val(slice)) };
            w.write_all(bytes)
        }
    }

    macro_rules! flat_prim {
        ($($t:ty),*) => { $( unsafe impl Flat for $t {} )* };
    }
    flat_prim!(u8, u16, u32, u64, i8, i16, i32, i64, f32, f64);
    unsafe impl<T: Flat, const N: usize> Flat for [T; N] {
        #[inline]
        fn write_slice(slice: &[Self], w: &mut impl std::io::Write) -> std::io::Result<()> {
            // SAFETY: `[T; N]` has the same alignment and contiguous layout as `slice.len() * N` elements of `T`.
            let flat = unsafe { std::slice::from_raw_parts(slice.as_ptr() as *const T, slice.len() * N) };
            T::write_slice(flat, w)
        }
    }

    // SAFETY: `(u32, u16)` is `Copy`, has all-bits-valid fields, and `write_slice` zeroes padding bytes.
    // Its compiler-defined layout is recorded in `tuple_layout_tag()` for cache schemas.
    unsafe impl Flat for (u32, u16) {
        fn write_slice(slice: &[Self], w: &mut impl std::io::Write) -> std::io::Result<()> {
            const SZ: usize = std::mem::size_of::<(u32, u16)>();
            const O0: usize = std::mem::offset_of!((u32, u16), 0);
            const O1: usize = std::mem::offset_of!((u32, u16), 1);
            let mut buf = [0u8; 4096];
            for chunk in slice.chunks(buf.len() / SZ) {
                let n = chunk.len() * SZ;
                buf[..n].fill(0);
                for (i, &(a, b)) in chunk.iter().enumerate() {
                    let base = i * SZ;
                    buf[base + O0..base + O0 + 4].copy_from_slice(&a.to_ne_bytes());
                    buf[base + O1..base + O1 + 2].copy_from_slice(&b.to_ne_bytes());
                }
                w.write_all(&buf[..n])?;
            }
            Ok(())
        }
    }

    /// Layout signature for `(u32, u16)` so cache schemas reject files written with another tuple layout.
    pub fn tuple_layout_tag() -> String {
        format!(
            "{}-{}-{}",
            std::mem::size_of::<(u32, u16)>(),
            std::mem::offset_of!((u32, u16), 0),
            std::mem::offset_of!((u32, u16), 1)
        )
    }

    /// Serde helper that always encodes `Arr<T>` inline as a slice/`Vec<T>`, bypassing `SINK`/`SOURCE`.
    pub mod inline {
        use super::{Arr, Flat};
        use serde::{Deserialize, Deserializer, Serialize, Serializer};

        pub fn serialize<S: Serializer, T: Flat + Serialize>(a: &Arr<T>, s: S) -> Result<S::Ok, S::Error> {
            a.as_slice().serialize(s)
        }
        pub fn deserialize<'de, D: Deserializer<'de>, T: Flat + Deserialize<'de>>(d: D) -> Result<Arr<T>, D::Error> {
            Vec::<T>::deserialize(d).map(Arr::from)
        }
    }

    /// Implements [`Flat`] for a struct, asserting at compile time that it has no padding.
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
                fn g() { $( f::<$ft>(); )+ }
            };
            unsafe impl $crate::flat::Flat for $t {}
        };
    }

    /// Implements [`Flat`] for a fieldless `#[repr(u8|u16|...)]` enum.
    #[macro_export]
    macro_rules! flat_enum {
        ($t:ty : $repr:ty) => {
            const _: () =
                assert!(std::mem::size_of::<$t>() == std::mem::size_of::<$repr>(), concat!("repr of ", stringify!($t)));
            unsafe impl $crate::flat::Flat for $t {}
        };
    }

    pub struct Mapping {
        map: memmap2::Mmap,
    }

    impl Mapping {
        pub fn open(file: &std::fs::File) -> std::io::Result<Mapping> {
            // SAFETY: cache files are written atomically via temp+rename and mapped read-only.
            Ok(Mapping { map: unsafe { memmap2::Mmap::map(file)? } })
        }
        pub fn bytes(&self) -> &[u8] {
            &self.map
        }
        pub fn advise_random(&self) {
            #[cfg(unix)]
            let _ = self.map.advise(memmap2::Advice::Random);
        }
        pub fn release(&self) {
            #[cfg(unix)]
            // SAFETY: shared immutable mapping; pages re-fault identically on next access.
            let _ = unsafe { self.map.unchecked_advise(memmap2::UncheckedAdvice::DontNeed) };
        }
    }

    enum Repr<T> {
        Owned(Vec<T>),
        Mapped { map: Arc<Mapping>, ptr: *const T, len: usize },
    }

    pub struct Arr<T: Flat> {
        r: Repr<T>,
    }

    // SAFETY: mapped `Arr` only reads immutable memory kept alive by `Arc<Mapping>`.
    unsafe impl<T: Flat> Send for Arr<T> {}
    unsafe impl<T: Flat> Sync for Arr<T> {}

    impl<T: Flat> Arr<T> {
        pub const fn new() -> Self {
            Arr { r: Repr::Owned(Vec::new()) }
        }
        pub fn with_capacity(n: usize) -> Self {
            Arr { r: Repr::Owned(Vec::with_capacity(n)) }
        }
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
                // SAFETY: validated bounds, alignment, and `Flat` invariant on deserialize.
                Repr::Mapped { ptr, len, .. } => unsafe { std::slice::from_raw_parts(*ptr, *len) },
            }
        }
        pub fn release(&self) {
            if let Repr::Mapped { map, .. } = &self.r {
                map.release();
            }
        }
        pub fn is_mapped(&self) -> bool {
            matches!(self.r, Repr::Mapped { .. })
        }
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
                self.to_mut().truncate(n);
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
                v.shrink_to_fit();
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

    pub(crate) struct Sink {
        pub w: Box<dyn std::io::Write>,
        pub pos: u64,
        pub hash: Option<crate::io::Hasher>,
    }

    impl Sink {
        pub fn write_all(&mut self, buf: &[u8]) -> std::io::Result<()> {
            self.w.write_all(buf)?;
            if let Some(h) = &mut self.hash {
                h.update(buf);
            }
            self.pos += buf.len() as u64;
            Ok(())
        }
    }

    impl std::io::Write for Sink {
        fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
            self.write_all(buf)?;
            Ok(buf.len())
        }
        fn write_all(&mut self, buf: &[u8]) -> std::io::Result<()> {
            Sink::write_all(self, buf)
        }
        fn flush(&mut self) -> std::io::Result<()> {
            self.w.flush()
        }
    }

    thread_local! {
        static SINK: RefCell<Option<Sink>> = const { RefCell::new(None) };
        static SOURCE: RefCell<Option<(Arc<Mapping>, u64)>> = const { RefCell::new(None) };
    }

    pub(crate) const ALIGN: u64 = 64;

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

    #[cfg(test)]
    pub(crate) fn with_source<R>(map: Arc<Mapping>, f: impl FnOnce() -> R) -> R {
        let end = map.bytes().len() as u64;
        with_source_end(map, end, f)
    }

    pub(crate) fn with_source_end<R>(map: Arc<Mapping>, data_end: u64, f: impl FnOnce() -> R) -> R {
        struct Guard(Option<(Arc<Mapping>, u64)>);
        impl Drop for Guard {
            fn drop(&mut self) {
                SOURCE.with(|s| *s.borrow_mut() = self.0.take());
            }
        }
        let _guard = Guard(SOURCE.with(|s| s.borrow_mut().replace((map, data_end))));
        f()
    }

    impl<T: Flat + Serialize> Serialize for Arr<T> {
        fn serialize<S: Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
            let placed = SINK.with(|sink| -> Option<std::io::Result<(u64, u64)>> {
                let mut sink = sink.borrow_mut();
                let sink = sink.as_mut()?;
                Some((|| {
                    let pad = (ALIGN - sink.pos % ALIGN) % ALIGN;
                    sink.write_all(&[0u8; ALIGN as usize][..pad as usize])?;
                    let off = sink.pos;
                    T::write_slice(self.as_slice(), sink)?;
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
            let Some((map, data_end)) = SOURCE.with(|s| s.borrow().clone()) else {
                return Vec::<T>::deserialize(d).map(Arr::from);
            };
            let (off, len) = <(u64, u64)>::deserialize(d)?;
            if len == 0 {
                return Ok(Arr::new());
            }
            const { assert!(std::mem::align_of::<T>() <= ALIGN as usize) };
            let size = std::mem::size_of::<T>() as u64;
            let bytes = map.bytes();
            let limit = data_end.min(bytes.len() as u64);
            let end = len.checked_mul(size).and_then(|n| n.checked_add(off));
            if end.is_none_or(|e| e > limit)
                || off % ALIGN != 0
                || size == 0
                || usize::try_from(off).is_err()
                || usize::try_from(len).is_err()
            {
                return Err(serde::de::Error::custom(format!("array at {off} of {len} items is not in the file")));
            }
            // SAFETY: bounds checked against `map.bytes()` above; `off` is 64-byte aligned >= align_of::<T>().
            let ptr = unsafe { bytes.as_ptr().add(off as usize) } as *const T;
            if std::env::var_os("KANTE_ARRAYS").is_some() {
                eprintln!("ARRAY\t{}\t{}\t{}\t{}", bytes.len(), off, len * size, std::any::type_name::<T>());
            }
            debug_assert!(ptr.is_aligned());
            Ok(Arr { r: Repr::Mapped { map, ptr, len: len as usize } })
        }
    }

    /// Packed string array backed by `Arr<u32>` offsets + `Arr<u8>` bytes.
    #[derive(Clone, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
    pub struct Strs {
        off: Arr<u32>,
        bytes: Arr<u8>,
    }

    impl Strs {
        pub fn new() -> Strs {
            Strs::default()
        }
        pub fn from_parts(off: Arr<u32>, bytes: Arr<u8>) -> Strs {
            Strs { off, bytes }
        }
        pub fn parts(&self) -> (&Arr<u32>, &Arr<u8>) {
            (&self.off, &self.bytes)
        }
        pub fn push(&mut self, s: impl AsRef<str>) {
            if self.off.is_empty() {
                self.off.push(0);
            }
            self.bytes.extend_from_slice(s.as_ref().as_bytes());
            self.off.push(u32::try_from(self.bytes.len()).expect("strings over 4 GB"));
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
            Some(std::str::from_utf8(self.bytes.get(a as usize..b as usize)?).unwrap_or(""))
        }
        pub fn iter(&self) -> impl ExactSizeIterator<Item = &str> + DoubleEndedIterator + Clone + '_ {
            (0..self.len()).map(|i| &self[i])
        }
        pub fn heap_bytes(&self) -> usize {
            self.off.heap_bytes() + self.bytes.heap_bytes()
        }
        pub fn first(&self) -> Option<&str> {
            self.get(0)
        }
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
            self.get(i).unwrap_or_else(|| panic!("string {i} of {}", self.len()))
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
            s.extend(it);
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

    /// Flat UTF-8 byte buffer read in place by byte ranges.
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
                    let _ = catch_unwind(AssertUnwindSafe(|| {
                        with_sink(Sink { w: Box::new(Vec::<u8>::new()), pos: 0, hash: None }, || panic!())
                    }));
                    t.serialize_element(&self.2)?;
                    t.end()
                }
            }
            crate::io::save(&outer_p, "v1", &Outer(Arr::from(vec![1, 2]), inner_p.clone(), Arr::from(vec![3, 4])))
                .unwrap();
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
                with_source(m2.clone(), || {
                    assert_eq!(bincode::deserialize::<Arr<u32>>(&head).unwrap().as_slice(), &[9, 8])
                });
                let _ = catch_unwind(AssertUnwindSafe(|| with_source(m2, || panic!())));
                let out: Arr<u32> = bincode::deserialize(&head).unwrap();
                assert!(matches!(out.r, Repr::Mapped { .. }) && out.as_slice() == [1, 2]);
            });
            assert!(SINK.with(|s| s.borrow().is_none()) && SOURCE.with(|s| s.borrow().is_none()));
            let _ = std::fs::remove_dir_all(&dir);
        }
    }
}

/// Atomic cache file save/load (`data/built/*.bin`) with schema version checks.
pub mod io {
    use super::flat::{self, Mapping, Sink};
    use anyhow::{bail, ensure, Context, Result};
    use bincode::Options;
    use serde::{de::DeserializeOwned, Serialize};
    use std::fs::File;
    use std::io::{BufWriter, Read, Seek, SeekFrom, Write};
    use std::path::Path;
    use std::sync::Arc;

    const MAGIC: &[u8; 8] = b"KANTE\0\0\x02";
    const MAGIC_CHECKED: &[u8; 8] = b"KANTE\0\0\x03";
    const END: &[u8; 8] = b"KANTEEND";
    const TRAILER: usize = 32;
    const CHECKSUM_LEN: usize = 32;
    const TRAILER_CHECKED: usize = TRAILER + CHECKSUM_LEN;
    const HEADER_LIMIT: u64 = 512 << 20;
    const IO_BUF: usize = 64 << 10;

    /// Streaming 256-bit (4-lane) integrity checksum over arbitrary chunk sizes.
    pub struct Hasher {
        lanes: [u64; 4],
        tail: [u8; 32],
        tail_len: usize,
        len: u64,
    }

    impl Hasher {
        pub fn new() -> Self {
            Hasher { lanes: [1, 2, 3, 4], tail: [0; 32], tail_len: 0, len: 0 }
        }
        #[inline]
        fn mix(h: u64, w: u64) -> u64 {
            (h ^ w).rotate_left(23).wrapping_mul(0x9e37_79b9_7f4a_7c15)
        }
        #[inline]
        fn block(&mut self, block: &[u8; 32]) {
            for (h, w) in self.lanes.iter_mut().zip(block.chunks_exact(8)) {
                *h = Self::mix(*h, u64::from_le_bytes(w.try_into().unwrap()));
            }
        }
        pub fn update(&mut self, mut bytes: &[u8]) {
            self.len += bytes.len() as u64;
            if self.tail_len > 0 {
                let take = (32 - self.tail_len).min(bytes.len());
                self.tail[self.tail_len..self.tail_len + take].copy_from_slice(&bytes[..take]);
                self.tail_len += take;
                bytes = &bytes[take..];
                if self.tail_len == 32 {
                    let block = self.tail;
                    self.block(&block);
                    self.tail_len = 0;
                }
            }
            let chunks = bytes.chunks_exact(32);
            let rest = chunks.remainder();
            for block in chunks {
                self.block(block.try_into().unwrap());
            }
            if !rest.is_empty() {
                self.tail[..rest.len()].copy_from_slice(rest);
                self.tail_len = rest.len();
            }
        }
        pub fn finish(mut self) -> [u8; CHECKSUM_LEN] {
            if self.tail_len > 0 {
                self.tail[self.tail_len..].fill(0);
                let block = self.tail;
                self.block(&block);
            }
            let folded = self.lanes.into_iter().fold(self.len, Self::mix);
            let mut out = [0u8; CHECKSUM_LEN];
            for (i, h) in self.lanes.iter_mut().enumerate() {
                *h = Self::mix(*h, folded ^ ((i as u64).wrapping_add(1).wrapping_mul(0x517c_c1b7_2722_0a95)));
                out[i * 8..i * 8 + 8].copy_from_slice(&h.to_le_bytes());
            }
            out
        }
    }

    impl Default for Hasher {
        fn default() -> Self {
            Self::new()
        }
    }

    fn header_bincode() -> impl Options {
        bincode::DefaultOptions::new().with_fixint_encoding().allow_trailing_bytes().with_limit(HEADER_LIMIT)
    }

    pub fn save<T: Serialize>(path: &Path, schema: &str, value: &T) -> Result<()> {
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let tmp = path.with_extension("tmp");
        {
            let mut w = BufWriter::with_capacity(
                IO_BUF,
                File::create(&tmp).with_context(|| format!("create {}", tmp.display()))?,
            );
            let s = schema.as_bytes();
            w.write_all(MAGIC)?;
            w.write_all(&(s.len() as u32).to_le_bytes())?;
            w.write_all(s)?;
            let (pos, mut header) = ((MAGIC.len() + 4 + s.len()) as u64, Vec::new());
            let (r, Sink { mut w, pos, .. }) = flat::with_sink(Sink { w: Box::new(w), pos, hash: None }, || {
                bincode::serialize_into(&mut header, value)
            });
            r?;
            w.write_all(&header)?;
            let len = pos + header.len() as u64 + TRAILER as u64;
            for v in [pos, header.len() as u64, len] {
                w.write_all(&v.to_le_bytes())?;
            }
            w.write_all(END)?;
            w.flush()?;
        }
        std::fs::rename(&tmp, path)?;
        Ok(())
    }

    /// Writes a self-contained checksummed cache file directly to `part` and calls `sync_all()`.
    /// The caller renames `part` onto the final path atomically.
    pub fn save_checked<T: Serialize>(part: &Path, schema: &str, value: &T) -> Result<()> {
        if let Some(dir) = part.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let file = File::create(part).with_context(|| format!("create {}", part.display()))?;
        let sync_file = file.try_clone()?;
        let mut sink = Sink { w: Box::new(BufWriter::with_capacity(IO_BUF, file)), pos: 0, hash: Some(Hasher::new()) };
        let s = schema.as_bytes();
        sink.write_all(MAGIC_CHECKED)?;
        sink.write_all(&(s.len() as u32).to_le_bytes())?;
        sink.write_all(s)?;
        let mut header = Vec::new();
        let (r, mut sink) = flat::with_sink(sink, || bincode::serialize_into(&mut header, value));
        r?;
        let pos = sink.pos;
        sink.write_all(&header)?;
        let total = pos + header.len() as u64 + TRAILER_CHECKED as u64;
        for v in [pos, header.len() as u64, total] {
            sink.write_all(&v.to_le_bytes())?;
        }
        let sum = sink.hash.take().unwrap().finish();
        sink.w.write_all(&sum)?;
        sink.w.write_all(END)?;
        sink.w.flush()?;
        drop(sink);
        sync_file.sync_all()?;
        Ok(())
    }

    /// Builds a `KANTE\0\0\x03` checked cache file by streaming arrays directly to disk using a fixed 64 KB buffer.
    pub struct StreamWriter {
        file: File,
        pos: u64,
        buf: Vec<u8>,
    }

    impl StreamWriter {
        pub fn create(part: &Path, schema: &str) -> Result<Self> {
            if let Some(dir) = part.parent() {
                std::fs::create_dir_all(dir)?;
            }
            let mut file = std::fs::OpenOptions::new()
                .create(true)
                .truncate(true)
                .read(true)
                .write(true)
                .open(part)
                .with_context(|| format!("create {}", part.display()))?;
            let s = schema.as_bytes();
            file.write_all(MAGIC_CHECKED)?;
            file.write_all(&(s.len() as u32).to_le_bytes())?;
            file.write_all(s)?;
            let pos = (MAGIC_CHECKED.len() + 4 + s.len()) as u64;
            Ok(StreamWriter { file, pos, buf: Vec::with_capacity(IO_BUF) })
        }

        pub fn align(&mut self) -> Result<u64> {
            let pad = (flat::ALIGN - self.pos % flat::ALIGN) % flat::ALIGN;
            if pad > 0 {
                self.file.seek(SeekFrom::Start(self.pos))?;
                self.file.write_all(&[0u8; flat::ALIGN as usize][..pad as usize])?;
                self.pos += pad;
            }
            Ok(self.pos)
        }

        /// Reserves 64-byte-aligned zero-filled space for `len` elements of `T`, returning `(off, len)`.
        pub fn reserve_arr<T: flat::Flat>(&mut self, len: u64) -> Result<(u64, u64)> {
            if len == 0 {
                return Ok((0, 0));
            }
            let off = self.align()?;
            let bytes = len.checked_mul(std::mem::size_of::<T>() as u64).context("array size overflow")?;
            let end = off.checked_add(bytes).context("file size overflow")?;
            self.file.set_len(end)?;
            self.pos = end;
            Ok((off, len))
        }

        /// Streams `len` elements produced by `next` into a 64-byte-aligned array using <= 64 KB of memory.
        pub fn write_arr_from<T: flat::Flat>(
            &mut self,
            len: u64,
            mut next: impl FnMut(usize) -> Result<T>,
        ) -> Result<(u64, u64)> {
            if len == 0 {
                return Ok((0, 0));
            }
            let off = self.align()?;
            self.file.seek(SeekFrom::Start(off))?;
            let sz = std::mem::size_of::<T>();
            let cap = (IO_BUF / sz.max(1)).max(1);
            let mut chunk = Vec::with_capacity(cap.min(len as usize));
            let mut done = 0usize;
            while (done as u64) < len {
                let take = cap.min((len - done as u64) as usize);
                chunk.clear();
                for j in 0..take {
                    chunk.push(next(done + j)?);
                }
                self.buf.clear();
                T::write_slice(&chunk, &mut self.buf)?;
                self.file.write_all(&self.buf)?;
                done += take;
            }
            self.pos = off + len * sz as u64;
            Ok((off, len))
        }

        pub fn write_slice<T: flat::Flat>(&mut self, slice: &[T]) -> Result<(u64, u64)> {
            if slice.is_empty() {
                return Ok((0, 0));
            }
            let off = self.align()?;
            self.file.seek(SeekFrom::Start(off))?;
            let sz = std::mem::size_of::<T>();
            let cap = (IO_BUF / sz.max(1)).max(1);
            for chunk in slice.chunks(cap) {
                self.buf.clear();
                T::write_slice(chunk, &mut self.buf)?;
                self.file.write_all(&self.buf)?;
            }
            self.pos = off + (slice.len() * sz) as u64;
            Ok((off, slice.len() as u64))
        }

        /// Writes `slice` at a previously reserved byte offset `off` without changing `self.pos`.
        pub fn write_at<T: flat::Flat>(&mut self, off: u64, slice: &[T]) -> Result<()> {
            if slice.is_empty() {
                return Ok(());
            }
            self.file.seek(SeekFrom::Start(off))?;
            let sz = std::mem::size_of::<T>();
            let cap = (IO_BUF / sz.max(1)).max(1);
            for chunk in slice.chunks(cap) {
                self.buf.clear();
                T::write_slice(chunk, &mut self.buf)?;
                self.file.write_all(&self.buf)?;
            }
            Ok(())
        }

        /// Streams arbitrary bytes via a 64 KB `BufWriter` into a 64-byte-aligned `Arr<u8>` region.
        pub fn write_bytes_stream(
            &mut self,
            f: impl FnOnce(&mut BufWriter<&mut File>) -> Result<()>,
        ) -> Result<(u64, u64)> {
            let off = self.align()?;
            self.file.seek(SeekFrom::Start(off))?;
            {
                let mut w = BufWriter::with_capacity(IO_BUF, &mut self.file);
                f(&mut w)?;
                w.flush()?;
            }
            let end = self.file.stream_position()?;
            let len = end - off;
            self.pos = end;
            Ok(if len == 0 { (0, 0) } else { (off, len) })
        }

        /// Streams `count` strings into a `Strs` pair `((off_pos, off_len), (bytes_pos, bytes_len))` using <= 192 KB.
        pub fn write_strs_stream(
            &mut self,
            count: usize,
            mut next: impl FnMut(usize, &mut Vec<u8>) -> Result<()>,
        ) -> Result<((u64, u64), (u64, u64))> {
            if count == 0 {
                return Ok(((0, 0), (0, 0)));
            }
            let off_desc = self.reserve_arr::<u32>((count + 1) as u64)?;
            let bytes_off = self.align()?;
            let (mut off_cursor, mut bytes_cursor) = (off_desc.0, bytes_off);
            let mut off_buf = Vec::<u32>::with_capacity(IO_BUF / 4);
            let mut bytes_buf = Vec::<u8>::with_capacity(IO_BUF);
            let mut tmp = Vec::<u8>::new();
            let mut cur_byte = 0u32;

            let flush_offs = |file: &mut File, cursor: &mut u64, buf: &mut Vec<u32>| -> Result<()> {
                if !buf.is_empty() {
                    file.seek(SeekFrom::Start(*cursor))?;
                    flat::Flat::write_slice(buf.as_slice(), file)?;
                    *cursor += (buf.len() * 4) as u64;
                    buf.clear();
                }
                Ok(())
            };
            let flush_bytes = |file: &mut File, cursor: &mut u64, buf: &mut Vec<u8>| -> Result<()> {
                if !buf.is_empty() {
                    file.seek(SeekFrom::Start(*cursor))?;
                    file.write_all(buf)?;
                    *cursor += buf.len() as u64;
                    buf.clear();
                }
                Ok(())
            };

            for i in 0..count {
                off_buf.push(cur_byte);
                if off_buf.len() == off_buf.capacity() {
                    flush_offs(&mut self.file, &mut off_cursor, &mut off_buf)?;
                }
                tmp.clear();
                next(i, &mut tmp)?;
                cur_byte = cur_byte
                    .checked_add(u32::try_from(tmp.len()).context("strings over 4 GB")?)
                    .context("strings over 4 GB")?;
                if bytes_buf.len() + tmp.len() > bytes_buf.capacity() {
                    flush_bytes(&mut self.file, &mut bytes_cursor, &mut bytes_buf)?;
                }
                if tmp.len() >= bytes_buf.capacity() {
                    self.file.seek(SeekFrom::Start(bytes_cursor))?;
                    self.file.write_all(&tmp)?;
                    bytes_cursor += tmp.len() as u64;
                } else {
                    bytes_buf.extend_from_slice(&tmp);
                }
            }
            off_buf.push(cur_byte);
            flush_offs(&mut self.file, &mut off_cursor, &mut off_buf)?;
            flush_bytes(&mut self.file, &mut bytes_cursor, &mut bytes_buf)?;
            self.pos = bytes_cursor;
            let bytes_desc = if cur_byte == 0 { (0, 0) } else { (bytes_off, cur_byte as u64) };
            Ok((off_desc, bytes_desc))
        }

        /// Reads, mutates, and writes back an already-written array in <= 64 KB chunks.
        pub fn patch_arr<T: flat::Flat>(
            &mut self,
            (off, len): (u64, u64),
            mut f: impl FnMut(usize, &mut [T]) -> Result<()>,
        ) -> Result<()> {
            if len == 0 {
                return Ok(());
            }
            let sz = std::mem::size_of::<T>();
            let cap = (IO_BUF / sz.max(1)).max(1);
            let mut raw = vec![0u8; cap.min(len as usize) * sz];
            let mut chunk: Vec<std::mem::MaybeUninit<T>> = Vec::with_capacity(cap.min(len as usize));
            let mut done = 0usize;
            while (done as u64) < len {
                let take = cap.min((len - done as u64) as usize);
                let byte_len = take * sz;
                let at = off + (done * sz) as u64;
                self.file.seek(SeekFrom::Start(at))?;
                self.file.read_exact(&mut raw[..byte_len])?;
                chunk.clear();
                chunk.resize(take, std::mem::MaybeUninit::uninit());
                // SAFETY: `raw[..byte_len]` holds initialized bytes produced by `T::write_slice`.
                let slice = unsafe {
                    std::ptr::copy_nonoverlapping(raw.as_ptr(), chunk.as_mut_ptr() as *mut u8, byte_len);
                    std::slice::from_raw_parts_mut(chunk.as_mut_ptr() as *mut T, take)
                };
                f(done, slice)?;
                self.buf.clear();
                T::write_slice(slice, &mut self.buf)?;
                self.file.seek(SeekFrom::Start(at))?;
                self.file.write_all(&self.buf)?;
                done += take;
            }
            Ok(())
        }

        /// Reads `out.len()` elements of `T` starting at element `start` of array `(off, len)`.
        pub fn read_arr_slice<T: flat::Flat>(
            &mut self,
            (off, len): (u64, u64),
            start: usize,
            out: &mut [T],
        ) -> Result<()> {
            if out.is_empty() {
                return Ok(());
            }
            let end = (start as u64).checked_add(out.len() as u64).context("array range overflow")?;
            ensure!(end <= len, "array read out of range");
            let sz = std::mem::size_of::<T>();
            let cap = (IO_BUF / sz.max(1)).max(1);
            self.file.seek(SeekFrom::Start(off + (start * sz) as u64))?;
            let mut done = 0usize;
            while done < out.len() {
                let take = cap.min(out.len() - done);
                let byte_len = take * sz;
                self.buf.resize(byte_len, 0);
                self.file.read_exact(&mut self.buf[..byte_len])?;
                // SAFETY: `self.buf[..byte_len]` holds initialized bytes written via `T::write_slice`.
                unsafe {
                    std::ptr::copy_nonoverlapping(self.buf.as_ptr(), out.as_mut_ptr().add(done) as *mut u8, byte_len);
                }
                done += take;
            }
            Ok(())
        }

        /// Writes `header`, trailer, and 256-bit checksum over the whole file, then calls `sync_all()`.
        pub fn finish<H: Serialize>(mut self, header: &H) -> Result<()> {
            let header_off = self.pos;
            self.file.seek(SeekFrom::Start(header_off))?;
            {
                let mut w = BufWriter::with_capacity(IO_BUF, &mut self.file);
                bincode::serialize_into(&mut w, header)?;
                w.flush()?;
            }
            let end_pos = self.file.stream_position()?;
            let header_len = end_pos - header_off;
            let total = end_pos + TRAILER_CHECKED as u64;
            for v in [header_off, header_len, total] {
                self.file.write_all(&v.to_le_bytes())?;
            }
            let hash_end = end_pos + 24;
            self.file.seek(SeekFrom::Start(0))?;
            self.buf.resize(IO_BUF, 0);
            let (mut rem, mut hasher) = (hash_end, Hasher::new());
            while rem > 0 {
                let want = (rem as usize).min(self.buf.len());
                let n = self.file.read(&mut self.buf[..want])?;
                ensure!(n > 0, "short read while hashing");
                hasher.update(&self.buf[..n]);
                rem -= n as u64;
            }
            let sum = hasher.finish();
            self.file.seek(SeekFrom::Start(hash_end))?;
            self.file.write_all(&sum)?;
            self.file.write_all(END)?;
            ensure!(self.file.stream_position()? == total, "unexpected file length");
            self.file.sync_all()?;
            Ok(())
        }
    }

    /// Streams the whole opened `file` in a fixed 64 KB buffer and checks its embedded 256-bit checksum.
    pub fn verify_checked(file: &mut File) -> Result<()> {
        let len = file.metadata()?.len();
        ensure!(len >= (MAGIC_CHECKED.len() + 4 + TRAILER_CHECKED) as u64, "cut short");
        file.seek(SeekFrom::Start(0))?;
        let mut remaining = len - (CHECKSUM_LEN + END.len()) as u64;
        let (mut buf, mut hasher) = (vec![0u8; IO_BUF], Hasher::new());
        while remaining > 0 {
            let want = (remaining as usize).min(buf.len());
            let n = file.read(&mut buf[..want])?;
            ensure!(n > 0, "cut short");
            hasher.update(&buf[..n]);
            remaining -= n as u64;
        }
        let mut tail = [0u8; CHECKSUM_LEN + END.len()];
        file.read_exact(&mut tail)?;
        ensure!(&tail[CHECKSUM_LEN..] == END, "missing trailer");
        ensure!(hasher.finish() == tail[..CHECKSUM_LEN], "damaged");
        Ok(())
    }

    fn load_mapped<T: DeserializeOwned>(
        file: &File,
        path: &Path,
        schema: &str,
        magic: &[u8; 8],
        trailer: usize,
    ) -> Result<T> {
        let map = Arc::new(Mapping::open(file).with_context(|| format!("map {}", path.display()))?);
        let (b, head) = (map.bytes(), magic.len() + 4);
        if b.len() < head + trailer || &b[..magic.len()] != magic {
            bail!("{}: not a Kante cache file (rebuild the data)", path.display());
        }
        let n = u32::from_le_bytes(b[8..12].try_into().unwrap()) as usize;
        let Some(schema_end) = head.checked_add(n) else {
            bail!("{}: cut short or damaged (rebuild the data)", path.display());
        };
        let Some(got) = b.get(head..schema_end) else {
            bail!("{}: cut short or damaged (rebuild the data)", path.display());
        };
        if got != schema.as_bytes() {
            bail!(
                "{}: schema {:?} but expected {:?}; rebuild the data",
                path.display(),
                String::from_utf8_lossy(got),
                schema
            );
        }
        let t = &b[b.len() - trailer..];
        let word = |i: usize| u64::from_le_bytes(t[i * 8..i * 8 + 8].try_into().unwrap());
        let (off, len, total) = (word(0), word(1), word(2));
        let end_ok = &t[trailer - END.len()..] == END;
        let range_ok = off >= schema_end as u64
            && total == b.len() as u64
            && off.checked_add(len).and_then(|e| e.checked_add(trailer as u64)) == Some(total);
        let header = range_ok
            .then(|| {
                let lo = usize::try_from(off).ok()?;
                let hi = usize::try_from(off + len).ok()?;
                b.get(lo..hi)
            })
            .flatten();
        let Some(header) = header.filter(|_| end_ok) else {
            bail!("{}: cut short or damaged (rebuild the data)", path.display());
        };
        flat::with_source_end(map.clone(), off, || header_bincode().deserialize(header))
            .with_context(|| format!("read {}", path.display()))
    }

    pub fn load<T: DeserializeOwned>(path: &Path, schema: &str) -> Result<T> {
        let file = File::open(path).with_context(|| format!("open {}", path.display()))?;
        load_mapped(&file, path, schema, MAGIC, TRAILER)
    }

    /// Maps an already-opened checked cache file (`MAGIC_CHECKED`) without reopening `path` (avoids TOCTOU).
    pub fn load_checked_file<T: DeserializeOwned>(file: &File, path: &Path, schema: &str) -> Result<T> {
        load_mapped(file, path, schema, MAGIC_CHECKED, TRAILER_CHECKED)
    }

    pub fn schema_of(path: &Path) -> Option<String> {
        let mut r = File::open(path).ok()?;
        let (mut magic, mut len) = ([0u8; 8], [0u8; 4]);
        r.read_exact(&mut magic).ok()?;
        if &magic != MAGIC && &magic != MAGIC_CHECKED {
            return None;
        }
        r.read_exact(&mut len).ok()?;
        let n = u32::from_le_bytes(len) as usize;
        if n > 256 {
            return None;
        }
        let mut s = vec![0u8; n];
        r.read_exact(&mut s).ok()?;
        String::from_utf8(s).ok()
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use crate::flat::{Arr, Strs};

        #[derive(Serialize, serde::Deserialize, PartialEq, Debug)]
        struct S {
            name: String,
            a: Arr<u32>,
            b: Vec<Arr<u8>>,
            c: Arr<[i16; 2]>,
            s: Strs,
            e: Arr<u64>,
        }

        #[test]
        fn arrays_read_in_place() {
            let dir = std::env::temp_dir().join(format!("kante-io-test-{}", std::process::id()));
            let p = dir.join("x.bin");
            let v = S {
                name: "x".into(),
                a: (0..1000u32).collect(),
                b: vec![vec![1u8, 2, 3].into(), Arr::new()],
                c: vec![[1, -2], [3, 4]].into(),
                s: ["", "zürich", "bern"].into_iter().collect(),
                e: Arr::new(),
            };
            save(&p, "t-1", &v).unwrap();
            assert!(std::fs::metadata(&p).unwrap().len() < 4000 + 64 * 5 + 200);
            let mut w: S = load(&p, "t-1").unwrap();
            assert_eq!(v, w);
            assert!(w.a.is_mapped() && w.c.is_mapped() && w.b[0].is_mapped());
            assert_eq!(&w.s[1], "zürich");
            assert_eq!(w.s.len(), 3);
            assert!(load::<S>(&p, "t-2").is_err());
            assert_eq!(schema_of(&p).as_deref(), Some("t-1"));
            w.a.push(7);
            assert!(!w.a.is_mapped() && w.a.len() == 1001);
            assert_eq!(bincode::serialize(&v.a).unwrap(), bincode::serialize(&v.a.to_vec()).unwrap());
            let all = std::fs::read(&p).unwrap();
            drop(w);
            std::fs::write(&p, &all[..all.len() - 3]).unwrap();
            assert!(load::<S>(&p, "t-1").is_err());
            let _ = std::fs::remove_dir_all(&dir);
        }

        #[test]
        fn out_of_range_and_corrupt_checked_files_are_rejected() {
            let dir = std::env::temp_dir().join(format!("kante-io-bounds-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&dir);
            let p = dir.join("c.kept");
            let v: Arr<u32> = (0..16u32).collect();
            save_checked(&p, "c-1", &v).unwrap();
            let mut f = File::open(&p).unwrap();
            verify_checked(&mut f).unwrap();
            let loaded: Arr<u32> = load_checked_file(&f, &p, "c-1").unwrap();
            assert!(loaded.is_mapped() && loaded.as_slice() == v.as_slice());
            drop((loaded, f));

            // Flipping any byte (data, header, trailer, checksum) fails verify_checked.
            let raw = std::fs::read(&p).unwrap();
            for &at in &[0usize, 12, 64, raw.len() - 50, raw.len() - 20, raw.len() - 1] {
                let mut bad = raw.clone();
                bad[at] ^= 0x80;
                let bp = dir.join(format!("bad-{at}.kept"));
                std::fs::write(&bp, &bad).unwrap();
                let mut f = File::open(&bp).unwrap();
                assert!(verify_checked(&mut f).is_err(), "byte {at} not caught");
            }

            // Crafted files with out-of-range array descriptors, misaligned offsets, or header overflow
            // must be rejected cleanly without reading beyond the map.
            let make_checked = |name: &str, header: &[u8], off_override: Option<(u64, u64)>| {
                let path = dir.join(name);
                let mut out = Vec::new();
                out.extend_from_slice(MAGIC_CHECKED);
                out.extend_from_slice(&3u32.to_le_bytes());
                out.extend_from_slice(b"c-1");
                out.resize(128, 0);
                let pos = out.len() as u64;
                out.extend_from_slice(header);
                let total = out.len() as u64 + TRAILER_CHECKED as u64;
                let (ho, hl) = off_override.unwrap_or((pos, header.len() as u64));
                for w in [ho, hl, total] {
                    out.extend_from_slice(&w.to_le_bytes());
                }
                let mut h = Hasher::new();
                h.update(&out);
                out.extend_from_slice(&h.finish());
                out.extend_from_slice(END);
                std::fs::write(&path, &out).unwrap();
                path
            };
            for (name, desc) in [
                ("past-end.kept", (64u64, 100u64)),
                ("overflow-mul.kept", (64u64, u64::MAX / 2)),
                ("overflow-add.kept", (u64::MAX - 63, 1u64)),
                ("unaligned.kept", (68u64, 1u64)),
                ("into-header.kept", (128u64, 1u64)),
            ] {
                let hdr = bincode::serialize(&desc).unwrap();
                let bp = make_checked(name, &hdr, None);
                let f = File::open(&bp).unwrap();
                assert!(load_checked_file::<Arr<u32>>(&f, &bp, "c-1").is_err(), "{name} should fail");
            }
            // Trailer overflow (`off + len + TRAILER` wrapping u64).
            let bp = make_checked("trailer-wrap.kept", &[0; 16], Some((u64::MAX - 10, 10)));
            let f = File::open(&bp).unwrap();
            assert!(load_checked_file::<Arr<u32>>(&f, &bp, "c-1").is_err());

            // Out-of-range Strs offsets return None instead of panicking.
            let bad_strs = Strs::from_parts(vec![10u32, 2, 999].into(), vec![b'a'; 4].into());
            assert_eq!(bad_strs.get(0), None);
            assert_eq!(bad_strs.get(1), None);

            let _ = std::fs::remove_dir_all(&dir);
        }
    }
}

/// Heap allocation counter (`CountingAlloc`), OS memory stats, and scratch pool accounting.
pub mod mem {
    use std::alloc::{GlobalAlloc, Layout, System};
    use std::sync::atomic::{AtomicIsize, AtomicUsize, Ordering::Relaxed};

    static LIVE: AtomicUsize = AtomicUsize::new(0);
    static PEAK: AtomicUsize = AtomicUsize::new(0);

    pub struct CountingAlloc;

    #[inline]
    fn grew(n: usize) {
        let now = LIVE.fetch_add(n, Relaxed) + n;
        if now > PEAK.load(Relaxed) {
            PEAK.fetch_max(now, Relaxed);
        }
    }

    // SAFETY: delegates directly to `System` while tracking live/peak byte counters.
    unsafe impl GlobalAlloc for CountingAlloc {
        #[inline]
        unsafe fn alloc(&self, l: Layout) -> *mut u8 {
            let p = System.alloc(l);
            if !p.is_null() {
                grew(l.size());
            }
            p
        }
        #[inline]
        unsafe fn alloc_zeroed(&self, l: Layout) -> *mut u8 {
            let p = System.alloc_zeroed(l);
            if !p.is_null() {
                grew(l.size());
            }
            p
        }
        #[inline]
        unsafe fn dealloc(&self, p: *mut u8, l: Layout) {
            System.dealloc(p, l);
            LIVE.fetch_sub(l.size(), Relaxed);
        }
        #[inline]
        unsafe fn realloc(&self, p: *mut u8, l: Layout, new: usize) -> *mut u8 {
            let q = System.realloc(p, l, new);
            if !q.is_null() {
                if new >= l.size() {
                    grew(new - l.size());
                } else {
                    LIVE.fetch_sub(l.size() - new, Relaxed);
                }
            }
            q
        }
    }

    pub fn heap() -> usize {
        LIVE.load(Relaxed)
    }
    pub fn heap_peak() -> usize {
        PEAK.load(Relaxed)
    }
    pub fn reset_peak() {
        PEAK.store(LIVE.load(Relaxed), Relaxed);
    }

    #[derive(Clone, Copy, Debug, Default)]
    pub struct Os {
        pub private: u64,
        pub file: u64,
        pub resident: u64,
        pub peak_resident: u64,
    }

    #[cfg(target_os = "linux")]
    pub fn os() -> Os {
        let s = std::fs::read_to_string("/proc/self/status").unwrap_or_default();
        let kb = |k: &str| {
            s.lines()
                .find_map(|l| l.strip_prefix(k))
                .and_then(|v| v.split_whitespace().next()?.parse::<u64>().ok())
                .unwrap_or(0)
                * 1024
        };
        Os {
            private: kb("RssAnon:"),
            file: kb("RssFile:") + kb("RssShmem:"),
            resident: kb("VmRSS:"),
            peak_resident: kb("VmHWM:"),
        }
    }

    #[cfg(windows)]
    pub fn os() -> Os {
        #[repr(C)]
        #[derive(Default)]
        struct Counters {
            cb: u32,
            page_fault_count: u32,
            peak_working_set: usize,
            working_set: usize,
            quota_peak_paged_pool: usize,
            quota_paged_pool: usize,
            quota_peak_non_paged_pool: usize,
            quota_non_paged_pool: usize,
            pagefile: usize,
            peak_pagefile: usize,
            private: usize,
        }
        #[link(name = "kernel32")]
        extern "system" {
            fn GetCurrentProcess() -> isize;
            fn K32GetProcessMemoryInfo(process: isize, counters: *mut Counters, cb: u32) -> i32;
        }
        let mut c = Counters { cb: std::mem::size_of::<Counters>() as u32, ..Default::default() };
        // SAFETY: pseudo handle and properly sized `Counters` buffer.
        if unsafe { K32GetProcessMemoryInfo(GetCurrentProcess(), &mut c, c.cb) } == 0 {
            return Os::default();
        }
        Os {
            private: c.private as u64,
            file: (c.working_set as u64).saturating_sub(c.private as u64),
            resident: c.working_set as u64,
            peak_resident: c.peak_working_set as u64,
        }
    }

    #[cfg(not(any(target_os = "linux", windows)))]
    pub fn os() -> Os {
        Os::default()
    }

    pub fn mb(b: impl TryInto<u64>) -> f64 {
        b.try_into().unwrap_or(0) as f64 / 1e6
    }
    pub fn line() -> String {
        let o = os();
        format!(
            "heap {:.0} MB (peak {:.0}), private {:.0} MB, file-backed {:.0} MB, resident {:.0} MB (peak {:.0})",
            mb(heap()),
            mb(heap_peak()),
            mb(o.private),
            mb(o.file),
            mb(o.resident),
            mb(o.peak_resident)
        )
    }
    pub fn report() -> bool {
        std::env::var_os("KANTE_MEM").is_some_and(|v| !v.is_empty() && v != "0")
    }
    pub fn step<T>(what: &str, f: impl FnOnce() -> T) -> T {
        if !report() {
            return f();
        }
        let (h0, r) = (heap(), f());
        eprintln!("  mem: {what}: +{:.1} MB heap; {}", (heap() as f64 - h0 as f64) / 1e6, line());
        r
    }

    static SCRATCH: [AtomicIsize; 4] = [const { AtomicIsize::new(0) }; 4];
    static SCRATCH_N: [AtomicIsize; 4] = [const { AtomicIsize::new(0) }; 4];
    pub const SCRATCH_WALK: usize = 0;
    pub const SCRATCH_PLAN: usize = 1;
    pub const SCRATCH_BOUNDS: usize = 2;
    pub const SCRATCH_SEARCH: usize = 3;
    const SCRATCH_NAMES: [&str; 4] = ["walk", "plan", "lower bounds", "search"];

    pub fn scratch(kind: usize, bytes: isize, n: isize) {
        SCRATCH[kind].fetch_add(bytes, Relaxed);
        SCRATCH_N[kind].fetch_add(n, Relaxed);
    }
    pub fn scratch_line() -> String {
        let parts: Vec<String> = (0..4)
            .map(|k| {
                format!(
                    "{} {:.0} MB in {}",
                    SCRATCH_NAMES[k],
                    SCRATCH[k].load(Relaxed) as f64 / 1e6,
                    SCRATCH_N[k].load(Relaxed)
                )
            })
            .collect();
        format!("scratch: {}", parts.join(", "))
    }

    #[derive(Default, Debug)]
    pub struct Kept<const K: usize> {
        bytes: usize,
    }

    impl<const K: usize> Kept<K> {
        pub fn set(&mut self, bytes: usize) {
            if bytes != self.bytes {
                scratch(K, bytes as isize - self.bytes as isize, (bytes > 0) as isize - (self.bytes > 0) as isize);
                self.bytes = bytes;
            }
        }
    }
    impl<const K: usize> Drop for Kept<K> {
        fn drop(&mut self) {
            self.set(0);
        }
    }
}
