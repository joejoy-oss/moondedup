///|
test "estimate_tokens handles empty, CJK, English, and mixed texts deterministically" {
  assert_eq(@moondedup.estimate_tokens(""), 0)
  assert_eq(@moondedup.estimate_tokens("   \t\n\r\u{3000} "), 0)
  // 4 CJK characters -> 4 tokens
  assert_eq(@moondedup.estimate_tokens("你好世界"), 4)
  // 19 non-whitespace ASCII characters -> ceil(19 / 4) = 5 tokens
  assert_eq(@moondedup.estimate_tokens("Large language models"), 5)
  // 4 CJK chars + 5 Latin chars -> 4 + ceil(5 / 4) = 6 tokens
  assert_eq(@moondedup.estimate_tokens("你好世界 hello"), 6)
  // Single non-whitespace ASCII char -> ceil(1 / 4) = 1 token
  assert_eq(@moondedup.estimate_tokens("a"), 1)
  // Exactly 4 non-whitespace ASCII chars -> 1 token; 5 -> 2 tokens
  assert_eq(@moondedup.estimate_tokens("abcd"), 1)
  assert_eq(@moondedup.estimate_tokens("abcde"), 2)
}

///|
test "classify_language distinguishes zh, en, mixed, and other" {
  assert_eq(
    @moondedup.classify_language(
      "大语言模型预训练语料去重是提升训练效率的关键步骤。",
    ).tag(),
    "zh",
  )
  // Chinese text containing a short English acronym (24 Han, 3 Latin -> 24/27 = 88.9% >= 80%)
  assert_eq(
    @moondedup.classify_language(
      "大语言模型预训练阶段常用高效的在线去重引擎来处理海量语料和LLM文档。",
    ).tag(),
    "zh",
  )
  assert_eq(
    @moondedup.classify_language(
      "Large language models benefit substantially from deduplicated pretraining datasets.",
    ).tag(),
    "en",
  )
  // Bilingual mixed text (roughly 50/50 Han vs Latin letters)
  assert_eq(
    @moondedup.classify_language(
      "MoonBit 高性能去重引擎 deduplication pipeline",
    ).tag(),
    "mixed",
  )
  // Symbols / digits / empty -> Other
  assert_eq(
    @moondedup.classify_language("1234567890 !@#$%^&*()").tag(),
    "other",
  )
  assert_eq(@moondedup.classify_language("   ").tag(), "other")
}

///|
test "DedupReport tracks accurate token savings and language ratios in JSON" {
  let en1 = "Large language models require clean deduplicated datasets for efficient training and strong generalization."
  let en1_dup = "Large language models require clean deduplicated datasets for efficient training and strong generalization."
  let zh1 = "大语言模型预训练语料去重能够有效降低过拟合风险并显著节省算力与训练成本。"
  let mixed1 = "MoonBit 高性能语料去重引擎 supports MinHash LSH and streaming deduplication."
  let other1 = "1234567890 !!! ??? 9876543210"
  let docs = [en1, en1_dup, zh1, mixed1, other1]

  let cfg : @moondedup.DedupConfig = {
    ..@moondedup.DedupConfig::default(),
    mode: Hybrid,
    threshold: 0.8,
  }
  let res = @moondedup.dedup_texts(docs, config=cfg)
  let rep = res.report

  let t_en1 = @moondedup.estimate_tokens(en1).to_int64()
  let t_zh1 = @moondedup.estimate_tokens(zh1).to_int64()
  let t_mixed1 = @moondedup.estimate_tokens(mixed1).to_int64()
  let t_other1 = @moondedup.estimate_tokens(other1).to_int64()
  let expected_total = t_en1 + t_en1 + t_zh1 + t_mixed1 + t_other1
  let expected_kept = t_en1 + t_zh1 + t_mixed1 + t_other1
  let expected_saved = t_en1

  assert_eq(rep.total_docs, 5)
  assert_eq(rep.kept_docs, 4)
  assert_eq(rep.estimated_tokens_total, expected_total)
  assert_eq(rep.estimated_tokens_kept, expected_kept)
  assert_eq(rep.estimated_tokens_saved, expected_saved)
  let expected_ratio = expected_saved.to_double() / expected_total.to_double()
  assert_true((rep.token_save_ratio() - expected_ratio).abs() < 1.0e-12)

  assert_eq(rep.language_counts.zh, 1)
  assert_eq(rep.language_counts.en, 2)
  assert_eq(rep.language_counts.mixed, 1)
  assert_eq(rep.language_counts.other, 1)
  assert_eq(rep.language_counts.total(), 5)

  // Verify serialized JSON fields exist and match exact expected values
  let j = rep.to_json()
  match j {
    Object(map) => {
      assert_eq(
        map.get("estimated_tokens_total"),
        Some(Json::number(expected_total.to_double())),
      )
      assert_eq(
        map.get("estimated_tokens_kept"),
        Some(Json::number(expected_kept.to_double())),
      )
      assert_eq(
        map.get("estimated_tokens_saved"),
        Some(Json::number(expected_saved.to_double())),
      )
      match map.get("language_counts") {
        Some(Object(lc)) => {
          assert_eq(lc.get("zh"), Some(Json::number(1.0)))
          assert_eq(lc.get("en"), Some(Json::number(2.0)))
          assert_eq(lc.get("mixed"), Some(Json::number(1.0)))
          assert_eq(lc.get("other"), Some(Json::number(1.0)))
        }
        _ => abort("expected language_counts object in report JSON")
      }
      match map.get("language_ratios") {
        Some(Object(lr)) => {
          assert_eq(lr.get("zh"), Some(Json::number(0.2)))
          assert_eq(lr.get("en"), Some(Json::number(0.4)))
          assert_eq(lr.get("mixed"), Some(Json::number(0.2)))
          assert_eq(lr.get("other"), Some(Json::number(0.2)))
        }
        _ => abort("expected language_ratios object in report JSON")
      }
    }
    _ => abort("expected report JSON object")
  }
}

///|
test "StreamingEngine::ingest_online deduplicates single-pass with clusters, token stats, and index export" {
  let cfg : @moondedup.DedupConfig = {
    ..@moondedup.DedupConfig::default(),
    mode: Hybrid,
    threshold: 0.7,
  }
  let engine = @moondedup.StreamingEngine::new(config=cfg, retain_for_save=true)

  let d0 = "Large language models require high quality deduplicated pretraining datasets to prevent memorization and improve generalization across reasoning benchmarks."
  let d1 = "Large language models require high quality deduplicated pretraining datasets to prevent memorization and improve generalization across reasoning benchmarks."
  let d2 = "Large language models require high quality deduplicated pretraining datasets to prevent memorization and improve generalization across coding benchmarks."
  let d3 = "大语言模型在预训练阶段进行流式去重能够大幅减少重复训练并提高收敛速度。"

  let dec0 = engine.ingest_online(d0)
  let dec1 = engine.ingest_online(d1)
  let dec2 = engine.ingest_online(d2)
  let dec3 = engine.ingest_online(d3)

  assert_eq(dec0, { doc_id: 0, keep: true, drop_reason: "", })
  assert_eq(dec1, { doc_id: 1, keep: false, drop_reason: "exact_dup", })
  assert_eq(dec2, { doc_id: 2, keep: false, drop_reason: "near_dup:minhash", })
  assert_eq(dec3, { doc_id: 3, keep: true, drop_reason: "", })

  let res = engine.finalize()
  assert_eq(res.keep_mask, [true, false, false, true])
  assert_eq(res.report.total_docs, 4)
  assert_eq(res.report.kept_docs, 2)
  assert_eq(res.report.dropped_exact, 1)
  assert_eq(res.report.dropped_near, 1)
  assert_eq(res.report.exact_clusters, 1)
  assert_eq(res.report.near_clusters, 1)
  assert_eq(res.report.language_counts.en, 3)
  assert_eq(res.report.language_counts.zh, 1)
  assert_eq(
    res.report.estimated_tokens_saved,
    @moondedup.estimate_tokens(d1).to_int64() +
    @moondedup.estimate_tokens(d2).to_int64(),
  )

  // Verify index exported from online single-pass run catches historical duplicates in next batch
  let saved = engine.export_index(res)
  assert_eq(saved.doc_count(), 2)
  let next_engine = @moondedup.StreamingEngine::with_index(saved, config=cfg)
  let next_dup = next_engine.ingest_online(d3)
  assert_eq(next_dup.keep, false)
  assert_eq(next_dup.drop_reason, "historical_exact")
}
