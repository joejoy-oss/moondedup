///|
test "DecontaminationIndex removes exact and near-duplicate EN/ZH eval overlaps with zero false positives" {
  let eval_refs = [
    "A store sells apples for two dollars each and oranges for three dollars each. How much do five apples and four oranges cost in total?",
    "给定一个包含正整数的数组，请设计一个线性时间复杂度的算法找出数组中最长连续递增子序列的长度并给出严格证明。",
  ]
  let decontam = @moondedup.DecontaminationIndex::new(
    threshold=0.7,
    num_perm=128,
    ngram=4,
    verify_jaccard=true,
  )
  for ref_doc in eval_refs {
    ignore(decontam.add_reference(ref_doc))
  }
  assert_eq(decontam.ref_count(), 2)

  let train_docs = [
    // 0: exact eval leak (different casing/punctuation)
    "A STORE sells apples for two dollars each and oranges for three dollars each!! How much do five apples and four oranges cost in total?",
    // 1: near-duplicate EN eval leak (slightly reworded ending)
     "A store sells apples for two dollars each and oranges for three dollars each. How much do five apples and four oranges cost altogether?",
    // 2: near-duplicate ZH eval leak (minor character edit)
     "给定一个包含正整数的数组，请设计一个线性时间复杂度的算法找出数组中最长连续递增子序列的长度并给出完整证明。",
    // 3: completely unrelated EN doc (must be kept)
     "PostgreSQL uses multiversion concurrency control to guarantee snapshot isolation for analytical queries across concurrent transactions.",
    // 4: completely unrelated ZH doc (must be kept)
     "在分布式文件系统中，一致性哈希算法能够有效均衡节点负载并在扩缩容时显著减少数据迁移量。",
  ]

  let res = @moondedup.dedup_texts(
    train_docs,
    config={
      ..@moondedup.DedupConfig::default(),
      mode: Hybrid,
      threshold: 0.7,
      ngram: 4,
    },
    decontaminator=Some(decontam),
  )

  assert_eq(res.report.total_docs, 5)
  assert_eq(res.report.kept_docs, 2)
  assert_eq(res.report.dropped_decontaminated, 3)
  assert_eq(res.report.dropped_exact, 0)
  assert_eq(res.report.dropped_near, 0)
  assert_true(!res.keep_mask[0])
  assert_true(!res.keep_mask[1])
  assert_true(!res.keep_mask[2])
  assert_true(res.keep_mask[3])
  assert_true(res.keep_mask[4])
  assert_eq(res.drop_reasons[0], "decontaminated:ref=0")
  assert_eq(res.drop_reasons[1], "decontaminated:ref=0")
  assert_eq(res.drop_reasons[2], "decontaminated:ref=1")
  assert_eq(res.drop_reasons[3], "")
  assert_eq(res.drop_reasons[4], "")

  // Verify JSON report includes dropped_decontaminated
  let json_str = res.report.to_json().stringify()
  assert_true(json_str.contains("\"dropped_decontaminated\":3"))
}

///|
test "DecontaminationIndex keeps contaminated docs isolated from train dedup clusters and never emits reference docs" {
  let decontam = @moondedup.DecontaminationIndex::new(
    threshold=0.75,
    num_perm=128,
    ngram=4,
    verify_jaccard=true,
  )
  ignore(
    decontam.add_reference(
      "Benchmark question: prove that every finite integral domain is a field using the pigeonhole principle on left multiplication.",
    ),
  )
  let train_docs = [
    // 0: contaminated leak
    "Benchmark question: prove that every finite integral domain is a field using the pigeonhole principle on left multiplication.",
    // 1: clean doc
     "MoonBit compiles rapidly to native executables and compact WebAssembly binaries with zero runtime garbage collector pauses in native mode.",
    // 2: clean exact duplicate of 1
     "MoonBit compiles rapidly to native executables and compact WebAssembly binaries with zero runtime garbage collector pauses in native mode.",
  ]
  let res = @moondedup.dedup_texts(
    train_docs,
    config={
      ..@moondedup.DedupConfig::default(),
      mode: Hybrid,
      threshold: 0.75,
      ngram: 4,
    },
    decontaminator=Some(decontam),
  )
  // Reference doc is NOT part of total_docs or kept_docs
  assert_eq(res.report.total_docs, 3)
  assert_eq(res.report.kept_docs, 1)
  assert_eq(res.report.dropped_decontaminated, 1)
  assert_eq(res.report.dropped_exact, 1)
  assert_eq(res.clusters.length(), 1)
  assert_eq(res.clusters[0].kept_doc, 1)
  assert_eq(res.clusters[0].dropped_docs, [2])
}

///|
test "DecontaminationIndex with verify_jaccard suppresses false positives on partially overlapping vocabulary" {
  let decontam = @moondedup.DecontaminationIndex::new(
    threshold=0.8,
    num_perm=128,
    ngram=4,
    verify_jaccard=true,
  )
  ignore(
    decontam.add_reference(
      "Deep learning optimization uses stochastic gradient descent with momentum and adaptive learning rate schedules for image classification.",
    ),
  )
  // Shares only a few domain terms (< 0.25 Jaccard), must NOT be flagged
  let clean_similar_topic = "Deep learning inference pipelines rely on quantized tensor kernels, paged KV caches, and continuous batching for low latency serving."
  assert_eq(decontam.check(clean_similar_topic), None)
}
