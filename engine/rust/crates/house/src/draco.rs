//! The triangles of one compressed mesh of swisstopo's buildings: where its corners are, and which building each is of.
//!
//! A decoder of just what those tiles use of Google's Draco format (the bitstream 2.2: triangle meshes, the "edgebreaker"
//! way of writing them down, whole numbers and quantised positions), after the format's description, Google's own
//! decoder (Apache 2.0) and the iPhone's (`DracoMesh.swift`). Normals are passed over: the buildings are lit by the way
//! their faces look.
//!
//! What it reads comes from the network, so nothing is taken for granted: a damaged mesh is `None`, never a panic, and
//! no loop runs longer than the mesh is large.

#[derive(Default, Debug, PartialEq)]
pub struct Mesh {
    pub points: Vec<[f32; 3]>,
    pub faces: Vec<[u32; 3]>,
    /// The number of the building each face is of; none when the mesh has no numbers.
    pub owners: Vec<u32>,
}

/// The densest tile has 60 000: a damaged number must not ask for the memory of millions.
const MOST_FACES: usize = 1_000_000;
const NONE: u32 = u32::MAX;

/// `position` and `batch`: the numbers the glTF gives the positions and the buildings' numbers.
pub fn decode(data: &[u8], position: u32, batch: Option<u32>) -> Option<Mesh> {
    let mut b = Bytes(data);
    let head: [u8; 11] = b.take(11)?.try_into().ok()?;
    // (version 2.2, a mesh, by edgebreaker, without metadata)
    if &head[..9] != b"DRACO\x02\x02\x01\x01" || head[10] & 0x80 != 0 {
        return None;
    }
    let (corners, seams) = connectivity(&mut b)?;
    attributes(&mut b, &corners, &seams, position, batch)
}

struct Bytes<'a>(&'a [u8]);
impl<'a> Bytes<'a> {
    fn take(&mut self, n: usize) -> Option<&'a [u8]> {
        let (head, rest) = self.0.split_at_checked(n)?;
        self.0 = rest;
        Some(head)
    }
    fn byte(&mut self) -> Option<usize> {
        self.take(1).map(|b| b[0].into())
    }
    fn word(&mut self) -> Option<u32> {
        self.take(4).map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
    }
    /// Seven bits a byte, the lowest first.
    fn varint(&mut self) -> Option<usize> {
        let mut out = 0;
        for shift in (0..35).step_by(7) {
            let v = self.byte()? as u64;
            out |= (v & 0x7f) << shift;
            if v < 0x80 {
                return u32::try_from(out).ok().map(|v| v as usize);
            }
        }
        None
    }
}

/// The lowest bit of each byte first; zeros behind the end.
struct Bits<'a> {
    data: &'a [u8],
    at: usize,
}
impl Bits<'_> {
    fn read(&mut self, n: u32) -> u32 {
        let i = self.at / 8;
        let raw = match self.data.get(i..i + 8) {
            Some(b) => u64::from_le_bytes(b.try_into().unwrap_or_default()),
            None => self.data.iter().skip(i).rev().fold(0, |v, &b| v << 8 | u64::from(b)),
        };
        let v = raw >> (self.at % 8) & ((1 << n) - 1);
        self.at += n as usize;
        v as u32
    }
    fn bytes(&self) -> usize {
        self.at.div_ceil(8).min(self.data.len())
    }
}

/// The end of a stream of rANS: it is read backwards.
fn rans(data: &[u8], base: u32) -> Option<(&[u8], u32)> {
    let kind = usize::from(data.last()? >> 6);
    let (rest, head) = data.split_at_checked(data.len().checked_sub(kind + 1)?)?;
    let v = head.iter().rev().fold(0, |v, &b| v << 8 | u32::from(b)) & ((1_u32 << (8 * kind + 6)) - 1);
    let state = v.checked_add(base).filter(|&s| u64::from(s) < u64::from(base) << 8)?;
    Some((rest, state))
}
fn refill(data: &mut &[u8], state: &mut u32, base: u32) {
    while *state < base {
        let Some((&last, rest)) = data.split_last() else { return };
        (*data, *state) = (rest, *state << 8 | u32::from(last));
    }
}

/// Yes or no, each written in less than a bit.
struct Flags<'a> {
    data: &'a [u8],
    state: u32,
    one: u32,
}
impl<'a> Flags<'a> {
    fn new(b: &mut Bytes<'a>) -> Option<Self> {
        let one = 256 - b.byte()? as u32;
        let n = b.varint()?;
        let (data, state) = rans(b.take(n)?, 4096)?;
        Some(Self { data, state, one })
    }
    fn next(&mut self) -> bool {
        refill(&mut self.data, &mut self.state, 4096);
        let (rest, part) = (self.state & 255, (self.state >> 8) * self.one);
        let yes = rest < self.one;
        self.state = if yes { part + rest } else { self.state - part - self.one };
        yes
    }
}

/// Symbols with a probability each.
struct Symbols<'a> {
    data: &'a [u8],
    state: u32,
    bits: u32,
    /// For each value of the state's low bits: the symbol, how frequent it is (from bit 20) and how far into it (from bit 41).
    table: Vec<u64>,
}
impl<'a> Symbols<'a> {
    /// `length`: the bits of the largest symbol.
    fn new(b: &mut Bytes<'a>, length: u32) -> Option<Self> {
        let bits = (3 * length / 2).clamp(12, 20);
        let whole = 1_usize << bits;
        let n = b.varint().filter(|&n| n <= 1 << 20)?;
        let mut table = Vec::with_capacity(whole);
        let mut i = 0;
        while i < n {
            let v = b.byte()?;
            if v & 3 == 3 {
                i += (v >> 2) + 1;
                continue;
            }
            let mut often = v >> 2;
            for k in 0..v & 3 {
                often |= b.byte()? << (6 + 8 * k);
            }
            if often > whole - table.len() {
                return None;
            }
            table.extend((0..often as u64).map(|k| i as u64 | (often as u64) << 20 | k << 41));
            i += 1;
        }
        if i != n || table.len() != whole {
            return None;
        }
        let size = b.varint()?;
        let (data, state) = rans(b.take(size)?, 4 << bits)?;
        Some(Self { data, state, bits, table })
    }
    fn next(&mut self) -> u32 {
        refill(&mut self.data, &mut self.state, 4 << self.bits);
        let e = self.table[self.state as usize & (self.table.len() - 1)];
        self.state = (self.state >> self.bits) * ((e >> 20) as u32 & 0x1f_ffff) + (e >> 41) as u32;
        e as u32 & 0xf_ffff
    }
}
fn symbols(b: &mut Bytes<'_>, n: usize, parts: usize) -> Option<Vec<u32>> {
    let mut out = Vec::with_capacity(n);
    if n == 0 {
        return Some(out);
    }
    match b.byte()? {
        0 => {
            let mut tags = Symbols::new(b, 5)?;
            let mut bits = Bits { data: b.0, at: 0 };
            while out.len() < n {
                let length = Some(tags.next()).filter(|&l| l <= 32)?;
                out.extend((0..parts).map(|_| bits.read(length)));
            }
            b.take(bits.bytes())?;
        }
        1 => {
            let length = b.byte().filter(|l| (1..=18).contains(l))?;
            let mut s = Symbols::new(b, length as u32)?;
            out.extend((0..n).map(|_| s.next()));
        }
        _ => return None,
    }
    Some(out)
}

fn at(list: &[u32], i: u32) -> u32 {
    list.get(i as usize).copied().unwrap_or(NONE)
}
fn put(list: &mut [u32], i: u32, v: u32) -> Option<()> {
    *list.get_mut(i as usize)? = v;
    Some(())
}
fn next(c: u32) -> u32 {
    match c {
        NONE => NONE,
        c if c % 3 == 2 => c - 2,
        c => c + 1,
    }
}
fn before(c: u32) -> u32 {
    match c {
        NONE => NONE,
        c if c % 3 == 0 => c + 2,
        c => c - 1,
    }
}

/// Which corner lies across which edge, and which point each is at. The corners of a triangle t are 3t, 3t+1 and 3t+2.
struct Corners {
    across: Vec<u32>,
    point: Vec<u32>,
    /// A corner at each point.
    first: Vec<u32>,
}
impl Corners {
    fn new(faces: usize) -> Self {
        Self { across: vec![NONE; faces * 3], point: vec![NONE; faces * 3], first: Vec::new() }
    }
    fn faces(&self) -> usize {
        self.point.len() / 3
    }
    /// The next triangle round the same point, one way and the other.
    fn left(&self, c: u32) -> u32 {
        next(at(&self.across, next(c)))
    }
    fn right(&self, c: u32) -> u32 {
        before(at(&self.across, before(c)))
    }
    fn join(&mut self, a: u32, b: u32) -> Option<()> {
        if at(&self.across, a) != NONE || at(&self.across, b) != NONE || a == b {
            return None;
        }
        put(&mut self.across, a, b)?;
        put(&mut self.across, b, a)
    }
    fn add(&mut self, c: u32, most: usize) -> Option<()> {
        if self.first.len() >= most {
            return None;
        }
        put(&mut self.point, c, self.first.len() as u32)?;
        self.first.push(c);
        Some(())
    }
    /// The corner across the hole beside the point ahead of `a`: where a triangle closes it.
    fn beside(&self, a: u32) -> u32 {
        next(at(&self.first, at(&self.point, next(a))))
    }

    /// The mesh with its points parted where an attribute has edges.
    fn parted(&self, seams: &[u32]) -> Option<Corners> {
        let mut out = Self { across: self.across.clone(), ..Self::new(self.faces()) };
        let mut on = vec![false; self.first.len()];
        for &c in seams {
            for c in [c, at(&self.across, c)] {
                if c != NONE {
                    put(&mut out.across, c, NONE)?;
                    for p in [next(c), before(c)] {
                        *on.get_mut(at(&self.point, p) as usize)? = true;
                    }
                }
            }
        }
        let mut left = self.point.len() * 8;
        for (&c, on) in self.first.iter().zip(on) {
            if c == NONE {
                continue;
            }
            let mut start = c;
            if on {
                while let Some(l) = Some(out.left(start)).filter(|&l| l != NONE) {
                    start = Some(l).filter(|&l| l != c)?;
                    left = left.checked_sub(1)?;
                }
            }
            out.add(start, usize::MAX)?;
            let mut a = self.right(start);
            while a != NONE && a != start {
                if at(&out.across, next(a)) == NONE {
                    out.add(a, usize::MAX)?;
                }
                put(&mut out.point, a, out.first.len() as u32 - 1)?;
                a = self.right(a);
                left = left.checked_sub(1)?;
            }
        }
        Some(out)
    }

    fn order(&self, by_degree: bool) -> Option<Order> {
        let mut o = Order { corner: Vec::new(), value: vec![NONE; self.first.len()] };
        let mut seen = vec![false; self.faces()];
        if by_degree {
            self.by_degree(&mut o, &mut seen)?;
        } else {
            self.by_depth(&mut o, &mut seen)?;
        }
        Some(o)
    }
    fn by_degree(&self, o: &mut Order, seen: &mut [bool]) -> Option<()> {
        let mut degree = vec![0; self.first.len()];
        let mut open: [Vec<u32>; 3] = Default::default();
        for f in 0..seen.len() {
            let start = 3 * f as u32;
            if seen[f] {
                continue;
            }
            open[0].push(start);
            for c in [start + 1, start + 2, start] {
                o.visit(at(&self.point, c), c)?;
            }
            let mut best = 0;
            while let Some(k) = (best..3).find(|&k| !open[k].is_empty()) {
                best = k;
                let mut c = open[k].pop()?;
                if seen[c as usize / 3] {
                    continue;
                }
                loop {
                    seen[c as usize / 3] = true;
                    o.visit(at(&self.point, c), c)?;
                    let mut urgency = |c: u32| {
                        let p = at(&self.point, c);
                        if at(&o.value, p) != NONE {
                            return Some(0);
                        }
                        let d = degree.get_mut(p as usize)?;
                        *d += 1;
                        Some(if *d > 1 { 1 } else { 2 })
                    };
                    let l = Some(at(&self.across, before(c))).filter(|&l| !is_done(seen, l));
                    let r = Some(at(&self.across, next(c))).filter(|&r| !is_done(seen, r));
                    if let Some(l) = l {
                        let u = urgency(l)?;
                        if r.is_none() && u <= best {
                            c = l;
                            continue;
                        }
                        open[u].push(l);
                        best = best.min(u);
                    }
                    if let Some(r) = r {
                        let u = urgency(r)?;
                        if u <= best {
                            c = r;
                            continue;
                        }
                        open[u].push(r);
                    }
                    break;
                }
            }
        }
        Some(())
    }
    fn by_depth(&self, o: &mut Order, seen: &mut [bool]) -> Option<()> {
        let mut open = Vec::new();
        for f in 0..seen.len() {
            let start = 3 * f as u32;
            if seen[f] {
                continue;
            }
            open.push(start);
            for c in [start + 1, start + 2] {
                o.visit(at(&self.point, c), c)?;
            }
            while let Some(mut c) = open.pop() {
                while !is_done(seen, c) {
                    seen[c as usize / 3] = true;
                    let p = at(&self.point, c);
                    let is_new = at(&o.value, p) == NONE;
                    o.visit(p, c)?;
                    let r = at(&self.across, next(c));
                    if is_new && at(&self.across, next(at(&self.first, p))) != NONE {
                        c = Some(r).filter(|&r| r != NONE)?;
                        continue;
                    }
                    let l = at(&self.across, before(c));
                    c = if is_done(seen, r) {
                        l
                    } else {
                        if !is_done(seen, l) {
                            open.push(l);
                        }
                        r
                    };
                }
            }
        }
        Some(())
    }
}
fn is_done(seen: &[bool], c: u32) -> bool {
    seen.get(c as usize / 3).copied().unwrap_or(true)
}

/// The order the values are written in: the corner each belongs to, and the value at each point.
struct Order {
    corner: Vec<u32>,
    value: Vec<u32>,
}
impl Order {
    fn visit(&mut self, p: u32, c: u32) -> Option<()> {
        let v = self.value.get_mut(p as usize)?;
        if *v == NONE {
            *v = self.corner.len() as u32;
            self.corner.push(c);
        }
        Some(())
    }
}

/// Where the walk through the triangles came back to one of its earlier branches.
struct Jump {
    from: usize,
    to: usize,
    right: bool,
}

/// Which triangles touch, and of each attribute with edges of its own the corners across from them.
fn connectivity(b: &mut Bytes<'_>) -> Option<(Corners, Vec<Vec<u32>>)> {
    // (the steps as bits, or as symbols by how many triangles meet at the point ahead)
    let by_meeting = match b.byte()? {
        0 => false,
        2 => true,
        _ => return None,
    };
    let [written, faces] = [b.varint()?, b.varint()?];
    let attributes = b.byte()?;
    let [steps, splits] = [b.varint()?, b.varint()?];
    let most = written + splits;
    if faces == 0
        || faces > MOST_FACES.min(b.0.len() * 64)
        || written > faces * 3
        || steps > faces
        || faces > steps + steps / 3
        || splits > steps
        || attributes > 8
    {
        return None;
    }
    let count = b.varint().filter(|&n| n <= faces)?;
    let mut jumps = Vec::with_capacity(count);
    let mut last = 0;
    for _ in 0..count {
        last += b.varint()?;
        jumps.push(Jump { from: last, to: last.checked_sub(b.varint()?)?, right: false });
    }
    let mut bits = Bits { data: b.0, at: 0 };
    for j in &mut jumps {
        j.right = bits.read(1) == 1;
    }
    b.take(bits.bytes())?;

    let mut plain = Bits { data: &[], at: 0 };
    if !by_meeting {
        let size = b.varint()?;
        plain.data = b.take(size)?;
    }
    let mut starts = Flags::new(b)?;
    let mut edges = (0..attributes).map(|_| Flags::new(b)).collect::<Option<Vec<_>>>()?;
    let mut known: [Vec<u32>; 6] = Default::default();
    if by_meeting {
        for list in &mut known {
            let n = b.varint().filter(|&n| n <= faces)?;
            *list = symbols(b, n, 1)?;
        }
    }

    let mut m = Corners::new(faces);
    let mut meeting = vec![0_u32; if by_meeting { most } else { 0 }];
    let mut context = None;
    let mut open: Vec<u32> = Vec::new();
    let mut waiting = vec![NONE; if count > 0 { steps } else { 0 }];
    let mut walked = faces * 24;
    const CLOSE: u32 = 0;
    const SPLIT: u32 = 1;
    const LEFT: u32 = 3;
    const RIGHT: u32 = 5;
    const START: u32 = 7;
    for id in 0..steps {
        let step = if by_meeting {
            match context {
                Some(k) => *[CLOSE, SPLIT, LEFT, RIGHT, START].get(known.get_mut::<usize>(k)?.pop()? as usize)?,
                None => START,
            }
        } else if plain.read(1) == 0 {
            CLOSE
        } else {
            1 | plain.read(2) << 1
        };
        let c = 3 * id as u32;
        match step {
            CLOSE => {
                let a = open.pop()?;
                let (x, y) = (at(&m.point, next(a)), m.beside(a));
                let (pa, pb) = (at(&m.point, before(a)), at(&m.point, next(y)));
                if x == pa || x == pb {
                    return None;
                }
                m.join(a, c + 1)?;
                m.join(y, c + 2)?;
                for (k, p) in [x, pb, pa].into_iter().enumerate() {
                    put(&mut m.point, c + k as u32, p)?;
                }
                put(&mut m.first, pa, c + 2)?;
            }
            LEFT | RIGHT => {
                let a = open.pop()?;
                let [tip, l, r] = if step == RIGHT { [c + 2, c + 1, c] } else { [c + 1, c, c + 2] };
                m.join(tip, a)?;
                m.add(tip, most)?;
                let p = at(&m.point, before(a));
                put(&mut m.point, r, p)?;
                put(&mut m.first, p, r)?;
                let p = at(&m.point, next(a));
                put(&mut m.point, l, p)?;
            }
            SPLIT => {
                let y = open.pop()?;
                open.extend(Some(at(&waiting, id as u32)).filter(|&w| w != NONE));
                let a = open.pop()?;
                m.join(a, c + 2)?;
                m.join(y, c + 1)?;
                let (p, q) = (at(&m.point, before(a)), at(&m.point, before(y)));
                let ahead = at(&m.point, next(a));
                for (k, p) in [p, ahead, q].into_iter().enumerate() {
                    put(&mut m.point, c + k as u32, p)?;
                }
                put(&mut m.first, q, c + 2)?;
                // (two points were one all along)
                let start = next(y);
                let old = at(&m.point, start);
                if by_meeting {
                    let more = at(&meeting, old);
                    *meeting.get_mut(p as usize)? += more;
                }
                let first = *m.first.get(old as usize)?;
                put(&mut m.first, p, first)?;
                let mut n = start;
                while n != NONE {
                    put(&mut m.point, n, p)?;
                    n = m.left(n);
                    walked = walked.checked_sub(1).filter(|_| n != start)?;
                }
                put(&mut m.first, old, NONE)?;
            }
            _ => {
                for c in c..c + 3 {
                    m.add(c, most)?;
                }
            }
        }
        open.push(c);
        if by_meeting {
            let around = [c, next(c), before(c)].map(|c| at(&m.point, c));
            let more = match step {
                CLOSE | SPLIT => [0, 1, 1],
                RIGHT => [1, 1, 2],
                LEFT => [1, 2, 1],
                _ => [2, 2, 2],
            };
            for (p, n) in around.into_iter().zip(more) {
                *meeting.get_mut(p as usize)? += n;
            }
            context = Some(at(&meeting, around[1]).clamp(2, 7) as usize - 2);
        }
        if !matches!(step, CLOSE | SPLIT) {
            let mine = steps - id - 1;
            while let Some(j) = jumps.pop_if(|j| j.from >= mine) {
                if j.from != mine {
                    return None;
                }
                // (one that would come before now waits for nothing)
                if let Some(w) = (steps - 1).checked_sub(j.to).and_then(|to| waiting.get_mut(to)) {
                    *w = if j.right { next(c) } else { before(c) };
                }
            }
        }
    }
    // What is still open closes on itself with one more triangle, or stays an edge.
    let mut made = steps;
    while let Some(a) = open.pop() {
        if !starts.next() {
            continue;
        }
        let c = 3 * made as u32;
        made += 1;
        let y = m.beside(a);
        let z = m.beside(y);
        let points = [at(&m.point, next(y)), at(&m.point, next(z)), at(&m.point, next(a))];
        if points.contains(&NONE) || points[1] != at(&m.point, before(a)) {
            return None;
        }
        for (k, (side, p)) in [a, y, z].into_iter().zip(points).enumerate() {
            m.join(c + k as u32, side)?;
            put(&mut m.point, c + k as u32, p)?;
        }
    }
    if made != faces || m.point.contains(&NONE) {
        return None;
    }
    let mut seams = vec![Vec::new(); attributes];
    for (c, &o) in m.across.iter().enumerate() {
        if o == NONE || o as usize / 3 >= c / 3 {
            for (list, edge) in seams.iter_mut().zip(&mut edges) {
                if o == NONE || edge.next() {
                    list.push(c as u32);
                }
            }
        }
    }
    Some((m, seams))
}

struct Attribute {
    kind: usize,
    parts: usize,
    id: usize,
    coding: usize,
}
struct Plan {
    seams: Option<usize>,
    by_degree: bool,
    list: Vec<Attribute>,
}

fn attributes(
    b: &mut Bytes<'_>,
    mesh: &Corners,
    seams: &[Vec<u32>],
    position: u32,
    batch: Option<u32>,
) -> Option<Mesh> {
    let mut plans = Vec::new();
    for _ in 0..b.byte()? {
        let (s, corner, by_degree) = (b.byte()?, b.byte()? == 1, b.byte()? == 1);
        plans.push(Plan { seams: corner.then_some(s), by_degree, list: Vec::new() });
    }
    for plan in &mut plans {
        for _ in 0..b.varint().filter(|n| (1..=16).contains(n))? {
            let (_, kind, parts, _) = (b.byte()?, b.byte()?, b.byte()?, b.byte()?);
            let parts = Some(parts).filter(|n| (1..=4).contains(n))?;
            plan.list.push(Attribute { kind, parts, id: b.varint()?, coding: 0 });
        }
        for a in &mut plan.list {
            a.coding = b.byte()?;
        }
    }
    let mut out = Mesh::default();
    for plan in &plans {
        let own;
        let m = match plan.seams {
            Some(s) => {
                own = mesh.parted(seams.get(s)?)?;
                &own
            }
            None => mesh,
        };
        let is_batch = |a: &Attribute| batch.is_some_and(|id| id as usize == a.id);
        let is_wanted = |a: &Attribute| a.id == position as usize || is_batch(a);
        // (of values nobody asks for only how many there are is needed)
        let order = if plan.list.iter().any(is_wanted) { Some(m.order(plan.by_degree)?) } else { None };
        let count = order.as_ref().map_or_else(|| m.first.iter().filter(|&&c| c != NONE).count(), |o| o.corner.len());
        let values = plan
            .list
            .iter()
            .map(|a| numbers(b, a, count, m, order.as_ref().filter(|_| is_wanted(a))))
            .collect::<Option<Vec<_>>>()?;
        for (a, v) in plan.list.iter().zip(values) {
            let (mut low, mut scale) = ([0_f32; 4], 1.);
            match a.coding {
                2 => {
                    for low in &mut low[..a.parts] {
                        *low = f32::from_bits(b.word()?);
                    }
                    let range = f32::from_bits(b.word()?);
                    let bits = b.byte().filter(|n| (1..=30).contains(n))?;
                    if !range.is_finite() || low.iter().any(|v| !v.is_finite()) {
                        return None;
                    }
                    scale = range / ((1_u32 << bits) - 1) as f32;
                }
                3 => {
                    b.byte()?;
                }
                _ => {}
            }
            let Some(o) = order.as_ref().filter(|_| is_wanted(a)) else { continue };
            let value = |c: usize| o.value.get(at(&m.point, c as u32) as usize).copied().filter(|&v| v != NONE);
            if is_batch(a) {
                let of = |c: usize| {
                    let v = *v.get(value(c)? as usize * a.parts)?;
                    let v = if a.coding == 2 { (low[0] + v as f32 * scale).round() as i32 } else { v };
                    u32::try_from(v).ok()
                };
                out.owners = (0..mesh.faces()).map(|f| of(3 * f)).collect::<Option<_>>()?;
            } else {
                if a.parts != 3 {
                    return None;
                }
                let whole = |p: &[i32; 3]| std::array::from_fn(|k| low[k] + p[k] as f32 * scale);
                out.points = v.as_chunks::<3>().0.iter().map(whole).collect();
                let face = |f: usize| Some([value(3 * f)?, value(3 * f + 1)?, value(3 * f + 2)?]);
                out.faces = (0..mesh.faces()).map(face).collect::<Option<_>>()?;
            }
        }
        // (what comes after the last one that is needed is not read)
        if !out.points.is_empty() && (batch.is_none() || !out.owners.is_empty()) {
            return Some(out);
        }
    }
    None
}

/// The whole numbers written for an attribute; nobody reads those of one without an order.
fn numbers(b: &mut Bytes<'_>, a: &Attribute, count: usize, m: &Corners, o: Option<&Order>) -> Option<Vec<i32>> {
    if a.coding == 0 {
        return plain(b, a.kind, count * a.parts);
    }
    let parts = match a.coding {
        1 | 2 => a.parts,
        3 => 2,
        _ => return None,
    };
    let total = count * parts;
    let method = b.byte()? as u8 as i8;
    let wraps = method == -2 || b.byte()? == 1;
    let raw = if b.byte()? > 0 {
        symbols(b, total, parts)?
    } else {
        let size = b.byte().filter(|n| (1..=4).contains(n))?;
        let whole = |v: &[u8]| v.iter().rev().fold(0, |v, &b| v << 8 | u32::from(b));
        b.take(total * size)?.chunks_exact(size).map(whole).collect()
    };
    let mut v: Vec<i32> = raw.into_iter().map(|s| (s >> 1) as i32 ^ -((s & 1) as i32)).collect();
    if method == -2 {
        return Some(v);
    }
    let Some(o) = o else {
        b.take(8)?;
        match method {
            0 | 1 => {}
            6 => {
                Flags::new(b)?;
            }
            _ => return None,
        }
        return Some(v);
    };
    let mut creases: [std::vec::IntoIter<bool>; 4] = Default::default();
    if method == 4 {
        for list in &mut creases {
            let n = b.varint().filter(|&n| n <= m.point.len())?;
            if n > 0 {
                let mut f = Flags::new(b)?;
                *list = (0..n).map(|_| f.next()).collect::<Vec<_>>().into_iter();
            }
        }
    }
    let (low, high) = (b.word()? as i32, b.word()? as i32);
    let span = high.checked_sub(low).filter(|&s| s >= 0 && wraps)?.checked_add(1)?;
    let settle = |v: &mut [i32], i: usize, guess: [i32; 4]| {
        for (v, g) in v[i * parts..][..parts].iter_mut().zip(guess) {
            let x = g.clamp(low, high).wrapping_add(*v);
            *v = match x {
                x if x > high => x.wrapping_sub(span),
                x if x < low => x.wrapping_add(span),
                x => x,
            };
        }
    };
    let get =
        |v: &[i32], i: usize| -> [i32; 4] { std::array::from_fn(|k| if k < parts { v[i * parts + k] } else { 0 }) };
    let value = |c: u32| at(&o.value, at(&m.point, c)) as usize;
    // Where the fourth corner would lie if the triangle across the edge went on as a parallelogram.
    let beyond = |v: &[i32], c: u32, i: usize| {
        let x = at(&m.across, c);
        let [far, a, b] = [x, next(x), before(x)].map(value);
        let is_known = x != NONE && far < i && a < i && b < i;
        is_known.then(|| {
            let [far, a, b] = [far, a, b].map(|i| get(v, i));
            std::array::from_fn::<i32, 4, _>(|k| a[k].wrapping_add(b[k]).wrapping_sub(far[k]))
        })
    };
    let mut walked = m.point.len() * 8;
    for i in 0..count {
        let start = o.corner[i];
        let mut guess = None;
        match method {
            _ if i == 0 => guess = Some([0; 4]),
            0 => {}
            1 => guess = beyond(&v, start, i),
            4 => {
                // (up to four of them round the point, but not over a crease)
                let mut found = Vec::with_capacity(4);
                let (mut c, mut leftward) = (start, true);
                while c != NONE {
                    found.extend(beyond(&v, c, i));
                    if found.len() == 4 {
                        break;
                    }
                    c = if leftward { m.left(c) } else { m.right(c) };
                    if c == NONE && leftward {
                        leftward = false;
                        c = m.right(start);
                    }
                    if c == start {
                        break;
                    }
                    walked = walked.checked_sub(1)?;
                }
                let (mut sum, mut n) = ([0_i32; 4], 0);
                if let Some(creases) = found.len().checked_sub(1).map(|k| &mut creases[k]) {
                    for g in &found {
                        if !creases.next()? {
                            n += 1;
                            sum = std::array::from_fn(|k| sum[k].wrapping_add(g[k]));
                        }
                    }
                }
                guess = (n > 0).then(|| sum.map(|s| s / n));
            }
            _ => return None,
        }
        let guess = guess.unwrap_or_else(|| get(&v, i - 1));
        settle(&mut v, i, guess);
    }
    Some(v)
}

/// Values written as they are.
fn plain(b: &mut Bytes<'_>, kind: usize, n: usize) -> Option<Vec<i32>> {
    let size = match kind {
        1 | 2 => 1,
        3 | 4 => 2,
        5 | 6 | 9 => 4,
        _ => return None,
    };
    let whole = |v: &[u8]| v.iter().rev().fold(0, |v, &b| v << 8 | u32::from(b));
    let read = |v: u32| if kind == 9 { f32::from_bits(v).round() as i32 } else { v as i32 };
    Some(b.take(n * size)?.chunks_exact(size).map(|v| read(whole(v))).collect())
}
