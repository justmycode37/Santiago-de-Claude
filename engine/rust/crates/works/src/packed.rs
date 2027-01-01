//! What a job has made, on its way from one thread to another or from the browser's worker to its page: triangles as they are, and
//! what is said of them.
use bytemuck::Pod;
use serde::{de::DeserializeOwned, Serialize};

pub fn pack<V: Pod>(it: &impl Serialize, vertices: &[V], indices: &[u32]) -> Vec<u8> {
    let head = bincode::serialize(it).unwrap_or_default();
    let mut out: Vec<u8> = [head.len(), vertices.len()].iter().flat_map(|n| (*n as u32).to_le_bytes()).collect();
    out.extend(head);
    out.extend_from_slice(bytemuck::cast_slice(vertices));
    out.extend_from_slice(bytemuck::cast_slice(indices));
    out
}
pub fn unpack<T: DeserializeOwned, V: Pod>(file: &[u8]) -> Option<(T, Vec<V>, Vec<u32>)> {
    let word = |at: usize| Some(u32::from_le_bytes(file.get(at..at + 4)?.try_into().ok()?) as usize);
    let (head, rest) = file.get(8..)?.split_at_checked(word(0)?)?;
    let (corners, indices) = rest.split_at_checked(word(4)?.checked_mul(size_of::<V>())?)?;
    // (copied: bytes from elsewhere need not lie on a whole number)
    let mut vertices = vec![V::zeroed(); word(4)?];
    bytemuck::cast_slice_mut(&mut vertices).copy_from_slice(corners);
    let indices = indices.as_chunks::<4>().0.iter().map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]])).collect();
    Some((bincode::deserialize(head).ok()?, vertices, indices))
}
