///|
/// High-quality 64-bit SplitMix64 bit-mixer (bijective, strong avalanche).
pub fn splitmix64(x : UInt64) -> UInt64 {
  let mut z = x + 0x9e3779b97f4a7c15UL
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9UL
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebUL
  z ^ (z >> 31)
}

///|
/// Fast 64-bit non-cryptographic hash over a Unicode `String` with an optional seed.
/// Uses FNV-1a inspired accumulation with SplitMix64 finalization for strong avalanche.
pub fn hash64_string(s : String, seed~ : UInt64 = 0UL) -> UInt64 {
  let mut h = 0xcbf29ce484222325UL ^ splitmix64(seed)
  let prime = 0x100000001b3UL
  for c in s {
    let cp = c.to_int().to_uint64()
    h = (h ^ cp) * prime
  }
  splitmix64(h ^ s.length().to_uint64())
}

///|
/// 128-bit double-seeded hash for near-zero-collision exact deduplication.
pub fn hash128_string(s : String) -> (UInt64, UInt64) {
  let h1 = hash64_string(s, seed=0x243f6a8885a308d3UL)
  let h2 = hash64_string(s, seed=0x13198a2e03707344UL)
  (h1, h2)
}

///|
/// Hash a contiguous slice of `UInt64` values with zero allocations.
/// Used for LSH band hashing and n-gram token hash combining.
pub fn hash64_u64_slice(
  xs : FixedArray[UInt64],
  start : Int32,
  len : Int32,
  seed~ : UInt64 = 0UL,
) -> UInt64 {
  let mut h = 0xcbf29ce484222325UL ^ splitmix64(seed)
  let prime = 0x100000001b3UL
  let end = start + len
  for i in start..<end {
    h = (h ^ xs[i]) * prime
  }
  splitmix64(h ^ len.to_uint64())
}

///|
/// Combine a rolling slice of `Array[UInt64]` into a single 64-bit hash.
pub fn hash64_u64_array_slice(
  xs : Array[UInt64],
  start : Int32,
  len : Int32,
  seed~ : UInt64 = 0UL,
) -> UInt64 {
  let mut h = 0xcbf29ce484222325UL ^ splitmix64(seed)
  let prime = 0x100000001b3UL
  let end = start + len
  for i in start..<end {
    h = (h ^ xs[i]) * prime
  }
  splitmix64(h ^ len.to_uint64())
}

///|
/// Portable branchless SWAR 64-bit population count (Hamming weight).
pub fn popcount64(x : UInt64) -> Int32 {
  let mut v = x
  v = v - ((v >> 1) & 0x5555555555555555UL)
  v = (v & 0x3333333333333333UL) + ((v >> 2) & 0x3333333333333333UL)
  v = (v + (v >> 4)) & 0x0f0f0f0f0f0f0f0fUL
  ((v * 0x0101010101010101UL) >> 56).to_int()
}

///|
/// Hamming distance between two 64-bit fingerprints.
pub fn hamming_distance(a : UInt64, b : UInt64) -> Int32 {
  popcount64(a ^ b)
}
