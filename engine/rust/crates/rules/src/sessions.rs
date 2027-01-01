//! What is kept here between two questions of an app, by a number the app chose, until it says that it is done with it.
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

pub(super) struct Sessions<T>(Mutex<Option<HashMap<u32, Arc<Mutex<T>>>>>);

impl<T: Default> Sessions<T> {
    pub(super) const fn new() -> Self {
        Self(Mutex::new(None))
    }
    /// The one of this number, a new one where there is none.
    pub(super) fn get(&self, id: u32) -> Arc<Mutex<T>> {
        lock(&self.0).get_or_insert_default().entry(id).or_default().clone()
    }
    pub(super) fn peek(&self, id: u32) -> Option<Arc<Mutex<T>>> {
        lock(&self.0).as_ref()?.get(&id).cloned()
    }
    pub(super) fn end(&self, id: u32) -> Option<Arc<Mutex<T>>> {
        lock(&self.0).as_mut()?.remove(&id)
    }
}

pub(super) fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// A number for something that an app is asked to do. No other question of the process ever has the same.
pub(super) fn ticket() -> u64 {
    static LAST: AtomicU64 = AtomicU64::new(0);
    LAST.fetch_add(1, Ordering::Relaxed) + 1
}
