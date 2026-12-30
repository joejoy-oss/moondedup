///|
test "incremental index roundtrip detects cross-batch exact and near duplicates with rolling merge" {
  let cfg : @moondedup.DedupConfig = {
    ..@moondedup.DedupConfig::default(),
    mode: Hybrid,
    threshold: 0.7,
    num_perm: 128,
    ngram: 4,
    verify_jaccard: true,
  }

  // Batch 1: index initial corpus
  let batch1 = [
    "Large language model pretraining relies on aggressive corpus deduplication to reduce memorization and improve downstream generalization.",
    "在人工智能基础设施建设中，流式语料清洗和近似去重工具能够显著减少分布式训练的显存和算力浪费，提升模型收敛速度。",
  ]
  let eng1 = @moondedup.StreamingEngine::new(config=cfg, retain_for_save=true)
  for d in batch1 {
    ignore(eng1.ingest(d))
  }
  let res1 = eng1.finalize()
  assert_eq(res1.report.kept_docs, 2)

  // Serialize to binary bytes and reload
  let idx1_bytes = eng1.export_index(res1).to_bytes()
  let loaded1 = @moondedup.DedupIndex::from_bytes(idx1_bytes[:])
  assert_eq(loaded1.doc_count(), 2)

  // Batch 2: contains 1 exact dup of batch1[0], 1 near dup of batch1[1], 1 new unique doc + its within-batch dup, 1 unrelated doc
  let batch2 = [
    // 0: exact duplicate of batch1[0] (different casing/punctuation)
    "LARGE language model pretraining relies on aggressive corpus deduplication, to reduce memorization and improve downstream generalization!!",
    // 1: near duplicate of batch1[1] (ZH minor edit)
     "在人工智能基础设施建设中，流式语料清洗和近似去重工具能够显著减少分布式训练的显存和算力浪费，加快模型收敛速度。",
    // 2: new unique EN doc
     "PostgreSQL uses multiversion concurrency control to provide snapshot isolation for concurrent analytical and transactional workloads.",
    // 3: within-batch exact duplicate of doc 2
     "PostgreSQL uses multiversion concurrency control to provide snapshot isolation for concurrent analytical and transactional workloads.",
    // 4: another unrelated clean doc
     "WebAssembly garbage collection enables compact, portable language runtimes across browser and edge environments.",
  ]
  let eng2 = @moondedup.StreamingEngine::with_index(
    loaded1,
    config=cfg,
    retain_for_save=true,
  )
  for d in batch2 {
    ignore(eng2.ingest(d))
  }
  let res2 = eng2.finalize()
  assert_eq(res2.report.total_docs, 5)
  assert_eq(res2.report.kept_docs, 2)
  assert_eq(res2.report.dropped_historical_exact, 1)
  assert_eq(res2.report.dropped_historical_near, 1)
  assert_eq(res2.report.dropped_exact, 1)
  assert_eq(res2.report.dropped_near, 0)
  assert_eq(res2.drop_reasons[0], "historical_exact")
  assert_eq(res2.drop_reasons[1], "historical_near:minhash")
  assert_eq(res2.drop_reasons[2], "")
  assert_eq(res2.drop_reasons[3], "exact_dup")
  assert_eq(res2.drop_reasons[4], "")
  let json_str = res2.report.to_json().stringify()
  assert_true(json_str.contains("\"dropped_historical\":2"))
  assert_true(json_str.contains("\"dropped_historical_exact\":1"))
  assert_true(json_str.contains("\"dropped_historical_near\":1"))

  // Rolling merge: save merged index (2 + 2 = 4 docs) and verify Batch 3 catches Batch 2 docs too
  let idx2_bytes = eng2.export_index(res2).to_bytes()
  let loaded2 = @moondedup.DedupIndex::from_bytes(idx2_bytes[:])
  assert_eq(loaded2.doc_count(), 4)

  let eng3 = @moondedup.StreamingEngine::with_index(loaded2, config=cfg)
  ignore(
    eng3.ingest(
      "PostgreSQL uses multiversion concurrency control to provide snapshot isolation for concurrent analytical and transactional workloads.",
    ),
  )
  ignore(
    eng3.ingest(
      "Completely novel document discussing distributed Raft consensus logs and leader election timeouts.",
    ),
  )
  let res3 = eng3.finalize()
  assert_eq(res3.report.kept_docs, 1)
  assert_eq(res3.report.dropped_historical_exact, 1)
  assert_true(!res3.keep_mask[0])
  assert_true(res3.keep_mask[1])
}

///|
test "incremental index rejects parameter mismatches on load" {
  let cfg1 : @moondedup.DedupConfig = {
    ..@moondedup.DedupConfig::default(),
    mode: Hybrid,
    threshold: 0.8,
    num_perm: 128,
    ngram: 5,
  }
  let eng1 = @moondedup.StreamingEngine::new(config=cfg1, retain_for_save=true)
  ignore(
    eng1.ingest(
      "Sample document used to persist an incremental index with strict parameter metadata.",
    ),
  )
  let res1 = eng1.finalize()
  let loaded = @moondedup.DedupIndex::from_bytes(
    eng1.export_index(res1).to_bytes()[:],
  )

  // Mode mismatch
  try
    @moondedup.StreamingEngine::with_index(loaded, config={
      ..cfg1,
      mode: Exact,
    })
  catch {
    @moondedup.IndexError::ConfigMismatch(_) => ()
    _ => fail("expected ConfigMismatch on mode change")
  } noraise {
    _ => fail("expected mode mismatch to fail")
  }

  // Threshold mismatch
  try
    @moondedup.StreamingEngine::with_index(loaded, config={
      ..cfg1,
      threshold: 0.6,
    })
  catch {
    @moondedup.IndexError::ConfigMismatch(_) => ()
    _ => fail("expected ConfigMismatch on threshold change")
  } noraise {
    _ => fail("expected threshold mismatch to fail")
  }

  // ngram mismatch
  try
    @moondedup.StreamingEngine::with_index(loaded, config={ ..cfg1, ngram: 3, })
  catch {
    @moondedup.IndexError::ConfigMismatch(_) => ()
    _ => fail("expected ConfigMismatch on ngram change")
  } noraise {
    _ => fail("expected ngram mismatch to fail")
  }

  // num_perm mismatch
  try
    @moondedup.StreamingEngine::with_index(loaded, config={
      ..cfg1,
      num_perm: 64,
    })
  catch {
    @moondedup.IndexError::ConfigMismatch(_) => ()
    _ => fail("expected ConfigMismatch on num_perm change")
  } noraise {
    _ => fail("expected num_perm mismatch to fail")
  }
}

///|
test "incremental index rejects bad magic, unsupported version, truncation, and CRC32 corruption" {
  let cfg = @moondedup.DedupConfig::default()
  let eng = @moondedup.StreamingEngine::new(config=cfg, retain_for_save=true)
  ignore(
    eng.ingest("Integrity check document for binary index format verification."),
  )
  let res = eng.finalize()
  let raw = eng.export_index(res).to_bytes()

  // 1. Bad magic
  let bad_magic = raw.to_array()
  bad_magic[0] = b'X'
  try @moondedup.DedupIndex::from_bytes(Bytes::from_array(bad_magic)[:]) catch {
    @moondedup.IndexError::InvalidMagic(_) => ()
    _ => fail("expected InvalidMagic")
  } noraise {
    _ => fail("expected bad magic to fail")
  }

  // 2. Unsupported version
  let bad_ver = raw.to_array()
  bad_ver[8] = b'\x63' // version 99
  try @moondedup.DedupIndex::from_bytes(Bytes::from_array(bad_ver)[:]) catch {
    @moondedup.IndexError::UnsupportedVersion(found=99U, supported=1U) => ()
    _ => fail("expected UnsupportedVersion")
  } noraise {
    _ => fail("expected bad version to fail")
  }

  // 3. Corrupted payload byte -> CrcMismatch
  let bad_crc = raw.to_array()
  let mid = bad_crc.length() - 10
  bad_crc[mid] = (bad_crc[mid].to_int() ^ 0x01).to_byte()
  try @moondedup.DedupIndex::from_bytes(Bytes::from_array(bad_crc)[:]) catch {
    @moondedup.IndexError::CrcMismatch(..) => ()
    _ => fail("expected CrcMismatch")
  } noraise {
    _ => fail("expected CRC corruption to fail")
  }

  // 4. Truncated file
  try @moondedup.DedupIndex::from_bytes(raw[:20]) catch {
    @moondedup.IndexError::Truncated(_) => ()
    _ => fail("expected Truncated")
  } noraise {
    _ => fail("expected truncated index to fail")
  }
}

///|
test "incremental index works for ExactBloom and SimHash modes" {
  let bloom_cfg : @moondedup.DedupConfig = {
    ..@moondedup.DedupConfig::default(),
    mode: ExactBloom(expected_items=1000, fpr=0.001),
  }
  let be1 = @moondedup.StreamingEngine::new(
    config=bloom_cfg,
    retain_for_save=true,
  )
  ignore(be1.ingest("Alpha beta gamma delta epsilon zeta eta theta."))
  let br1 = be1.finalize()
  let b_loaded = @moondedup.DedupIndex::from_bytes(
    be1.export_index(br1).to_bytes()[:],
  )
  let be2 = @moondedup.StreamingEngine::with_index(b_loaded, config=bloom_cfg)
  ignore(be2.ingest("Alpha beta gamma delta epsilon zeta eta theta."))
  ignore(be2.ingest("Brand new unique sentence not in batch one."))
  let br2 = be2.finalize()
  assert_eq(br2.report.kept_docs, 1)
  assert_eq(br2.report.dropped_historical_exact, 1)

  let sim_cfg : @moondedup.DedupConfig = {
    ..@moondedup.DedupConfig::default(),
    mode: SimHash(max_hamming=3),
    ngram: 4,
  }
  let se1 = @moondedup.StreamingEngine::new(
    config=sim_cfg,
    retain_for_save=true,
  )
  ignore(
    se1.ingest(
      "Distributed GPU clusters train foundation models using tensor and pipeline parallelism across high-speed interconnects.",
    ),
  )
  let sr1 = se1.finalize()
  let s_loaded = @moondedup.DedupIndex::from_bytes(
    se1.export_index(sr1).to_bytes()[:],
  )
  let se2 = @moondedup.StreamingEngine::with_index(s_loaded, config=sim_cfg)
  ignore(
    se2.ingest(
      "Distributed GPU clusters train foundation models using tensor and pipeline parallelism across high-speed interconnects.",
    ),
  )
  ignore(
    se2.ingest(
      "SQLite stores B-tree database pages inside a single portable file with write-ahead logging.",
    ),
  )
  let sr2 = se2.finalize()
  assert_eq(sr2.report.kept_docs, 1)
  assert_eq(sr2.report.dropped_historical_near, 1)
}
