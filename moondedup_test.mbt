///|
test "hybrid dedup detects exact, near-duplicate EN/ZH, and respects keep policies" {
  let docs = [
    // 0: original EN
    "Large language model pretraining relies on aggressive corpus deduplication to reduce memorization and improve downstream generalization across benchmarks.",
    // 1: exact duplicate of 0 (different casing & punctuation)
     "LARGE language model pretraining relies on aggressive corpus deduplication, to reduce memorization and improve downstream generalization across benchmarks!!",
    // 2: near duplicate of 0 (one phrase edited + slightly longer)
     "Large language model pretraining relies on aggressive corpus deduplication to reduce memorization and improve downstream generalization across benchmarks and evaluations.",
    // 3: distinct Chinese doc
     "在人工智能基础设施建设中，流式语料清洗和近似去重工具能够显著减少分布式训练的显存和算力浪费，提升模型收敛速度。",
    // 4: near duplicate of 3
     "在人工智能基础设施建设中，流式语料清洗和近似去重工具能够显著减少分布式训练的显存和算力浪费，加快模型收敛速度。",
    // 5: completely unrelated doc
     "PostgreSQL uses multiversion concurrency control to provide snapshot isolation for concurrent analytical and transactional workloads.",
  ]

  let res_first = @moondedup.dedup_texts(docs, config={
    ..@moondedup.DedupConfig::default(),
    mode: Hybrid,
    threshold: 0.7,
    ngram: 4,
    keep_policy: First,
  })
  assert_eq(res_first.report.total_docs, 6)
  assert_eq(res_first.report.kept_docs, 3)
  assert_eq(res_first.report.dropped_exact, 1)
  assert_eq(res_first.report.dropped_near, 2)
  assert_true(res_first.keep_mask[0])
  assert_true(!res_first.keep_mask[1])
  assert_true(!res_first.keep_mask[2])
  assert_true(res_first.keep_mask[3])
  assert_true(!res_first.keep_mask[4])
  assert_true(res_first.keep_mask[5])

  // Keep Longest: doc 2 is longer than doc 0, so doc 2 should survive the EN cluster!
  let res_longest = @moondedup.dedup_texts(docs, config={
    ..@moondedup.DedupConfig::default(),
    mode: Hybrid,
    threshold: 0.7,
    ngram: 4,
    keep_policy: Longest,
  })
  assert_eq(res_longest.report.kept_docs, 3)
  assert_true(res_longest.keep_mask[2])
  assert_true(!res_longest.keep_mask[0])
}

///|
test "ExactBloom and SimHash modes work end-to-end" {
  let docs = [
    "Alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu.", "Alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu.",
    "Completely different technical paragraph about WebAssembly garbage collection runtimes.",
  ]
  let res_bloom = @moondedup.dedup_texts(docs, config={
    ..@moondedup.DedupConfig::default(),
    mode: ExactBloom(expected_items=100, fpr=0.001),
  })
  assert_eq(res_bloom.report.kept_docs, 2)
  assert_eq(res_bloom.report.dropped_exact, 1)

  let res_sim = @moondedup.dedup_texts(docs, config={
    ..@moondedup.DedupConfig::default(),
    mode: SimHash(max_hamming=3),
  })
  assert_eq(res_sim.report.kept_docs, 2)
  assert_eq(res_sim.report.dropped_near, 1)
}
