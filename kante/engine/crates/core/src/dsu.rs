//! Union–find over `0..n`.

/// Disjoint sets of `0..n` (union by keeping the smaller root, path halving). A root names its set: two elements
/// are in the same set when their roots are equal.
#[derive(Clone, Debug)]
pub struct Dsu {
    parent: Vec<u32>,
}

impl Dsu {
    /// `n` sets of one element each.
    pub fn new(n: usize) -> Self {
        assert!(n <= u32::MAX as usize, "Dsu holds at most u32::MAX elements");
        Dsu { parent: (0..n as u32).collect() }
    }
    pub fn len(&self) -> usize {
        self.parent.len()
    }
    pub fn is_empty(&self) -> bool {
        self.parent.is_empty()
    }
    /// The root of x's set (the smallest element ever joined into it).
    #[inline]
    pub fn find(&mut self, mut x: u32) -> u32 {
        while self.parent[x as usize] != x {
            let up = self.parent[self.parent[x as usize] as usize];
            self.parent[x as usize] = up;
            x = up;
        }
        x
    }
    /// Joins the sets of a and b; false when they were one already.
    #[inline]
    pub fn union(&mut self, a: u32, b: u32) -> bool {
        let (ra, rb) = (self.find(a), self.find(b));
        if ra == rb {
            return false;
        }
        let (lo, hi) = if ra < rb { (ra, rb) } else { (rb, ra) };
        self.parent[hi as usize] = lo;
        true
    }
    /// Every element's root.
    pub fn roots(&mut self) -> Vec<u32> {
        (0..self.parent.len() as u32).map(|x| self.find(x)).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sets() {
        let mut d = Dsu::new(6);
        assert!(d.union(4, 2) && d.union(2, 5) && !d.union(5, 4));
        assert!(d.union(3, 1));
        assert_eq!(d.roots(), [0, 1, 2, 1, 2, 2]);
        assert_eq!(d.len(), 6);
    }
}
