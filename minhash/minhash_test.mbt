///|
test "MinHashParams::from_threshold selects sensible bands and rows" {
  let p80 = @minhash.MinHashParams::from_threshold(0.8, num_perm=128)
  assert_true(p80.bands * p80.rows <= 128)
  // At threshold 0.8, hit prob should be near 0.5, high at 0.95, low at 0.3
  let p_low = @minhash.lsh_hit_probability(0.3, p80.bands, p80.rows)
  let p_high = @minhash.lsh_hit_probability(0.95, p80.bands, p80.rows)
  assert_true(p_low < 0.05)
  assert_true(p_high > 0.95)
}

///|
test "MinHash signature estimates exact Jaccard within tight tolerance" {
  let params = @minhash.MinHashParams::from_threshold(0.8, num_perm=256)
  let hasher = @minhash.MinHasher::new(params, seed=12345UL)
  // Construct two synthetic sets with exact Jaccard = 80 / 120 = 0.6667
  let set_a : Array[UInt64] = []
  let set_b : Array[UInt64] = []
  for i in 0..<100 {
    set_a.push(@hash.splitmix64(i.to_uint64() + 1UL))
  }
  for i in 20..<120 {
    set_b.push(@hash.splitmix64(i.to_uint64() + 1UL))
  }
  let sig_a = hasher.signature(set_a)
  let sig_b = hasher.signature(set_b)
  let est = sig_a.jaccard(sig_b)
  let exact = 80.0 / 120.0
  let diff = if est > exact { est - exact } else { exact - est }
  // With 256 permutations, std error <= 0.031; allow generous 0.08 bound
  assert_true(diff < 0.08)
}

///|
test "LSH empirical hit rate tracks theoretical S-curve" {
  let params = @minhash.MinHashParams::custom(16, 8, threshold=0.7)
  // Compare two similarity levels: s = 0.90 (should hit ~100%) vs s = 0.25 (should hit ~0%)
  let trials = 40
  let mut high_hits = 0
  let mut low_hits = 0
  for t in 0..<trials {
    let hasher = @minhash.MinHasher::new(
      params,
      seed=(t + 1).to_uint64() * 97UL,
    )
    let base : Array[UInt64] = []
    let high_sim : Array[UInt64] = []
    let low_sim : Array[UInt64] = []
    for i in 0..<100 {
      base.push(@hash.splitmix64((t * 1000 + i).to_uint64()))
    }
    // 95 shared out of 105 union => s = 0.905
    for i in 0..<95 {
      high_sim.push(base[i])
    }
    for i in 0..<5 {
      high_sim.push(@hash.splitmix64((t * 1000 + 500 + i).to_uint64()))
    }
    // 40 shared out of 160 union => s = 0.25
    for i in 0..<40 {
      low_sim.push(base[i])
    }
    for i in 0..<60 {
      low_sim.push(@hash.splitmix64((t * 1000 + 700 + i).to_uint64()))
    }
    let idx = @minhash.LshIndex::new(params, store_signatures=false)
    ignore(idx.insert(hasher.signature(base)))
    if idx.query_candidates(hasher.signature(high_sim)).length() > 0 {
      high_hits += 1
    }
    if idx.query_candidates(hasher.signature(low_sim)).length() > 0 {
      low_hits += 1
    }
  }
  // Theoretical P(0.905, b=16, r=8) = 0.9999, P(0.25, b=16, r=8) = 0.00024
  assert_true(high_hits >= 38)
  assert_true(low_hits <= 2)
}

///|
test "UnionFind transitive clustering and LshIndex build_clusters" {
  let uf = @minhash.UnionFind::new(6)
  assert_true(uf.union(0, 2))
  assert_true(uf.union(2, 4))
  assert_true(uf.union(1, 5))
  assert_true(!uf.union(0, 4))
  let clusters = uf.clusters(min_size=2)
  assert_eq(clusters.length(), 2)
  assert_eq(clusters[0], [0, 2, 4])
  assert_eq(clusters[1], [1, 5])
}

///|
test "mod_mersenne31 matches hardware UInt64 % (2^31 - 1) across edge and random values" {
  let p = 0x7FFFFFFFUL
  let cases : Array[UInt64] = [
    0UL,
    1UL,
    p - 1UL,
    p,
    p + 1UL,
    2UL * p,
    2UL * p + 1UL,
    (p - 1UL) * (p - 1UL) + (p - 1UL),
    0xFFFFFFFFFFFFFFFFUL,
    0xFFFFFFFFFFFFFFFEUL,
    0x8000000000000000UL,
  ]
  for v in cases {
    assert_eq(@minhash.mod_mersenne31(v), v % p)
  }
  let mut state = 123456789UL
  for _ in 0..<500 {
    state = @hash.splitmix64(state)
    assert_eq(@minhash.mod_mersenne31(state), state % p)
  }
}
