///|
/// Memory-bounded Bloom Filter backed by a flat `FixedArray[UInt64]` bitset.
/// Uses Kirsch-Mitzenmacher double hashing (`h1 + i * h2`) for fast O(k) probing.
pub struct BloomFilter {
  bits : FixedArray[UInt64]
  num_bits : Int32
  num_hashes : Int32
  mut inserted : Int32
}

///|
/// Construct a Bloom Filter sized optimally for `expected_items` and target
/// `false_positive_rate` (e.g. `0.001` for 0.1%).
pub fn BloomFilter::new(
  expected_items : Int32,
  false_positive_rate~ : Double = 0.001,
) -> BloomFilter {
  let n = if expected_items < 16 { 16 } else { expected_items }
  let fpr = if false_positive_rate <= 0.0000001 {
    0.0000001
  } else if false_positive_rate >= 0.5 {
    0.5
  } else {
    false_positive_rate
  }
  let ln2 = @math.ln(2.0)
  let raw_bits = -n.to_double() * @math.ln(fpr) / (ln2 * ln2)
  let num_bits_unaligned = raw_bits.ceil().to_int()
  let words = (num_bits_unaligned + 63) / 64
  let words_clamped = if words < 1 { 1 } else { words }
  let num_bits = words_clamped * 64
  let raw_k = (num_bits.to_double() / n.to_double() * ln2).round().to_int()
  let num_hashes = if raw_k < 1 { 1 } else if raw_k > 16 { 16 } else { raw_k }
  {
    bits: FixedArray::make(words_clamped, 0UL),
    num_bits,
    num_hashes,
    inserted: 0,
  }
}

///|
/// Total number of allocated bits.
pub fn BloomFilter::bit_len(self : BloomFilter) -> Int32 {
  self.num_bits
}

///|
/// Number of probe hash functions `k`.
pub fn BloomFilter::hash_count(self : BloomFilter) -> Int32 {
  self.num_hashes
}

///|
/// Number of items inserted so far.
pub fn BloomFilter::count(self : BloomFilter) -> Int32 {
  self.inserted
}

///|
/// Approximate fraction of set bits in the filter.
pub fn BloomFilter::fill_ratio(self : BloomFilter) -> Double {
  let mut set_bits = 0
  for i in 0..<self.bits.length() {
    set_bits += popcount64(self.bits[i])
  }
  set_bits.to_double() / self.num_bits.to_double()
}

///|
/// Test membership using a precomputed 128-bit hash pair `(h1, h2)`.
pub fn BloomFilter::contains_hash(
  self : BloomFilter,
  h1 : UInt64,
  h2 : UInt64,
) -> Bool {
  let m = self.num_bits.to_uint64()
  let step = h2 | 1UL
  for i in 0..<self.num_hashes {
    let idx = ((h1 + i.to_uint64() * step) % m).to_int()
    let word = idx >> 6
    let mask = 1UL << (idx & 63)
    if (self.bits[word] & mask) == 0UL {
      return false
    }
  }
  true
}

///|
/// Insert a precomputed 128-bit hash pair `(h1, h2)` and return `true` if all
/// probe bits were already set (meaning the item was likely seen before).
pub fn BloomFilter::insert_and_check_hash(
  self : BloomFilter,
  h1 : UInt64,
  h2 : UInt64,
) -> Bool {
  let m = self.num_bits.to_uint64()
  let step = h2 | 1UL
  let mut already_present = true
  for i in 0..<self.num_hashes {
    let idx = ((h1 + i.to_uint64() * step) % m).to_int()
    let word = idx >> 6
    let mask = 1UL << (idx & 63)
    if (self.bits[word] & mask) == 0UL {
      already_present = false
      self.bits[word] = self.bits[word] | mask
    }
  }
  if !already_present {
    self.inserted += 1
  }
  already_present
}

///|
/// Insert a string and return `true` if it was likely already present.
pub fn BloomFilter::insert_and_check(self : BloomFilter, s : String) -> Bool {
  let (h1, h2) = hash128_string(s)
  self.insert_and_check_hash(h1, h2)
}

///|
/// Check whether a string might be present in the filter.
pub fn BloomFilter::contains(self : BloomFilter, s : String) -> Bool {
  let (h1, h2) = hash128_string(s)
  self.contains_hash(h1, h2)
}

///|
/// Return the underlying 64-bit word array backing the Bloom Filter bitset.
pub fn BloomFilter::words(self : BloomFilter) -> FixedArray[UInt64] {
  self.bits
}

///|
/// Deep-copy the Bloom Filter bitset for rolling incremental persistence.
pub fn BloomFilter::clone(self : BloomFilter) -> BloomFilter {
  let n = self.bits.length()
  let copy = FixedArray::make(n, 0UL)
  for i in 0..<n {
    copy[i] = self.bits[i]
  }
  {
    bits: copy,
    num_bits: self.num_bits,
    num_hashes: self.num_hashes,
    inserted: self.inserted,
  }
}

///|
/// Reconstruct a `BloomFilter` from raw bitset words, hash count, and inserted count.
pub fn BloomFilter::from_raw(
  words : FixedArray[UInt64],
  num_hashes : Int32,
  inserted : Int32,
) -> BloomFilter {
  let wlen = if words.length() < 1 { 1 } else { words.length() }
  let bits = if words.length() < 1 { FixedArray::make(1, 0UL) } else { words }
  let k = if num_hashes < 1 {
    1
  } else if num_hashes > 16 {
    16
  } else {
    num_hashes
  }
  { bits, num_bits: wlen * 64, num_hashes: k, inserted, }
}
