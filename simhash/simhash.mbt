///|
/// Compute a 64-bit Charikar SimHash fingerprint from a sequence of 64-bit feature hashes.
/// Uses signed accumulator weights (+1 for bit 1, -1 for bit 0) across all 64 bit positions.
pub fn simhash64(feature_hashes : Array[UInt64]) -> UInt64 {
  if feature_hashes.length() == 0 {
    return 0UL
  }
  let acc = FixedArray::make(64, 0)
  for h in feature_hashes {
    for bit in 0..<64 {
      if ((h >> bit) & 1UL) == 1UL {
        acc[bit] = acc[bit] + 1
      } else {
        acc[bit] = acc[bit] - 1
      }
    }
  }
  let mut fp = 0UL
  for bit in 0..<64 {
    if acc[bit] > 0 {
      fp = fp | (1UL << bit)
    }
  }
  fp
}

///|
/// Exact Hamming distance between two 64-bit SimHash fingerprints.
pub fn hamming_distance(a : UInt64, b : UInt64) -> Int32 {
  @hash.hamming_distance(a, b)
}

///|
/// Pigeonhole multi-band SimHash index for ultra-low-memory near-duplicate search.
/// Splits 64-bit fingerprints into `bands = max_hamming + 1` bands (for `max_hamming <= 7`).
/// By the pigeonhole principle, any two fingerprints with Hamming distance `<= max_hamming`
/// are guaranteed to match identically in at least one band (zero false negatives).
pub struct SimHashIndex {
  max_hamming : Int32
  bands : Int32
  band_bits : Int32
  band_mask : UInt64
  tables : Array[@hashmap.HashMap[UInt64, Array[Int32]]]
  fingerprints : Array[UInt64]
}

///|
/// Create a `SimHashIndex` guaranteeing exact recall up to `max_hamming` bit flips.
/// Default `max_hamming = 3` yields 4 bands of 16 bits each.
pub fn SimHashIndex::new(max_hamming~ : Int32 = 3) -> SimHashIndex {
  let k = if max_hamming < 0 {
    0
  } else if max_hamming > 7 {
    7
  } else {
    max_hamming
  }
  let bands = k + 1
  let band_bits = 64 / bands
  let band_mask = if band_bits >= 64 {
    0xFFFFFFFFFFFFFFFFUL
  } else {
    (1UL << band_bits) - 1UL
  }
  let tables : Array[@hashmap.HashMap[UInt64, Array[Int32]]] = []
  for _ in 0..<bands {
    tables.push(@hashmap.HashMap([]))
  }
  { max_hamming: k, bands, band_bits, band_mask, tables, fingerprints: [], }
}

///|
fn SimHashIndex::band_key(
  self : SimHashIndex,
  fp : UInt64,
  band : Int32,
) -> UInt64 {
  let shift = band * self.band_bits
  (fp >> shift) & self.band_mask
}

///|
/// Insert a 64-bit SimHash fingerprint and return its sequential `doc_id`.
pub fn SimHashIndex::insert(self : SimHashIndex, fp : UInt64) -> Int32 {
  let doc_id = self.fingerprints.length()
  self.fingerprints.push(fp)
  for b in 0..<self.bands {
    let key = self.band_key(fp, b)
    let table = self.tables[b]
    match table.get(key) {
      Some(bucket) => bucket.push(doc_id)
      None => table.set(key, [doc_id])
    }
  }
  doc_id
}

///|
/// Number of indexed SimHash fingerprints.
pub fn SimHashIndex::len(self : SimHashIndex) -> Int32 {
  self.fingerprints.length()
}

///|
/// Retrieve the indexed 64-bit fingerprint at `doc_id`.
pub fn SimHashIndex::fingerprint_at(
  self : SimHashIndex,
  doc_id : Int32,
) -> UInt64? {
  if doc_id < 0 || doc_id >= self.fingerprints.length() {
    None
  } else {
    Some(self.fingerprints[doc_id])
  }
}

///|
/// Query all indexed `doc_id`s within Hamming distance `<= max_hamming` of `fp`.
pub fn SimHashIndex::query(self : SimHashIndex, fp : UInt64) -> Array[Int32] {
  let seen : @hashmap.HashMap[Int32, Bool] = @hashmap.HashMap([])
  let out : Array[Int32] = []
  for b in 0..<self.bands {
    let key = self.band_key(fp, b)
    match self.tables[b].get(key) {
      Some(bucket) =>
        for id in bucket {
          if !seen.contains(id) {
            seen.set(id, true)
            if hamming_distance(fp, self.fingerprints[id]) <= self.max_hamming {
              out.push(id)
            }
          }
        }
      None => ()
    }
  }
  out
}

///|
/// Build connected near-duplicate clusters using exact Hamming distance verification
/// inside pigeonhole buckets.
pub fn SimHashIndex::build_clusters(self : SimHashIndex) -> Array[Array[Int32]] {
  let n = self.fingerprints.length()
  let parent = FixedArray::make(n, 0)
  for i in 0..<n {
    parent[i] = i
  }
  let find = fn(x : Int32) -> Int32 {
    let mut r = x
    while parent[r] != r {
      r = parent[r]
    }
    let mut cur = x
    while parent[cur] != r {
      let next = parent[cur]
      parent[cur] = r
      cur = next
    }
    r
  }
  let union = fn(a : Int32, b : Int32) -> Unit {
    let ra = find(a)
    let rb = find(b)
    if ra != rb {
      if ra < rb {
        parent[rb] = ra
      } else {
        parent[ra] = rb
      }
    }
  }
  for table in self.tables {
    table.each(fn(_key, bucket) {
      let m = bucket.length()
      if m < 2 {
        return
      }
      for i in 0..<m {
        let id_i = bucket[i]
        let fp_i = self.fingerprints[id_i]
        for j in (i + 1)..<m {
          let id_j = bucket[j]
          if find(id_i) != find(id_j) &&
            hamming_distance(fp_i, self.fingerprints[id_j]) <= self.max_hamming {
            union(id_i, id_j)
          }
        }
      }
    })
  }
  let groups : @hashmap.HashMap[Int32, Array[Int32]] = @hashmap.HashMap([])
  let order : Array[Int32] = []
  for i in 0..<n {
    let r = find(i)
    match groups.get(r) {
      Some(arr) => arr.push(i)
      None => {
        groups.set(r, [i])
        order.push(r)
      }
    }
  }
  let out : Array[Array[Int32]] = []
  for r in order {
    match groups.get(r) {
      Some(arr) => if arr.length() >= 2 { out.push(arr) }
      None => ()
    }
  }
  out
}
