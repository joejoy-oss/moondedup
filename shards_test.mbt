///|
test "select_sorted_shards filters supported extensions and sorts deterministically" {
  let raw = [
    "shard_02.jsonl.gz", "README.md", ".hidden.jsonl", "shard_00.jsonl", "notes.txt",
    "shard_01.jsonl.gz", "shard_03.jsonl",
  ]
  let selected = @moondedup.select_sorted_shards(raw)
  assert_eq(selected, [
    "shard_00.jsonl", "shard_01.jsonl.gz", "shard_02.jsonl.gz", "shard_03.jsonl",
  ])
  assert_eq(@moondedup.select_sorted_shards(["a.txt", "b.csv", ".tmp.jsonl"]), [])
}

///|
test "dedup_shards deduplicates exact and near duplicates globally across shards with KeepPolicy" {
  let shard0 = [
    // global 0: EN original (shorter)
    "Distributed pretraining pipelines rely on cross-shard deduplication to remove redundant web crawl copies across partitions.",
    // global 1: unique ZH doc
     "在多机多卡大模型训练中，跨分片语料去重能够有效消除不同采集批次之间的重复样本。",
  ]
  let shard1 = [
    // global 2: exact duplicate of global 0 in shard 1
    "DISTRIBUTED pretraining pipelines rely on cross-shard deduplication to remove redundant web crawl copies across partitions!!",
    // global 3: near-duplicate of global 0 in shard 1 (longer — should win under KeepPolicy::Longest!)
     "Distributed pretraining pipelines rely on cross-shard deduplication to remove redundant web crawl copies across partitions and storage buckets.",
    // global 4: unique EN doc
     "WebAssembly component model interfaces provide portable sandboxing for serverless edge compute workloads.",
  ]

  // Keep First: global 0 survives; global 2 (exact) and global 3 (near) in shard 1 are dropped
  let (res_first, counts) = @moondedup.dedup_shards([shard0, shard1], config={
    ..@moondedup.DedupConfig::default(),
    mode: Hybrid,
    threshold: 0.7,
    ngram: 4,
    keep_policy: First,
  })
  assert_eq(counts, [2, 3])
  assert_eq(res_first.report.total_docs, 5)
  assert_eq(res_first.report.kept_docs, 3)
  assert_eq(res_first.report.dropped_exact, 1)
  assert_eq(res_first.report.dropped_near, 1)
  assert_true(res_first.keep_mask[0])
  assert_true(res_first.keep_mask[1])
  assert_true(!res_first.keep_mask[2])
  assert_true(!res_first.keep_mask[3])
  assert_true(res_first.keep_mask[4])

  // Keep Longest across shards: global 3 (in shard 1) beats global 0 (in shard 0)!
  let (res_longest, _) = @moondedup.dedup_shards([shard0, shard1], config={
    ..@moondedup.DedupConfig::default(),
    mode: Hybrid,
    threshold: 0.7,
    ngram: 4,
    keep_policy: Longest,
  })
  assert_eq(res_longest.report.kept_docs, 3)
  assert_true(!res_longest.keep_mask[0])
  assert_true(res_longest.keep_mask[1])
  assert_true(!res_longest.keep_mask[2])
  assert_true(res_longest.keep_mask[3])
  assert_true(res_longest.keep_mask[4])
}
