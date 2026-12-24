///|
/// Disjoint Set Union (Union-Find) with path compression and union by rank.
/// Used to merge LSH / SimHash duplicate candidate pairs into connected clusters.
pub struct UnionFind {
  parent : FixedArray[Int32]
  rank : FixedArray[Int32]
  size : Int32
}

///|
/// Create a Union-Find structure with `n` singleton elements `0..<n`.
pub fn UnionFind::new(n : Int32) -> UnionFind {
  let len = if n < 0 { 0 } else { n }
  let parent = FixedArray::make(len, 0)
  for i in 0..<len {
    parent[i] = i
  }
  { parent, rank: FixedArray::make(len, 0), size: len, }
}

///|
/// Find the canonical root of element `x` with path compression.
pub fn UnionFind::find(self : UnionFind, x : Int32) -> Int32 {
  let mut root = x
  while self.parent[root] != root {
    root = self.parent[root]
  }
  let mut cur = x
  while self.parent[cur] != root {
    let next = self.parent[cur]
    self.parent[cur] = root
    cur = next
  }
  root
}

///|
/// Merge the sets containing `a` and `b`. Returns `true` if they were previously separate.
pub fn UnionFind::union(self : UnionFind, a : Int32, b : Int32) -> Bool {
  let ra = self.find(a)
  let rb = self.find(b)
  if ra == rb {
    return false
  }
  if self.rank[ra] < self.rank[rb] {
    self.parent[ra] = rb
  } else if self.rank[ra] > self.rank[rb] {
    self.parent[rb] = ra
  } else {
    self.parent[rb] = ra
    self.rank[ra] = self.rank[ra] + 1
  }
  true
}

///|
/// Check whether `a` and `b` belong to the same connected component.
pub fn UnionFind::connected(self : UnionFind, a : Int32, b : Int32) -> Bool {
  self.find(a) == self.find(b)
}

///|
/// Return all connected components with at least `min_size` members.
/// Members inside each cluster are in ascending ID order.
pub fn UnionFind::clusters(
  self : UnionFind,
  min_size~ : Int32 = 2,
) -> Array[Array[Int32]] {
  let groups : @hashmap.HashMap[Int32, Array[Int32]] = @hashmap.HashMap([])
  let root_order : Array[Int32] = []
  for i in 0..<self.size {
    let r = self.find(i)
    match groups.get(r) {
      Some(arr) => arr.push(i)
      None => {
        let arr : Array[Int32] = [i]
        groups.set(r, arr)
        root_order.push(r)
      }
    }
  }
  let out : Array[Array[Int32]] = []
  for r in root_order {
    match groups.get(r) {
      Some(arr) => if arr.length() >= min_size { out.push(arr) }
      None => ()
    }
  }
  out
}
