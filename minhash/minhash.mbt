///|
/// Mersenne prime `P = 2^31 - 1 = 2147483647`.
/// Enables division-free exact modular reduction via fast bitwise shift+add
/// while guaranteeing `(a * x + b) < 2^62` (zero overflow in `UInt64`, exact 2-universal
/// hashing, 4-byte `UInt` signature storage).
const MERSENNE31 : UInt64 = 0x7FFFFFFFUL

///|
/// Exact division-free modular reduction `v mod (2^31 - 1)` for any 64-bit unsigned integer `v`.
pub fn mod_mersenne31(v : UInt64) -> UInt64 {
  let s = (v & MERSENNE31) + ((v >> 31) & MERSENNE31) + (v >> 62)
  let r = (s & MERSENNE31) + (s >> 31)
  if r >= MERSENNE31 {
    r - MERSENNE31
  } else {
    r
  }
}

///|
/// Configuration parameters for MinHash + LSH banding.
#derive(Eq, Debug)
pub(all) struct MinHashParams {
  num_perm : Int32
  bands : Int32
  rows : Int32
  threshold : Double
}

///|
/// Theoretical LSH candidate hit probability `P(s) = 1 - (1 - s^r)^b`
/// for true Jaccard similarity `s`.
pub fn lsh_hit_probability(s : Double, bands : Int32, rows : Int32) -> Double {
  let clamped = if s <= 0.0 { 0.0 } else if s >= 1.0 { 1.0 } else { s }
  let sr = @math.pow(clamped, rows.to_double())
  1.0 - @math.pow(1.0 - sr, bands.to_double())
}

///|
/// Integrate `f(s)` on `[a, b]` using composite trapezoidal rule with `steps` intervals.
fn integrate_prob(
  a : Double,
  b : Double,
  bands : Int32,
  rows : Int32,
  invert : Bool,
  steps : Int32,
) -> Double {
  if b <= a {
    return 0.0
  }
  let h = (b - a) / steps.to_double()
  let eval = fn(x : Double) -> Double {
    let p = lsh_hit_probability(x, bands, rows)
    if invert {
      1.0 - p
    } else {
      p
    }
  }
  let mut acc = 0.5 * (eval(a) + eval(b))
  for i in 1..<steps {
    acc += eval(a + i.to_double() * h)
  }
  acc * h
}

///|
/// Automatically solve for the optimal `(bands, rows)` pair given a target
/// Jaccard `threshold` and `num_perm` (matching `datasketch` / `datatrove`
/// by minimizing weighted FP + FN error areas under the LSH S-curve).
pub fn MinHashParams::from_threshold(
  threshold : Double,
  num_perm~ : Int32 = 128,
  fp_weight~ : Double = 0.5,
  fn_weight~ : Double = 0.5,
) -> MinHashParams {
  let t = if threshold <= 0.05 {
    0.05
  } else if threshold >= 0.99 {
    0.99
  } else {
    threshold
  }
  let n = if num_perm < 4 { 4 } else { num_perm }
  let mut best_b = 1
  let mut best_r = n
  let mut best_err = 1.0e18
  for b in 1..<=n {
    let max_r = n / b
    for r in 1..<=max_r {
      let fp = integrate_prob(0.0, t, b, r, false, 64)
      let fn_area = integrate_prob(t, 1.0, b, r, true, 64)
      let err = fp_weight * fp + fn_weight * fn_area
      if err < best_err {
        best_err = err
        best_b = b
        best_r = r
      }
    }
  }
  { num_perm: n, bands: best_b, rows: best_r, threshold: t, }
}

///|
/// Construct explicit MinHash parameters with custom `(bands, rows)`.
pub fn MinHashParams::custom(
  bands : Int32,
  rows : Int32,
  threshold~ : Double = 0.8,
) -> MinHashParams {
  let b = if bands < 1 { 1 } else { bands }
  let r = if rows < 1 { 1 } else { rows }
  { num_perm: b * r, bands: b, rows: r, threshold, }
}

///|
/// Compact 32-bit-per-permutation MinHash signature (`4 * num_perm` bytes).
#derive(Eq, Debug)
pub struct MinHashSignature {
  values : FixedArray[UInt32]
}

///|
/// Number of permutations in the signature.
pub fn MinHashSignature::length(self : MinHashSignature) -> Int32 {
  self.values.length()
}

///|
/// Access the underlying 32-bit permutation values for compact serialization.
pub fn MinHashSignature::values(self : MinHashSignature) -> FixedArray[UInt32] {
  self.values
}

///|
/// Reconstruct a `MinHashSignature` from a `FixedArray[UInt32]`.
pub fn MinHashSignature::from_values(
  values : FixedArray[UInt32],
) -> MinHashSignature {
  { values, }
}

///|
/// Estimate Jaccard similarity between two signatures of equal length.
pub fn MinHashSignature::jaccard(
  self : MinHashSignature,
  other : MinHashSignature,
) -> Double {
  let n = if self.values.length() < other.values.length() {
    self.values.length()
  } else {
    other.values.length()
  }
  if n == 0 {
    return 0.0
  }
  let mut matches = 0
  for i in 0..<n {
    if self.values[i] == other.values[i] {
      matches += 1
    }
  }
  matches.to_double() / n.to_double()
}

///|
/// Deterministic universal hash family for computing MinHash signatures.
pub struct MinHasher {
  params : MinHashParams
  coeff_a : FixedArray[UInt64]
  coeff_b : FixedArray[UInt64]
}

///|
/// Build a deterministic `MinHasher` from `params` and `seed`.
pub fn MinHasher::new(
  params : MinHashParams,
  seed~ : UInt64 = 42UL,
) -> MinHasher {
  let n = params.num_perm
  let coeff_a = FixedArray::make(n, 1UL)
  let coeff_b = FixedArray::make(n, 0UL)
  let mut state = @hash.splitmix64(seed)
  for i in 0..<n {
    state = @hash.splitmix64(state)
    // `a` must be in [1, MERSENNE31 - 1]
    coeff_a[i] = 1UL + state % (MERSENNE31 - 1UL)
    state = @hash.splitmix64(state)
    // `b` is in [0, MERSENNE31 - 1]
    coeff_b[i] = mod_mersenne31(state)
  }
  { params, coeff_a, coeff_b, }
}

///|
/// Compute the MinHash signature of a precomputed array of 64-bit shingle hashes.
pub fn MinHasher::signature(
  self : MinHasher,
  shingle_hashes : Array[UInt64],
) -> MinHashSignature {
  let n = self.params.num_perm
  let max_val : UInt32 = 0xFFFFFFFFU
  let mins = FixedArray::make(n, max_val)
  if shingle_hashes.length() == 0 {
    return { values: mins, }
  }
  let ca = self.coeff_a
  let cb = self.coeff_b
  // Hoist length invariant once so the tight inner loop avoids 3x bounds checks per perm.
  guard ca.length() == n && cb.length() == n && mins.length() == n else {
    abort("MinHasher coefficient length mismatch")
  }
  for raw_h in shingle_hashes {
    let s = (raw_h & MERSENNE31) + ((raw_h >> 31) & MERSENNE31) + (raw_h >> 62)
    let r0 = (s & MERSENNE31) + (s >> 31)
    let x = if r0 >= MERSENNE31 { r0 - MERSENNE31 } else { r0 }
    for i in 0..<n {
      let v = ca.unsafe_get(i) * x + cb.unsafe_get(i)
      let r1 = (v & MERSENNE31) + (v >> 31)
      let r2 = (r1 & MERSENNE31) + (r1 >> 31)
      let perm_h = (if r2 >= MERSENNE31 { r2 - MERSENNE31 } else { r2 }).to_uint()
      if perm_h < mins.unsafe_get(i) {
        mins.unsafe_set(i, perm_h)
      }
    }
  }
  { values: mins, }
}

///|
/// Hash one band `[start ..< start + rows]` of a MinHash signature into a 64-bit bucket key.
fn hash_band(sig : MinHashSignature, band_idx : Int32, rows : Int32) -> UInt64 {
  let start = band_idx * rows
  let mut h = 0xcbf29ce484222325UL ^ @hash.splitmix64(band_idx.to_uint64())
  let prime = 0x100000001b3UL
  for i in 0..<rows {
    h = (h ^ sig.values[start + i].to_uint64()) * prime
  }
  @hash.splitmix64(h)
}

///|
/// Locality-Sensitive Hashing (LSH) band index for scalable near-duplicate clustering.
pub struct LshIndex {
  params : MinHashParams
  tables : Array[@hashmap.HashMap[UInt64, Array[Int32]]]
  signatures : Array[MinHashSignature?]
  store_signatures : Bool
  mut doc_count : Int32
}

///|
/// Create a new LSH index. When `store_signatures` is `true`, signatures are
/// retained so `build_clusters` can verify candidate pairs against `verify_threshold`
/// and eliminate LSH false positives.
pub fn LshIndex::new(
  params : MinHashParams,
  store_signatures~ : Bool = true,
) -> LshIndex {
  let tables : Array[@hashmap.HashMap[UInt64, Array[Int32]]] = []
  for _ in 0..<params.bands {
    tables.push(@hashmap.HashMap([]))
  }
  { params, tables, signatures: [], store_signatures, doc_count: 0, }
}

///|
/// Total number of indexed documents.
pub fn LshIndex::len(self : LshIndex) -> Int32 {
  self.doc_count
}

///|
/// Return the stored MinHash signature for `doc_id` if signature storage is enabled.
pub fn LshIndex::signature_at(
  self : LshIndex,
  doc_id : Int32,
) -> MinHashSignature? {
  if doc_id < 0 || doc_id >= self.signatures.length() {
    None
  } else {
    self.signatures[doc_id]
  }
}

///|
/// Insert a document signature and return its assigned sequential `doc_id`.
pub fn LshIndex::insert(self : LshIndex, sig : MinHashSignature) -> Int32 {
  let doc_id = self.doc_count
  self.doc_count += 1
  if self.store_signatures {
    self.signatures.push(Some(sig))
  } else {
    self.signatures.push(None)
  }
  let bands = self.params.bands
  let rows = self.params.rows
  for b in 0..<bands {
    let key = hash_band(sig, b, rows)
    let table = self.tables[b]
    match table.get(key) {
      Some(bucket) => bucket.push(doc_id)
      None => table.set(key, [doc_id])
    }
  }
  doc_id
}

///|
/// Query candidate `doc_id`s that collide with `sig` in at least one LSH band.
pub fn LshIndex::query_candidates(
  self : LshIndex,
  sig : MinHashSignature,
) -> Array[Int32] {
  let seen : @hashmap.HashMap[Int32, Bool] = @hashmap.HashMap([])
  let out : Array[Int32] = []
  let bands = self.params.bands
  let rows = self.params.rows
  for b in 0..<bands {
    let key = hash_band(sig, b, rows)
    match self.tables[b].get(key) {
      Some(bucket) =>
        for id in bucket {
          if !seen.contains(id) {
            seen.set(id, true)
            out.push(id)
          }
        }
      None => ()
    }
  }
  out
}

///|
/// Resolve near-duplicate clusters using Union-Find.
/// - If `verify_threshold` is `Some(t)` (and `store_signatures` is `true`),
///   candidate pairs within a bucket are verified via signature Jaccard `>= t`
///   to suppress false positives.
/// - `max_bucket_verify` bounds pairwise checks inside giant boilerplate buckets
///   (falling back to hub-union against the first bucket member for massive buckets).
pub fn LshIndex::build_clusters(
  self : LshIndex,
  verify_threshold~ : Double? = None,
  max_bucket_verify~ : Int32 = 64,
) -> Array[Array[Int32]] {
  let uf = UnionFind::new(self.doc_count)
  for table in self.tables {
    table.each(fn(_key, bucket) {
      let m = bucket.length()
      if m < 2 {
        return
      }
      match verify_threshold {
        None => {
          let anchor = bucket[0]
          for i in 1..<m {
            ignore(uf.union(anchor, bucket[i]))
          }
        }
        Some(thresh) =>
          if !self.store_signatures {
            let anchor = bucket[0]
            for i in 1..<m {
              ignore(uf.union(anchor, bucket[i]))
            }
          } else if m <= max_bucket_verify {
            for i in 0..<m {
              let id_i = bucket[i]
              for j in (i + 1)..<m {
                let id_j = bucket[j]
                if !uf.connected(id_i, id_j) {
                  match (self.signatures[id_i], self.signatures[id_j]) {
                    (Some(si), Some(sj)) =>
                      if si.jaccard(sj) >= thresh {
                        ignore(uf.union(id_i, id_j))
                      }
                    _ => ()
                  }
                }
              }
            }
          } else {
            // Giant bucket fast path: verify against anchor to stay O(m)
            let anchor = bucket[0]
            match self.signatures[anchor] {
              Some(sa) =>
                for i in 1..<m {
                  let id_i = bucket[i]
                  if !uf.connected(anchor, id_i) {
                    match self.signatures[id_i] {
                      Some(si) =>
                        if sa.jaccard(si) >= thresh {
                          ignore(uf.union(anchor, id_i))
                        }
                      None => ()
                    }
                  }
                }
              None => ()
            }
          }
      }
    })
  }
  uf.clusters(min_size=2)
}
