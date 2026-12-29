//! Binary cache storage (`flat`, `io`) and memory accounting (`mem`).

/// Mmap-backed flat arrays (`Arr`, `Strs`, `Text`) read in place from cache files.
pub mod flat {
    use serde::de::{Deserialize, Deserializer};
    use serde::ser::{Serialize, Serializer};
    use std::cell::RefCell;
    use std::fmt;
    use std::ops::{Deref, DerefMut};
    use std::sync::Arc;

    /// Plain data with no padding or pointers that can be stored as raw bytes.
    ///
    /// # Safety
    /// Type must be `Copy`, contain no pointers/references or uninitialized padding bytes, and every
    /// deserialized value must have been written from a valid value.
    pub unsafe trait Flat: Copy + Send + Sync + 'static {}

    macro_rules! flat_prim {
        ($($t:ty),*) => { $( unsafe impl Flat for $t {} )* };
    }
    flat_prim!(u8, u16, u32, u64, i8, i16, i32, i64, f32, f64);
    unsafe impl<T: Flat, const N: usize> Flat for [T; N] {}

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
        /// Of a file that only this mapping has, and may write to.
        is_own: bool,
    }

    impl Mapping {
        pub fn open(file: &std::fs::File) -> std::io::Result<Mapping> {
            // SAFETY: cache files are written atomically via temp+rename and mapped read-only.
            Ok(Mapping { map: unsafe { memmap2::Mmap::map(file)? }, is_own: false })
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

    /// Where large arrays that are made anew for a question lie, so that they take none of the program's own memory:
    /// in files that have lost their names already, and are gone with the arrays.
    #[derive(Clone, Debug, Default)]
    pub struct Aside(Option<Arc<std::path::PathBuf>>);

    impl Aside {
        /// Smaller ones are not worth a file.
        const LEAST_BYTES: usize = 64 << 10;

        /// In no folder: everything stays in memory.
        pub fn new(folder: Option<&std::path::Path>) -> Aside {
            // (an open file cannot lose its name everywhere)
            Aside(folder.filter(|_| cfg!(unix)).map(|f| Arc::new(f.to_owned())))
        }
        pub fn is_memory(&self) -> bool {
            self.0.is_none()
        }
        /// (nobody else can open it once it has no name)
        fn file(&self) -> std::io::Result<std::fs::File> {
            use std::sync::atomic::{AtomicU32, Ordering::Relaxed};
            static N: AtomicU32 = AtomicU32::new(0);
            let folder = self.0.as_ref().ok_or(std::io::ErrorKind::NotFound)?;
            let path = folder.join(format!("{}-{}.part", std::process::id(), N.fetch_add(1, Relaxed)));
            let file = std::fs::File::options().read(true).write(true).create_new(true).open(&path)?;
            std::fs::remove_file(&path)?;
            Ok(file)
        }
        /// The same array, in a file if it can be.
        pub fn put<T: Flat>(&self, a: impl Into<Arr<T>>) -> Arr<T> {
            let a = a.into();
            if self.is_memory() || a.heap_bytes() < Self::LEAST_BYTES {
                return a;
            }
            let mut to = self.pour(0);
            to.extend_from_slice(&a);
            to.done()
        }
        /// An array that is written from its first item to its last.
        pub fn pour<T: Flat>(&self, capacity: usize) -> Pour<T> {
            let most = if self.is_memory() { usize::MAX } else { Self::LEAST_BYTES / std::mem::size_of::<T>() };
            let capacity = capacity.min(most);
            Pour { aside: self.clone(), most, here: Vec::with_capacity(capacity), file: None, len: 0 }
        }
        /// An array of `len` times `x`, that is then written in any order.
        pub fn room<T: Flat>(&self, len: usize, x: T) -> Room<T> {
            let bytes = len.saturating_mul(std::mem::size_of::<T>());
            if self.is_memory() || bytes < Self::LEAST_BYTES {
                return Room(RoomIn::Memory(vec![x; len]));
            }
            let make = || -> std::io::Result<RoomIn<T>> {
                let file = self.file()?;
                full(&file, bytes)?;
                // SAFETY: the file has no name and is only this mapping's.
                let map = unsafe { memmap2::MmapMut::map_mut(&file)? };
                if map.len() != bytes {
                    return Err(std::io::ErrorKind::UnexpectedEof.into());
                }
                Ok(RoomIn::File(map, len, std::marker::PhantomData))
            };
            let mut room = Room(make().unwrap_or_else(|_| RoomIn::Memory(Vec::new())));
            match &mut room.0 {
                // (never read before it is written: not every `T` is one of zeros)
                RoomIn::File(map, ..) => {
                    let at = map.as_mut_ptr() as *mut T;
                    // SAFETY: `len` items fit in it, and a mapping begins at a page.
                    (0..len).for_each(|i| unsafe { at.add(i).write(x) });
                }
                RoomIn::Memory(v) => v.resize(len, x),
            }
            room
        }
        /// The same value, its arrays in one file.
        pub fn keep<T: Serialize + serde::de::DeserializeOwned>(&self, value: T) -> T {
            let make = || -> std::io::Result<T> {
                let file = self.file()?;
                let w = std::io::BufWriter::with_capacity(Self::LEAST_BYTES, file.try_clone()?);
                let mut head = Vec::new();
                let (done, mut sink) =
                    with_sink(Sink { w: Box::new(w), pos: 0 }, || bincode::serialize_into(&mut head, &value));
                done.map_err(std::io::Error::other)?;
                sink.w.flush()?;
                if sink.pos == 0 {
                    return Err(std::io::ErrorKind::UnexpectedEof.into());
                }
                with_source(Arc::new(Mapping::open(&file)?), || bincode::deserialize(&head))
                    .map_err(std::io::Error::other)
            };
            if self.is_memory() {
                return value;
            }
            make().unwrap_or(value)
        }
    }
    /// Its whole length on the disk: to write into a mapping for which there is no more room would end the program.
    fn full(mut file: &std::fs::File, bytes: usize) -> std::io::Result<()> {
        use std::io::Write;
        let none = vec![0u8; bytes.min(256 << 10)];
        let mut left = bytes;
        while left > 0 {
            let n = left.min(none.len());
            file.write_all(&none[..n])?;
            left -= n;
        }
        Ok(())
    }

    pub struct Pour<T: Flat> {
        aside: Aside,
        most: usize,
        here: Vec<T>,
        file: Option<std::fs::File>,
        /// Of those in the file.
        len: usize,
    }
    impl<T: Flat> Pour<T> {
        #[inline]
        pub fn len(&self) -> usize {
            self.len + self.here.len()
        }
        #[inline]
        pub fn is_empty(&self) -> bool {
            self.len() == 0
        }
        #[inline]
        pub fn push(&mut self, x: T) {
            self.here.push(x);
            if self.here.len() >= self.most {
                self.spill();
            }
        }
        pub fn extend_from_slice(&mut self, mut xs: &[T]) {
            while !xs.is_empty() {
                let n = xs.len().min(self.most - self.here.len());
                self.here.extend_from_slice(&xs[..n]);
                xs = &xs[n..];
                if self.here.len() >= self.most {
                    self.spill();
                }
            }
        }
        #[cold]
        fn spill(&mut self) {
            use std::io::Write;
            let mut write = || -> std::io::Result<()> {
                if self.file.is_none() {
                    self.file = Some(self.aside.file()?);
                }
                // SAFETY: `T: Flat` has no uninitialized padding bytes.
                let bytes = unsafe {
                    std::slice::from_raw_parts(self.here.as_ptr() as *const u8, std::mem::size_of_val(&self.here[..]))
                };
                self.file.as_mut().unwrap().write_all(bytes)
            };
            if write().is_ok() {
                self.len += self.here.len();
                self.here.clear();
                return;
            }
            // (a full disk: from here on in memory, with what is in the file already)
            let mut all = self.file.take().and_then(|f| Self::read(&f, self.len)).map_or_else(Vec::new, Arr::into_vec);
            assert_eq!(all.len(), self.len, "what was put aside cannot be read");
            all.append(&mut self.here);
            (self.here, self.len, self.most) = (all, 0, usize::MAX);
        }
        /// The first `len` that were written.
        fn read(file: &std::fs::File, len: usize) -> Option<Arr<T>> {
            if len == 0 {
                return Some(Arr::new());
            }
            let map = Arc::new(Mapping::open(file).ok()?);
            if map.bytes().len() < len.checked_mul(std::mem::size_of::<T>())? {
                return None;
            }
            // SAFETY: they were all written from a `T`, are within the mapping, and a mapping begins at a page.
            let ptr = map.bytes().as_ptr() as *const T;
            Some(Arr { r: Repr::Mapped { map, ptr, len } })
        }
        pub fn done(mut self) -> Arr<T> {
            if self.file.is_some() && !self.here.is_empty() {
                self.spill();
            }
            // (`spill` may have taken it all back)
            match &self.file {
                Some(f) => Self::read(f, self.len).expect("what was put aside cannot be read"),
                None => self.here.into(),
            }
        }
    }

    impl<T: Flat> Arr<T> {
        /// To write to it again: in its file, if it came from a `Room` and nobody else has it.
        pub fn into_room(self) -> Room<T> {
            let (map, len) = match self.r {
                Repr::Owned(v) => return Room(RoomIn::Memory(v)),
                Repr::Mapped { ref map, .. } if !map.is_own => return Room(RoomIn::Memory(self.into_vec())),
                Repr::Mapped { map, ptr, len } => match Arc::try_unwrap(map) {
                    Ok(m) => (m.map, len),
                    Err(map) => return Room(RoomIn::Memory(Arr { r: Repr::Mapped { map, ptr, len } }.into_vec())),
                },
            };
            Room(RoomIn::File(map.make_mut().expect("a mapping of its own"), len, std::marker::PhantomData))
        }
    }

    pub struct Room<T: Flat>(RoomIn<T>);
    enum RoomIn<T> {
        Memory(Vec<T>),
        File(memmap2::MmapMut, usize, std::marker::PhantomData<T>),
    }
    impl<T: Flat> Room<T> {
        pub fn done(self) -> Arr<T> {
            match self.0 {
                RoomIn::Memory(v) => v.into(),
                RoomIn::File(map, len, _) => {
                    let map = map.make_read_only().expect("a mapping of its own");
                    let map = Arc::new(Mapping { map, is_own: true });
                    let ptr = map.bytes().as_ptr() as *const T;
                    Arr { r: Repr::Mapped { map, ptr, len } }
                }
            }
        }
    }
    impl<T: Flat> Deref for Room<T> {
        type Target = [T];
        #[inline]
        fn deref(&self) -> &[T] {
            match &self.0 {
                RoomIn::Memory(v) => v,
                // SAFETY: `len` items were written to it when it was made.
                RoomIn::File(map, len, _) => unsafe { std::slice::from_raw_parts(map.as_ptr() as *const T, *len) },
            }
        }
    }
    impl<T: Flat> DerefMut for Room<T> {
        #[inline]
        fn deref_mut(&mut self) -> &mut [T] {
            match &mut self.0 {
                RoomIn::Memory(v) => v,
                // SAFETY: as above.
                RoomIn::File(map, len, _) => unsafe {
                    std::slice::from_raw_parts_mut(map.as_mut_ptr() as *mut T, *len)
                },
            }
        }
    }

    pub(crate) struct Sink {
        pub w: Box<dyn std::io::Write>,
        pub pos: u64,
    }

    thread_local! {
        static SINK: RefCell<Option<Sink>> = const { RefCell::new(None) };
        static SOURCE: RefCell<Option<Arc<Mapping>>> = const { RefCell::new(None) };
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
                    // SAFETY: `T: Flat` has no uninitialized padding bytes.
                    let bytes = unsafe {
                        std::slice::from_raw_parts(self.as_ptr() as *const u8, std::mem::size_of_val(self.as_slice()))
                    };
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
            // SAFETY: bounds checked above; `off` is 64-byte aligned >= align_of::<T>().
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
            Some(std::str::from_utf8(&self.bytes[a as usize..b as usize]).unwrap_or(""))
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
    mod aside_tests {
        use super::*;

        #[test]
        fn what_is_put_aside_is_the_same_and_leaves_no_file() {
            let dir = std::env::temp_dir().join(format!("kante-aside-{}", std::process::id()));
            std::fs::create_dir_all(&dir).unwrap();
            let all: Vec<[u32; 2]> = (0..70_000).map(|i| [i, i ^ 5]).collect();
            // (the last: a folder that is not there)
            for (folder, in_file) in [(None, false), (Some(dir.clone()), cfg!(unix)), (Some(dir.join("none")), false)] {
                let aside = Aside::new(folder.as_deref());
                let mut pour = aside.pour(3);
                all[..9_000].iter().for_each(|&x| pour.push(x));
                pour.extend_from_slice(&all[9_000..]);
                assert_eq!(pour.len(), all.len());
                let mut room = aside.room(all.len(), [7u32, 7]);
                assert!(room.iter().all(|x| *x == [7, 7]));
                room.copy_from_slice(&all);
                for a in [pour.done(), aside.put(all.clone()), aside.keep(Arr::from(all.clone()))] {
                    assert_eq!((a.is_mapped(), a.as_slice()), (in_file, &all[..]));
                }
                let sealed = room.done();
                assert_eq!((sealed.is_mapped(), sealed.as_slice()), (in_file, &all[..]));
                // With another one who has it, a copy is written to.
                let (other, mut again) = (sealed.clone(), sealed.clone().into_room());
                again[1] = [0, 0];
                assert_eq!((other[1], again.done()[1]), (all[1], [0, 0]));
                drop(other);
                let mut again = sealed.into_room();
                again[69_999] = [1, 2];
                let again = again.done();
                assert_eq!((again.is_mapped(), again[69_999], again[0]), (in_file, [1, 2], all[0]));
                assert!(!aside.put(vec![1u8, 2]).is_mapped());
                assert!(aside.pour::<u32>(9).done().is_empty() && aside.room(0, 0u32).done().is_empty());
            }
            assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0);
            std::fs::remove_dir_all(dir).unwrap();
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
                        with_sink(Sink { w: Box::new(Vec::<u8>::new()), pos: 0 }, || panic!())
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
    use anyhow::{bail, Context, Result};
    use serde::{de::DeserializeOwned, Serialize};
    use std::fs::File;
    use std::io::{BufWriter, Read, Write};
    use std::path::Path;
    use std::sync::Arc;

    const MAGIC: &[u8; 8] = b"KANTE\0\0\x02";
    const END: &[u8; 8] = b"KANTEEND";
    const TRAILER: usize = 32;

    pub fn save<T: Serialize>(path: &Path, schema: &str, value: &T) -> Result<()> {
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let tmp = path.with_extension("tmp");
        {
            let mut w = BufWriter::with_capacity(
                8 << 20,
                File::create(&tmp).with_context(|| format!("create {}", tmp.display()))?,
            );
            let s = schema.as_bytes();
            w.write_all(MAGIC)?;
            w.write_all(&(s.len() as u32).to_le_bytes())?;
            w.write_all(s)?;
            let (pos, mut header) = ((MAGIC.len() + 4 + s.len()) as u64, Vec::new());
            let (r, Sink { mut w, pos }) =
                flat::with_sink(Sink { w: Box::new(w), pos }, || bincode::serialize_into(&mut header, value));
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

    pub fn load<T: DeserializeOwned>(path: &Path, schema: &str) -> Result<T> {
        let file = File::open(path).with_context(|| format!("open {}", path.display()))?;
        let map = Arc::new(Mapping::open(&file).with_context(|| format!("map {}", path.display()))?);
        let (b, head) = (map.bytes(), MAGIC.len() + 4);
        if b.len() < head + TRAILER || &b[..MAGIC.len()] != MAGIC {
            bail!("{}: not a Kante cache file (rebuild the data)", path.display());
        }
        let n = u32::from_le_bytes(b[8..12].try_into().unwrap()) as usize;
        let got = b.get(head..head + n).unwrap_or_default();
        if got != schema.as_bytes() {
            bail!(
                "{}: schema {:?} but expected {:?}; rebuild the data",
                path.display(),
                String::from_utf8_lossy(got),
                schema
            );
        }
        let t = &b[b.len() - TRAILER..];
        let word = |i: usize| u64::from_le_bytes(t[i * 8..i * 8 + 8].try_into().unwrap());
        let (off, len, total) = (word(0), word(1), word(2));
        if &t[24..] != END
            || total != b.len() as u64
            || off.checked_add(len).is_none_or(|e| e + TRAILER as u64 != total)
        {
            bail!("{}: cut short or damaged (rebuild the data)", path.display());
        }
        flat::with_source(map.clone(), || bincode::deserialize(&b[off as usize..(off + len) as usize]))
            .with_context(|| format!("read {}", path.display()))
    }

    pub fn schema_of(path: &Path) -> Option<String> {
        let mut r = File::open(path).ok()?;
        let (mut magic, mut len) = ([0u8; 8], [0u8; 4]);
        r.read_exact(&mut magic).ok()?;
        if &magic != MAGIC {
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

    /// `private`: what iOS counts as an app's memory too.
    #[cfg(target_os = "macos")]
    pub fn os() -> Os {
        extern "C" {
            fn proc_pid_rusage(pid: i32, flavor: i32, out: *mut u64) -> i32;
        }
        const V4: i32 = 4;
        // `rusage_info_v4`: an id of 16 bytes and 35 numbers.
        let mut v = [0u64; 64];
        // SAFETY: the buffer is larger than what this version writes.
        if unsafe { proc_pid_rusage(std::process::id() as i32, V4, v.as_mut_ptr()) } != 0 {
            return Os::default();
        }
        let (resident, private, peak) = (v[2 + 6], v[2 + 7], v[2 + 28]);
        Os { private, file: resident.saturating_sub(private), resident, peak_resident: peak }
    }

    #[cfg(not(any(target_os = "linux", target_os = "macos", windows)))]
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
        pub const fn new() -> Self {
            Kept { bytes: 0 }
        }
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
