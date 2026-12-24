///|
test "bench_minhash_128_signature_100_shingles" (b : @bench.T) {
  let params = @minhash.MinHashParams::from_threshold(0.8, num_perm=128)
  let hasher = @minhash.MinHasher::new(params, seed=42UL)
  let shingles : Array[UInt64] = []
  for i in 0..<100 {
    shingles.push(@hash.splitmix64(i.to_uint64() + 1UL))
  }
  b.bench(fn() { b.keep(hasher.signature(shingles)) })
}

///|
test "bench_lsh_insert_and_cluster_500_docs" (b : @bench.T) {
  let params = @minhash.MinHashParams::from_threshold(0.8, num_perm=128)
  let hasher = @minhash.MinHasher::new(params, seed=42UL)
  let sigs : Array[@minhash.MinHashSignature] = []
  for d in 0..<500 {
    let sh : Array[UInt64] = []
    let base = d % 400 * 100
    for i in 0..<40 {
      sh.push(@hash.splitmix64((base + i).to_uint64()))
    }
    sigs.push(hasher.signature(sh))
  }
  b.bench(fn() {
    let idx = @minhash.LshIndex::new(params, store_signatures=true)
    for sig in sigs {
      ignore(idx.insert(sig))
    }
    b.keep(idx.build_clusters(verify_threshold=Some(0.8)))
  })
}
