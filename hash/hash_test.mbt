///|
test "splitmix64 and hash64 determinism and uniqueness" {
  let h1 = @hash.hash64_string("hello world")
  let h2 = @hash.hash64_string("hello world")
  let h3 = @hash.hash64_string("hello world!")
  assert_eq(h1, h2)
  assert_not_eq(h1, h3)
  let (a1, b1) = @hash.hash128_string("MoonBit 语料去重引擎")
  let (a2, b2) = @hash.hash128_string("MoonBit 语料去重引擎")
  let (a3, b3) = @hash.hash128_string("MoonBit 语料去重工具")
  assert_eq((a1, b1), (a2, b2))
  assert_not_eq((a1, b1), (a3, b3))
}

///|
test "popcount64 and hamming_distance edge cases" {
  assert_eq(@hash.popcount64(0UL), 0)
  assert_eq(@hash.popcount64(1UL), 1)
  assert_eq(@hash.popcount64(0xFFFFFFFFFFFFFFFFUL), 64)
  assert_eq(@hash.popcount64(0xAAAAAAAAAAAAAAAAUL), 32)
  assert_eq(@hash.hamming_distance(0xF0F0UL, 0x0F0FUL), 16)
}

///|
test "bloom filter zero false negatives and bounded fpr" {
  let bf = @hash.BloomFilter::new(1000, false_positive_rate=0.01)
  // Insert 500 distinct items
  for i in 0..<500 {
    let key = "doc-item-" + i.to_string()
    ignore(bf.insert_and_check(key))
  }
  // Zero false negatives guarantee
  for i in 0..<500 {
    let key = "doc-item-" + i.to_string()
    assert_true(bf.contains(key))
  }
  // Measure empirical false positive rate on 500 unseen items
  let mut fps = 0
  for i in 1000..<1500 {
    let key = "unseen-item-" + i.to_string()
    if bf.contains(key) {
      fps += 1
    }
  }
  // At 1% target FPR on 500 probes, expected ~5; allow generous margin <= 20
  assert_true(fps <= 20)
  assert_true(bf.fill_ratio() > 0.0 && bf.fill_ratio() < 0.7)
}
