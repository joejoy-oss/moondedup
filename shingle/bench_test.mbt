///|
test "bench_shingle_hashes_bilingual_doc" (b : @bench.T) {
  let doc = "Large language model pretraining relies on aggressive corpus deduplication to reduce memorization and improve generalization across benchmarks. 在人工智能基础设施建设中，流式语料清洗和近似去重工具能够显著减少分布式训练的显存和算力浪费，提升模型收敛速度并降低训练成本。"
  b.bench(fn() { b.keep(@shingle.shingle_hashes(doc, ngram=5)) })
}
