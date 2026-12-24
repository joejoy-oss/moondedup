///|
test "SimHashIndex guarantees zero false negatives within max_hamming" {
  let max_h = 3
  let idx = @simhash.SimHashIndex::new(max_hamming=max_h)
  let fps : Array[UInt64] = []
  let base = @hash.splitmix64(999UL)
  fps.push(base)
  // Flip 1, 2, 3 bits -> must all be found
  fps.push(base ^ (1UL << 5))
  fps.push(base ^ (1UL << 12) ^ (1UL << 40))
  fps.push(base ^ (1UL << 3) ^ (1UL << 25) ^ (1UL << 61))
  // Flip 10 bits -> must NOT match base
  fps.push(base ^ 0x3FFUL)
  // Unrelated fingerprint
  fps.push(@hash.splitmix64(77777UL))

  for fp in fps {
    ignore(idx.insert(fp))
  }

  // Compare index query against brute-force Hamming oracle
  for i in 0..<fps.length() {
    let found = idx.query(fps[i])
    for j in 0..<fps.length() {
      let dist = @simhash.hamming_distance(fps[i], fps[j])
      let in_found = found.contains(j)
      if dist <= max_h {
        assert_true(in_found)
      } else {
        assert_true(!in_found)
      }
    }
  }

  let clusters = idx.build_clusters()
  assert_eq(clusters.length(), 1)
  assert_eq(clusters[0], [0, 1, 2, 3])
}

///|
test "simhash64 produces small hamming distance for near-duplicate features" {
  let a : Array[UInt64] = []
  let b : Array[UInt64] = []
  for i in 0..<200 {
    let h = @hash.splitmix64(i.to_uint64() + 10UL)
    a.push(h)
    if i < 194 {
      b.push(h)
    } else {
      b.push(@hash.splitmix64((i + 10000).to_uint64()))
    }
  }
  let fp_a = @simhash.simhash64(a)
  let fp_b = @simhash.simhash64(b)
  assert_true(@simhash.hamming_distance(fp_a, fp_b) <= 6)
}
