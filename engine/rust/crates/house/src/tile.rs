//! One file of swisstopo's buildings (b3dm: a glTF with its meshes packed by Draco, and a table of what each building is).
use crate::draco;
use crate::geo::{Frame, Point};
use serde::Deserialize;
use serde_json::Value;

#[derive(Default)]
pub struct Tile {
    /// Metres east, north and up of the place it was read for.
    pub points: Vec<Point>,
    pub faces: Vec<[usize; 3]>,
    /// Which building each face is of: a row of the table.
    pub owners: Vec<usize>,
    pub table: Table,
}

/// What is known of each building.
#[derive(Default, Deserialize)]
pub struct Table {
    #[serde(default, rename = "GELAENDEPUNKT")]
    ground: Vec<Value>,
    #[serde(default, rename = "DACH_MAX")]
    top: Vec<Value>,
    #[serde(default, rename = "OBJEKTART")]
    kind: Vec<Value>,
    #[serde(default, rename = "gml:id")]
    id: Vec<Value>,
}
fn metres(list: &[Value], i: usize) -> Option<f64> {
    let v = list.get(i)?;
    v.as_f64().or_else(|| v.as_str()?.parse().ok()).filter(|v| v.is_finite() && *v > 0.)
}
impl Table {
    /// The lowest point of the ground at its walls, above the sea.
    pub fn ground(&self, i: usize) -> Option<f64> {
        metres(&self.ground, i)
    }
    pub fn top(&self, i: usize) -> Option<f64> {
        metres(&self.top, i)
    }
    pub fn kind(&self, i: usize) -> u32 {
        kind(self.kind.get(i).and_then(Value::as_str))
    }
    pub fn key(&self, i: usize) -> u64 {
        self.id.get(i).and_then(Value::as_str).map_or(0, key)
    }
}
/// The high 48 bits of swisstopo's identifier, by which stations and landmarks name the buildings that are theirs.
pub fn key(id: &str) -> u64 {
    let id = id.strip_prefix("ID_").unwrap_or(id);
    let id = id.strip_prefix('{').unwrap_or(id).as_bytes();
    if id.len() < 13 || id[8] != b'-' {
        return 0;
    }
    let mut result = 0;
    for &b in id[..8].iter().chain(&id[9..13]) {
        let Some(v) = (b as char).to_digit(16) else { return 0 };
        result = result * 16 + u64::from(v);
    }
    result
}
/// 1: open below its roof, 2: a bridge between houses, 0: any other.
pub fn kind(value: Option<&str>) -> u32 {
    match value {
        Some("Offenes Gebaeude" | "Flugdach") => 1,
        Some("Verbindungsbrücke" | "Verbindungsbruecke" | "Bruecke gedeckt" | "Brücke gedeckt") => 2,
        _ => 0,
    }
}

type Matrix = [f64; 16];
const SAME: Matrix = [1., 0., 0., 0., 0., 1., 0., 0., 0., 0., 1., 0., 0., 0., 0., 1.];
fn mul(a: &Matrix, b: &Matrix) -> Matrix {
    std::array::from_fn(|k| (0..4).map(|i| a[4 * i + k % 4] * b[k / 4 * 4 + i]).sum())
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Gltf {
    nodes: Vec<Node>,
    meshes: Vec<Meshes>,
    buffer_views: Vec<View>,
    scenes: Vec<Scene>,
    scene: usize,
}
#[derive(Default, Deserialize)]
#[serde(default)]
struct Node {
    mesh: Option<usize>,
    children: Vec<usize>,
    matrix: Option<Matrix>,
    translation: [f64; 3],
    rotation: Option<[f64; 4]>,
    scale: Option<[f64; 3]>,
}
#[derive(Deserialize)]
struct Meshes {
    primitives: Vec<Primitive>,
}
#[derive(Default, Deserialize)]
#[serde(default)]
struct Primitive {
    mode: Option<u32>,
    extensions: Extensions,
}
#[derive(Default, Deserialize)]
#[serde(default)]
struct Extensions {
    #[serde(rename = "KHR_draco_mesh_compression")]
    draco: Option<Packed>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Packed {
    buffer_view: usize,
    attributes: Attributes,
}
#[derive(Deserialize)]
struct Attributes {
    #[serde(rename = "POSITION")]
    position: Option<u32>,
    #[serde(rename = "_BATCHID")]
    batch: Option<u32>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct View {
    #[serde(default)]
    byte_offset: usize,
    byte_length: usize,
}
#[derive(Deserialize)]
struct Scene {
    #[serde(default)]
    nodes: Vec<usize>,
}
impl Node {
    fn matrix(&self) -> Matrix {
        if let Some(m) = self.matrix {
            return m;
        }
        let [x, y, z, w] = self.rotation.unwrap_or([0., 0., 0., 1.]);
        let [a, b, c] = self.scale.unwrap_or([1.; 3]);
        let [u, v, t] = self.translation;
        [
            (1. - 2. * (y * y + z * z)) * a,
            2. * (x * y + z * w) * a,
            2. * (x * z - y * w) * a,
            0.,
            2. * (x * y - z * w) * b,
            (1. - 2. * (x * x + z * z)) * b,
            2. * (y * z + x * w) * b,
            0.,
            2. * (x * z + y * w) * c,
            2. * (y * z - x * w) * c,
            (1. - 2. * (x * x + y * y)) * c,
            0.,
            u,
            v,
            t,
            1.,
        ]
    }
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Features {
    #[serde(rename = "RTC_CENTER")]
    centre: Point,
}

fn word(data: &[u8], at: usize) -> Option<usize> {
    Some(u32::from_le_bytes(data.get(at..at + 4)?.try_into().ok()?) as usize)
}
fn json<T: Default + serde::de::DeserializeOwned>(data: &[u8]) -> Option<T> {
    let end = data.iter().rposition(|&b| b != 0 && b != b' ').map_or(0, |i| i + 1);
    if end == 0 {
        return Some(T::default());
    }
    serde_json::from_slice(&data[..end]).ok()
}

/// What a file has in it, unpacked.
pub struct File {
    /// Where on earth its meshes are measured from.
    centre: Point,
    table: Table,
    pub meshes: Vec<draco::Mesh>,
    /// Where each mesh stands.
    places: Vec<Matrix>,
}
impl File {
    /// Nothing if it is damaged.
    pub fn read(data: &[u8]) -> Option<Self> {
        if data.get(..4)? != b"b3dm" {
            return None;
        }
        let mut at = 28_usize;
        let mut parts = [&data[..0]; 4];
        for (k, part) in parts.iter_mut().enumerate() {
            let size = word(data, 12 + 4 * k)?;
            *part = data.get(at..at.checked_add(size)?)?;
            at += size;
        }
        let glb = data.get(at..)?;
        if glb.get(..4)? != b"glTF" {
            return None;
        }
        let size = word(glb, 12)?;
        let gltf: Gltf = json(glb.get(20..)?.get(..size)?)?;
        let bin = glb.get(20 + size..)?;
        let bin = bin.get(8..)?.get(..word(bin, 0)?)?;

        let centre = json::<Features>(parts[0])?.centre;
        let mut file = Self { centre, table: json(parts[2])?, meshes: Vec::new(), places: Vec::new() };
        let roots = match gltf.scenes.get(gltf.scene) {
            Some(s) => s.nodes.clone(),
            None => (0..gltf.nodes.len()).filter(|n| !gltf.nodes.iter().any(|m| m.children.contains(n))).collect(),
        };
        let mut open: Vec<_> = roots.into_iter().map(|n| (n, SAME, 0)).collect();
        while let Some((node, above, deep)) = open.pop() {
            let node = gltf.nodes.get(node).filter(|_| deep < 16)?;
            let m = mul(&above, &node.matrix());
            open.extend(node.children.iter().map(|&n| (n, m, deep + 1)));
            for p in node.mesh.and_then(|i| gltf.meshes.get(i)).iter().flat_map(|m| &m.primitives) {
                let Some(draco) = p.extensions.draco.as_ref().filter(|_| p.mode.unwrap_or(4) == 4) else { continue };
                let Some(position) = draco.attributes.position else { continue };
                let view = gltf.buffer_views.get(draco.buffer_view)?;
                let packed = bin.get(view.byte_offset..)?.get(..view.byte_length)?;
                file.meshes.push(draco::decode(packed, position, draco.attributes.batch)?);
                file.places.push(m);
            }
        }
        Some(file)
    }
    /// The longitude and latitude in the middle of what it has, degrees.
    pub fn middle(&self) -> [f64; 2] {
        crate::geo::angles(self.centre).map(f64::to_degrees)
    }
    /// The buildings, in metres from a longitude and latitude.
    pub fn at(self, origin: [f64; 2]) -> Option<Tile> {
        let frame = Frame::new(origin);
        let [x, y, z] = self.centre;
        let mut tile = Tile { table: self.table, ..Tile::default() };
        for (mesh, m) in self.meshes.iter().zip(&self.places) {
            let base = tile.points.len();
            for p in &mesh.points {
                let p = p.map(f64::from);
                let row = |i: usize| m[i] * p[0] + m[i + 4] * p[1] + m[i + 8] * p[2] + m[i + 12];
                // (glTF has y up, the earth z)
                let p = frame.local([x + row(0), y - row(2), z + row(1)]);
                tile.points.push(Some(p).filter(|p| p.iter().all(|v| v.abs() < 100_000.))?);
            }
            tile.faces.extend(mesh.faces.iter().map(|f| f.map(|i| base + i as usize)));
            for f in 0..mesh.faces.len() {
                let owner = mesh.owners.get(f).copied().unwrap_or(0) as usize;
                tile.owners.push(Some(owner).filter(|&o| o < 65536)?);
            }
        }
        Some(tile)
    }
}

#[test]
fn identifiers_are_read_with_and_without_their_dress() {
    for id in
        ["ID_213EE396-847F-4AFA-A409-111BA7555F59", "213ee396-847f-4afa", "ID_{213EE396-847F-4AFA-A409-111BA7555F59}"]
    {
        assert_eq!(key(id), 0x213e_e396_847f);
    }
    assert_eq!(["", "ID_xyz", "213ee396_847f"].map(key), [0; 3]);
}
