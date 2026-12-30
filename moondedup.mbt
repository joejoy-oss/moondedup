///|
/// Deduplication strategy mode.
#derive(Eq, Debug)
pub(all) enum DedupMode {
  /// Exact 128-bit content hash deduplication.
  Exact
  /// Fixed-memory Bloom Filter exact deduplication.
  ExactBloom(expected_items~ : Int32, fpr~ : Double)
  /// MinHash + LSH + Union-Find near-duplicate clustering.
  MinHash
  /// 64-bit SimHash + pigeonhole multi-band index (`max_hamming` in 0..=7).
  SimHash(max_hamming~ : Int32)
  /// Production two-stage pipeline: exact 128-bit dedup followed by MinHash-LSH.
  Hybrid
}

///|
/// Survivor selection rule within a duplicate cluster.
#derive(Eq, Debug)
pub(all) enum KeepPolicy {
  /// Keep the earliest document in input order.
  First
  /// Keep the longest document (by character length).
  Longest
  /// Keep the document with the highest heuristic quality score.
  HighestQuality
}

///|
/// End-to-end configuration for `StreamingEngine` and `dedup_texts`.
#derive(Eq, Debug)
pub(all) struct DedupConfig {
  mode : DedupMode
  threshold : Double
  num_perm : Int32
  ngram : Int32
  verify_jaccard : Bool
  seed : UInt64
  normalize : Bool
  quality_filter : Bool
  quality_config : @quality.QualityConfig
  keep_policy : KeepPolicy
}

///|
/// Production defaults: Hybrid (Exact + MinHash-LSH), Jaccard threshold 0.8,
/// 128 permutations, 5-gram hybrid CJK/EN shingles, signature Jaccard verification on.
pub fn DedupConfig::default() -> DedupConfig {
  {
    mode: Hybrid,
    threshold: 0.8,
    num_perm: 128,
    ngram: 5,
    verify_jaccard: true,
    seed: 42UL,
    normalize: true,
    quality_filter: false,
    quality_config: @quality.QualityConfig::default(),
    keep_policy: First,
  }
}

///|
/// A resolved duplicate cluster identifying the kept survivor and all dropped member IDs.
#derive(Eq, Debug)
pub(all) struct DuplicateCluster {
  cluster_id : Int32
  kept_doc : Int32
  dropped_docs : Array[Int32]
  kind : String
}

///|
/// Convert a `DuplicateCluster` to JSON for audit logging (`clusters.jsonl`).
pub fn DuplicateCluster::to_json(self : DuplicateCluster) -> Json {
  let dropped : Array[Json] = []
  for id in self.dropped_docs {
    dropped.push(Json::number(id.to_double()))
  }
  Json::object({
    "cluster_id": Json::number(self.cluster_id.to_double()),
    "kind": Json::string(self.kind),
    "kept_doc": Json::number(self.kept_doc.to_double()),
    "dropped_docs": Json::array(dropped),
    "size": Json::number((self.dropped_docs.length() + 1).to_double()),
  })
}

///|
/// Summary statistics produced after deduplicating a corpus.
#derive(Eq, Debug)
pub(all) struct DedupReport {
  total_docs : Int32
  kept_docs : Int32
  dropped_quality : Int32
  dropped_decontaminated : Int32
  dropped_historical_exact : Int32
  dropped_historical_near : Int32
  dropped_exact : Int32
  dropped_near : Int32
  cluster_count : Int32
  exact_clusters : Int32
  near_clusters : Int32
  bands : Int32
  rows : Int32
  quality_rejects : Map[String, Int32]
  estimated_tokens_total : Int64
  estimated_tokens_kept : Int64
  estimated_tokens_saved : Int64
  language_counts : LanguageStats
}

///|
/// Deduplication ratio `(total - kept) / total`.
pub fn DedupReport::drop_ratio(self : DedupReport) -> Double {
  if self.total_docs == 0 {
    0.0
  } else {
    (self.total_docs - self.kept_docs).to_double() / self.total_docs.to_double()
  }
}

///|
/// Fraction of estimated tokens removed by deduplication & filtering (`saved / total`).
pub fn DedupReport::token_save_ratio(self : DedupReport) -> Double {
  if self.estimated_tokens_total == 0L {
    0.0
  } else {
    self.estimated_tokens_saved.to_double() /
    self.estimated_tokens_total.to_double()
  }
}

///|
/// Serialize `DedupReport` to structured JSON for CI/audit pipelines.
pub fn DedupReport::to_json(self : DedupReport) -> Json {
  let rejects_obj : Map[String, Json] = Map([])
  self.quality_rejects.each(fn(k, v) {
    rejects_obj[k] = Json::number(v.to_double())
  })
  let dropped_historical = self.dropped_historical_exact +
    self.dropped_historical_near
  Json::object({
    "total_docs": Json::number(self.total_docs.to_double()),
    "kept_docs": Json::number(self.kept_docs.to_double()),
    "dropped_total": Json::number(
      (self.total_docs - self.kept_docs).to_double(),
    ),
    "drop_ratio": Json::number(self.drop_ratio()),
    "dropped_quality": Json::number(self.dropped_quality.to_double()),
    "dropped_decontaminated": Json::number(
      self.dropped_decontaminated.to_double(),
    ),
    "dropped_historical": Json::number(dropped_historical.to_double()),
    "dropped_historical_exact": Json::number(
      self.dropped_historical_exact.to_double(),
    ),
    "dropped_historical_near": Json::number(
      self.dropped_historical_near.to_double(),
    ),
    "dropped_exact": Json::number(self.dropped_exact.to_double()),
    "dropped_near": Json::number(self.dropped_near.to_double()),
    "cluster_count": Json::number(self.cluster_count.to_double()),
    "exact_clusters": Json::number(self.exact_clusters.to_double()),
    "near_clusters": Json::number(self.near_clusters.to_double()),
    "lsh_bands": Json::number(self.bands.to_double()),
    "lsh_rows": Json::number(self.rows.to_double()),
    "quality_rejects": Json::object(rejects_obj),
    "estimated_tokens_total": Json::number(
      self.estimated_tokens_total.to_double(),
    ),
    "estimated_tokens_kept": Json::number(
      self.estimated_tokens_kept.to_double(),
    ),
    "estimated_tokens_saved": Json::number(
      self.estimated_tokens_saved.to_double(),
    ),
    "estimated_token_save_ratio": Json::number(self.token_save_ratio()),
    "language_counts": self.language_counts.to_counts_json(),
    "language_ratios": self.language_counts.to_ratios_json(),
  })
}

///|
/// Immediate keep/drop decision returned by `StreamingEngine::ingest_online`
/// in single-pass streaming mode (e.g., for non-rereadable `stdin`).
#derive(Eq, Debug)
pub(all) struct OnlineDecision {
  doc_id : Int32
  keep : Bool
  drop_reason : String
}

///|
/// Complete deduplication output: compact `keep_mask` (1 bool per doc),
/// per-doc drop reasons, resolved duplicate clusters, and summary report.
#derive(Eq, Debug)
pub(all) struct DedupResult {
  keep_mask : Array[Bool]
  drop_reasons : Array[String]
  clusters : Array[DuplicateCluster]
  report : DedupReport
}

///|
struct DocMeta {
  char_len : Int32
  quality_score : Double
  estimated_tokens : Int32
}

///|
/// Sans-IO streaming deduplication indexer.
/// Processes documents one by one without retaining raw document text in RAM:
/// - Two-pass mode (`ingest` -> `finalize`): supports all `KeepPolicy` modes (`First`, `Longest`, `HighestQuality`).
/// - Single-pass online mode (`ingest_online` -> `finalize`): emits immediate keep/drop decisions for non-rereadable streams like `stdin` under `KeepPolicy::First`.
pub struct StreamingEngine {
  config : DedupConfig
  params : @minhash.MinHashParams
  hasher : @minhash.MinHasher
  lsh : @minhash.LshIndex?
  sim_index : @simhash.SimHashIndex?
  bloom : @hash.BloomFilter?
  decontaminator : DecontaminationIndex?
  base_index : DedupIndex?
  exact_map : @hashmap.HashMap[(UInt64, UInt64), Array[Int32]]
  exact_keys_order : Array[(UInt64, UInt64)]
  near_to_orig : Array[Int32]
  near_to_exact_key : Array[(UInt64, UInt64)?]
  online_near_groups : @hashmap.HashMap[Int32, Array[Int32]]
  online_near_reps_order : Array[Int32]
  metas : Array[DocMeta]
  keep_mask : Array[Bool]
  drop_reasons : Array[String]
  quality_rejects : Map[String, Int32]
  mut online_mode : Bool
  mut total_docs : Int32
  mut dropped_quality : Int32
  mut dropped_decontaminated : Int32
  mut dropped_historical_exact : Int32
  mut dropped_historical_near : Int32
  mut dropped_exact : Int32
  mut dropped_near : Int32
  mut estimated_tokens_total : Int64
  mut lang_zh : Int32
  mut lang_en : Int32
  mut lang_mixed : Int32
  mut lang_other : Int32
}

///|
fn build_streaming_engine(
  config : DedupConfig,
  decontaminator : DecontaminationIndex?,
  base_index : DedupIndex?,
  retain_for_save : Bool,
) -> StreamingEngine {
  let (fp_w, fn_w) = if config.verify_jaccard { (0.2, 0.8) } else { (0.5, 0.5) }
  let params = @minhash.MinHashParams::from_threshold(
    config.threshold,
    num_perm=config.num_perm,
    fp_weight=fp_w,
    fn_weight=fn_w,
  )
  let hasher = @minhash.MinHasher::new(params, seed=config.seed)
  let lsh = match config.mode {
    MinHash | Hybrid =>
      Some(
        @minhash.LshIndex::new(
          params,
          store_signatures=config.verify_jaccard || retain_for_save,
        ),
      )
    _ => None
  }
  let sim_index = match config.mode {
    SimHash(max_hamming~) => Some(@simhash.SimHashIndex::new(max_hamming~))
    _ => None
  }
  let bloom = match config.mode {
    ExactBloom(expected_items~, fpr~) =>
      match base_index {
        Some(hist) =>
          match hist.bloom {
            Some(bf) => Some(bf.clone())
            None =>
              Some(
                @hash.BloomFilter::new(expected_items, false_positive_rate=fpr),
              )
          }
        None =>
          Some(@hash.BloomFilter::new(expected_items, false_positive_rate=fpr))
      }
    _ => None
  }
  {
    config,
    params,
    hasher,
    lsh,
    sim_index,
    bloom,
    decontaminator,
    base_index,
    exact_map: @hashmap.HashMap([]),
    exact_keys_order: [],
    near_to_orig: [],
    near_to_exact_key: [],
    online_near_groups: @hashmap.HashMap([]),
    online_near_reps_order: [],
    metas: [],
    keep_mask: [],
    drop_reasons: [],
    quality_rejects: Map([]),
    online_mode: false,
    total_docs: 0,
    dropped_quality: 0,
    dropped_decontaminated: 0,
    dropped_historical_exact: 0,
    dropped_historical_near: 0,
    dropped_exact: 0,
    dropped_near: 0,
    estimated_tokens_total: 0L,
    lang_zh: 0,
    lang_en: 0,
    lang_mixed: 0,
    lang_other: 0,
  }
}

///|
/// Initialize a `StreamingEngine` from `DedupConfig` and an optional `DecontaminationIndex`.
pub fn StreamingEngine::new(
  config~ : DedupConfig = DedupConfig::default(),
  decontaminator~ : DecontaminationIndex? = None,
  retain_for_save~ : Bool = false,
) -> StreamingEngine {
  build_streaming_engine(config, decontaminator, None, retain_for_save)
}

///|
/// Initialize a `StreamingEngine` against a persisted historical `DedupIndex`.
/// Strictly validates that `base_index` parameters match `config` before accepting any input.
pub fn StreamingEngine::with_index(
  base_index : DedupIndex,
  config~ : DedupConfig = DedupConfig::default(),
  decontaminator~ : DecontaminationIndex? = None,
  retain_for_save~ : Bool = false,
) -> StreamingEngine raise IndexError {
  base_index.validate_against(config)
  build_streaming_engine(
    config,
    decontaminator,
    Some(base_index),
    retain_for_save,
  )
}

///|
fn StreamingEngine::record_language(
  self : StreamingEngine,
  lang : DocLanguage,
) -> Unit {
  match lang {
    Zh => self.lang_zh += 1
    En => self.lang_en += 1
    Mixed => self.lang_mixed += 1
    Other => self.lang_other += 1
  }
}

///|
/// Record an external parse/schema failure (e.g. invalid JSON or invalid ChatML)
/// at the next sequential document slot without indexing it.
pub fn StreamingEngine::ingest_rejected(
  self : StreamingEngine,
  tag : String,
) -> Int32 {
  let doc_id = self.total_docs
  self.total_docs += 1
  self.lang_other += 1
  self.metas.push({ char_len: 0, quality_score: 0.0, estimated_tokens: 0, })
  self.keep_mask.push(false)
  self.drop_reasons.push("quality:" + tag)
  self.dropped_quality += 1
  let prev = match self.quality_rejects.get(tag) {
    Some(v) => v
    None => 0
  }
  self.quality_rejects[tag] = prev + 1
  doc_id
}

///|
/// Ingest a single document in Pass 1. Raw text is discarded immediately after
/// extracting its compact fingerprint/signature. Returns the assigned `doc_id`.
pub fn StreamingEngine::ingest(self : StreamingEngine, text : String) -> Int32 {
  let doc_id = self.total_docs
  self.total_docs += 1

  let est_tokens = estimate_tokens(text)
  self.estimated_tokens_total += est_tokens.to_int64()
  self.record_language(classify_language(text))

  let eval = @quality.evaluate_text(text, config=self.config.quality_config)
  self.metas.push({
    char_len: text.length(),
    quality_score: eval.score,
    estimated_tokens: est_tokens,
  })
  self.keep_mask.push(true)
  self.drop_reasons.push("")

  if self.config.quality_filter && !eval.passed {
    self.keep_mask[doc_id] = false
    let tag = match eval.reject {
      Some(r) => r.tag()
      None => "quality_rejected"
    }
    self.drop_reasons[doc_id] = "quality:" + tag
    self.dropped_quality += 1
    let prev = match self.quality_rejects.get(tag) {
      Some(v) => v
      None => 0
    }
    self.quality_rejects[tag] = prev + 1
    return doc_id
  }

  let norm_text = if self.config.normalize {
    @shingle.normalize_text(text)
  } else {
    text
  }
  let exact_key = @hash.hash128_string(norm_text)

  // Benchmark decontamination check (runs before dedup indexing so contaminated
  // documents are strictly removed and never pollute duplicate clusters).
  match self.decontaminator {
    Some(decontam) =>
      match decontam.check_with_key(text, exact_key) {
        Some(ref_id) => {
          self.keep_mask[doc_id] = false
          self.drop_reasons[doc_id] = "decontaminated:ref=" + ref_id.to_string()
          self.dropped_decontaminated += 1
          return doc_id
        }
        None => ()
      }
    None => ()
  }

  match self.config.mode {
    ExactBloom(..) => {
      match self.base_index {
        Some(hist) =>
          if hist.contains_bloom(exact_key) {
            self.keep_mask[doc_id] = false
            self.drop_reasons[doc_id] = "historical_exact"
            self.dropped_historical_exact += 1
            return doc_id
          }
        None => ()
      }
      match self.bloom {
        Some(bf) =>
          if bf.insert_and_check_hash(exact_key.0, exact_key.1) {
            self.keep_mask[doc_id] = false
            self.drop_reasons[doc_id] = "exact_bloom"
            self.dropped_exact += 1
          }
        None => ()
      }
    }
    Exact => {
      match self.base_index {
        Some(hist) =>
          if hist.contains_exact(exact_key) {
            self.keep_mask[doc_id] = false
            self.drop_reasons[doc_id] = "historical_exact"
            self.dropped_historical_exact += 1
            return doc_id
          }
        None => ()
      }
      match self.exact_map.get(exact_key) {
        Some(group) => group.push(doc_id)
        None => {
          self.exact_map.set(exact_key, [doc_id])
          self.exact_keys_order.push(exact_key)
        }
      }
    }
    MinHash =>
      match self.lsh {
        Some(index) => {
          let shingles = @shingle.shingle_hashes(
            text,
            ngram=self.config.ngram,
            normalize=self.config.normalize,
          )
          let sig = self.hasher.signature(shingles)
          match self.base_index {
            Some(hist) =>
              if hist.matches_minhash(sig) {
                self.keep_mask[doc_id] = false
                self.drop_reasons[doc_id] = "historical_near:minhash"
                self.dropped_historical_near += 1
                return doc_id
              }
            None => ()
          }
          ignore(index.insert(sig))
          self.near_to_orig.push(doc_id)
          self.near_to_exact_key.push(None)
        }
        None => ()
      }
    Hybrid => {
      match self.base_index {
        Some(hist) =>
          if hist.contains_exact(exact_key) {
            self.keep_mask[doc_id] = false
            self.drop_reasons[doc_id] = "historical_exact"
            self.dropped_historical_exact += 1
            return doc_id
          }
        None => ()
      }
      match self.exact_map.get(exact_key) {
        Some(group) => {
          group.push(doc_id)
          return doc_id
        }
        None => ()
      }
      match self.lsh {
        Some(index) => {
          let shingles = @shingle.shingle_hashes(
            text,
            ngram=self.config.ngram,
            normalize=self.config.normalize,
          )
          let sig = self.hasher.signature(shingles)
          match self.base_index {
            Some(hist) =>
              if hist.matches_minhash(sig) {
                self.keep_mask[doc_id] = false
                self.drop_reasons[doc_id] = "historical_near:minhash"
                self.dropped_historical_near += 1
                return doc_id
              }
            None => ()
          }
          self.exact_map.set(exact_key, [doc_id])
          self.exact_keys_order.push(exact_key)
          ignore(index.insert(sig))
          self.near_to_orig.push(doc_id)
          self.near_to_exact_key.push(Some(exact_key))
        }
        None => ()
      }
    }
    SimHash(..) =>
      match self.sim_index {
        Some(index) => {
          let shingles = @shingle.shingle_hashes(
            text,
            ngram=self.config.ngram,
            normalize=self.config.normalize,
          )
          let fp = @simhash.simhash64(shingles)
          match self.base_index {
            Some(hist) =>
              if hist.matches_simhash(fp) {
                self.keep_mask[doc_id] = false
                self.drop_reasons[doc_id] = "historical_near:simhash"
                self.dropped_historical_near += 1
                return doc_id
              }
            None => ()
          }
          ignore(index.insert(fp))
          self.near_to_orig.push(doc_id)
          self.near_to_exact_key.push(None)
        }
        None => ()
      }
  }

  doc_id
}

///|
fn StreamingEngine::record_online_near_dup(
  self : StreamingEngine,
  rep_orig : Int32,
  doc_id : Int32,
) -> Unit {
  match self.online_near_groups.get(rep_orig) {
    Some(group) => group.push(doc_id)
    None => {
      self.online_near_groups.set(rep_orig, [doc_id])
      self.online_near_reps_order.push(rep_orig)
    }
  }
}

///|
fn StreamingEngine::find_online_lsh_match(
  self : StreamingEngine,
  index : @minhash.LshIndex,
  sig : @minhash.MinHashSignature,
) -> Int32? {
  let cands = index.query_candidates(sig)
  for local_id in cands {
    let matched = if self.config.verify_jaccard {
      match index.signature_at(local_id) {
        Some(csig) => sig.jaccard(csig) >= self.config.threshold
        None => true
      }
    } else {
      true
    }
    if matched {
      return Some(self.near_to_orig[local_id])
    }
  }
  None
}

///|
/// Single-pass online deduplication for non-rereadable streams (such as `stdin`).
/// Evaluates quality, decontamination, historical index, and within-stream exact/near
/// duplicates immediately on arrival under `KeepPolicy::First`, retaining only compact
/// hashes/signatures in memory (never raw document text).
pub fn StreamingEngine::ingest_online(
  self : StreamingEngine,
  text : String,
) -> OnlineDecision {
  self.online_mode = true
  let doc_id = self.total_docs
  self.total_docs += 1

  let est_tokens = estimate_tokens(text)
  self.estimated_tokens_total += est_tokens.to_int64()
  self.record_language(classify_language(text))

  let eval = @quality.evaluate_text(text, config=self.config.quality_config)
  self.metas.push({
    char_len: text.length(),
    quality_score: eval.score,
    estimated_tokens: est_tokens,
  })
  self.keep_mask.push(true)
  self.drop_reasons.push("")

  if self.config.quality_filter && !eval.passed {
    self.keep_mask[doc_id] = false
    let tag = match eval.reject {
      Some(r) => r.tag()
      None => "quality_rejected"
    }
    let reason = "quality:" + tag
    self.drop_reasons[doc_id] = reason
    self.dropped_quality += 1
    let prev = match self.quality_rejects.get(tag) {
      Some(v) => v
      None => 0
    }
    self.quality_rejects[tag] = prev + 1
    return { doc_id, keep: false, drop_reason: reason, }
  }

  let norm_text = if self.config.normalize {
    @shingle.normalize_text(text)
  } else {
    text
  }
  let exact_key = @hash.hash128_string(norm_text)

  match self.decontaminator {
    Some(decontam) =>
      match decontam.check_with_key(text, exact_key) {
        Some(ref_id) => {
          let reason = "decontaminated:ref=" + ref_id.to_string()
          self.keep_mask[doc_id] = false
          self.drop_reasons[doc_id] = reason
          self.dropped_decontaminated += 1
          return { doc_id, keep: false, drop_reason: reason, }
        }
        None => ()
      }
    None => ()
  }

  match self.config.mode {
    ExactBloom(..) => {
      match self.base_index {
        Some(hist) =>
          if hist.contains_bloom(exact_key) {
            self.keep_mask[doc_id] = false
            self.drop_reasons[doc_id] = "historical_exact"
            self.dropped_historical_exact += 1
            return { doc_id, keep: false, drop_reason: "historical_exact", }
          }
        None => ()
      }
      match self.bloom {
        Some(bf) =>
          if bf.insert_and_check_hash(exact_key.0, exact_key.1) {
            self.keep_mask[doc_id] = false
            self.drop_reasons[doc_id] = "exact_bloom"
            self.dropped_exact += 1
            return { doc_id, keep: false, drop_reason: "exact_bloom", }
          }
        None => ()
      }
    }
    Exact => {
      match self.base_index {
        Some(hist) =>
          if hist.contains_exact(exact_key) {
            self.keep_mask[doc_id] = false
            self.drop_reasons[doc_id] = "historical_exact"
            self.dropped_historical_exact += 1
            return { doc_id, keep: false, drop_reason: "historical_exact", }
          }
        None => ()
      }
      match self.exact_map.get(exact_key) {
        Some(group) => {
          group.push(doc_id)
          self.keep_mask[doc_id] = false
          self.drop_reasons[doc_id] = "exact_dup"
          self.dropped_exact += 1
          return { doc_id, keep: false, drop_reason: "exact_dup", }
        }
        None => {
          self.exact_map.set(exact_key, [doc_id])
          self.exact_keys_order.push(exact_key)
        }
      }
    }
    MinHash =>
      match self.lsh {
        Some(index) => {
          let shingles = @shingle.shingle_hashes(
            text,
            ngram=self.config.ngram,
            normalize=self.config.normalize,
          )
          let sig = self.hasher.signature(shingles)
          match self.base_index {
            Some(hist) =>
              if hist.matches_minhash(sig) {
                self.keep_mask[doc_id] = false
                self.drop_reasons[doc_id] = "historical_near:minhash"
                self.dropped_historical_near += 1
                return {
                  doc_id,
                  keep: false,
                  drop_reason: "historical_near:minhash",
                }
              }
            None => ()
          }
          match self.find_online_lsh_match(index, sig) {
            Some(rep_orig) => {
              self.record_online_near_dup(rep_orig, doc_id)
              self.keep_mask[doc_id] = false
              self.drop_reasons[doc_id] = "near_dup:minhash"
              self.dropped_near += 1
              return { doc_id, keep: false, drop_reason: "near_dup:minhash", }
            }
            None => {
              ignore(index.insert(sig))
              self.near_to_orig.push(doc_id)
              self.near_to_exact_key.push(None)
            }
          }
        }
        None => ()
      }
    Hybrid => {
      match self.base_index {
        Some(hist) =>
          if hist.contains_exact(exact_key) {
            self.keep_mask[doc_id] = false
            self.drop_reasons[doc_id] = "historical_exact"
            self.dropped_historical_exact += 1
            return { doc_id, keep: false, drop_reason: "historical_exact", }
          }
        None => ()
      }
      match self.exact_map.get(exact_key) {
        Some(group) => {
          group.push(doc_id)
          self.keep_mask[doc_id] = false
          self.drop_reasons[doc_id] = "exact_dup"
          self.dropped_exact += 1
          return { doc_id, keep: false, drop_reason: "exact_dup", }
        }
        None => ()
      }
      match self.lsh {
        Some(index) => {
          let shingles = @shingle.shingle_hashes(
            text,
            ngram=self.config.ngram,
            normalize=self.config.normalize,
          )
          let sig = self.hasher.signature(shingles)
          match self.base_index {
            Some(hist) =>
              if hist.matches_minhash(sig) {
                self.keep_mask[doc_id] = false
                self.drop_reasons[doc_id] = "historical_near:minhash"
                self.dropped_historical_near += 1
                return {
                  doc_id,
                  keep: false,
                  drop_reason: "historical_near:minhash",
                }
              }
            None => ()
          }
          match self.find_online_lsh_match(index, sig) {
            Some(rep_orig) => {
              self.record_online_near_dup(rep_orig, doc_id)
              self.keep_mask[doc_id] = false
              self.drop_reasons[doc_id] = "near_dup:minhash"
              self.dropped_near += 1
              return { doc_id, keep: false, drop_reason: "near_dup:minhash", }
            }
            None => {
              self.exact_map.set(exact_key, [doc_id])
              self.exact_keys_order.push(exact_key)
              ignore(index.insert(sig))
              self.near_to_orig.push(doc_id)
              self.near_to_exact_key.push(Some(exact_key))
            }
          }
        }
        None => ()
      }
    }
    SimHash(..) =>
      match self.sim_index {
        Some(index) => {
          let shingles = @shingle.shingle_hashes(
            text,
            ngram=self.config.ngram,
            normalize=self.config.normalize,
          )
          let fp = @simhash.simhash64(shingles)
          match self.base_index {
            Some(hist) =>
              if hist.matches_simhash(fp) {
                self.keep_mask[doc_id] = false
                self.drop_reasons[doc_id] = "historical_near:simhash"
                self.dropped_historical_near += 1
                return {
                  doc_id,
                  keep: false,
                  drop_reason: "historical_near:simhash",
                }
              }
            None => ()
          }
          let matches = index.query(fp)
          if matches.length() > 0 {
            let rep_orig = self.near_to_orig[matches[0]]
            self.record_online_near_dup(rep_orig, doc_id)
            self.keep_mask[doc_id] = false
            self.drop_reasons[doc_id] = "near_dup:simhash"
            self.dropped_near += 1
            return { doc_id, keep: false, drop_reason: "near_dup:simhash", }
          }
          ignore(index.insert(fp))
          self.near_to_orig.push(doc_id)
          self.near_to_exact_key.push(None)
        }
        None => ()
      }
  }

  { doc_id, keep: true, drop_reason: "", }
}

///|
fn StreamingEngine::pick_survivor(
  self : StreamingEngine,
  members : Array[Int32],
) -> Int32 {
  let mut best = members[0]
  match self.config.keep_policy {
    First => best
    Longest => {
      let mut best_len = self.metas[best].char_len
      for i in 1..<members.length() {
        let id = members[i]
        let l = self.metas[id].char_len
        if l > best_len {
          best_len = l
          best = id
        }
      }
      best
    }
    HighestQuality => {
      let mut best_q = self.metas[best].quality_score
      for i in 1..<members.length() {
        let id = members[i]
        let q = self.metas[id].quality_score
        if q > best_q {
          best_q = q
          best = id
        }
      }
      best
    }
  }
}

///|
/// Resolve exact and near-duplicate clusters, apply `KeepPolicy`, and produce
/// the final `DedupResult` (`keep_mask`, `clusters`, and `DedupReport`).
pub fn StreamingEngine::finalize(self : StreamingEngine) -> DedupResult {
  let clusters : Array[DuplicateCluster] = []
  let mut next_cluster_id = 0
  let mut exact_clusters = 0
  let mut near_clusters = 0
  let mut dropped_exact = self.dropped_exact
  let mut dropped_near = self.dropped_near
  let near_kind = match self.config.mode {
    SimHash(..) => "simhash"
    _ => "minhash"
  }

  if self.online_mode {
    // Online single-pass mode already resolved keep_mask, drop_reasons, and drop counts.
    for key in self.exact_keys_order {
      match self.exact_map.get(key) {
        Some(group) =>
          if group.length() >= 2 {
            let dropped : Array[Int32] = []
            for i in 1..<group.length() {
              dropped.push(group[i])
            }
            clusters.push({
              cluster_id: next_cluster_id,
              kept_doc: group[0],
              dropped_docs: dropped,
              kind: "exact",
            })
            next_cluster_id += 1
            exact_clusters += 1
          }
        None => ()
      }
    }
    for rep in self.online_near_reps_order {
      match self.online_near_groups.get(rep) {
        Some(dropped) =>
          if dropped.length() > 0 {
            clusters.push({
              cluster_id: next_cluster_id,
              kept_doc: rep,
              dropped_docs: dropped,
              kind: near_kind,
            })
            next_cluster_id += 1
            near_clusters += 1
          }
        None => ()
      }
    }
  } else {
    // Map from canonical first-seen doc_id -> chosen survivor for exact groups
    // so Hybrid mode keeps the exact-group winner consistent with near-dedup.
    let exact_rep_to_winner : @hashmap.HashMap[Int32, Int32] = @hashmap.HashMap([],
    )

    // 1. Resolve exact duplicate groups
    for key in self.exact_keys_order {
      match self.exact_map.get(key) {
        Some(group) =>
          if group.length() >= 2 {
            let survivor = self.pick_survivor(group)
            exact_rep_to_winner.set(group[0], survivor)
            let dropped : Array[Int32] = []
            for id in group {
              if id != survivor {
                self.keep_mask[id] = false
                self.drop_reasons[id] = "exact_dup"
                dropped.push(id)
                dropped_exact += 1
              }
            }
            clusters.push({
              cluster_id: next_cluster_id,
              kept_doc: survivor,
              dropped_docs: dropped,
              kind: "exact",
            })
            next_cluster_id += 1
            exact_clusters += 1
          }
        None => ()
      }
    }

    // 2. Resolve near-duplicate clusters (MinHash-LSH or SimHash)
    let raw_near_clusters : Array[Array[Int32]] = match self.config.mode {
      MinHash | Hybrid =>
        match self.lsh {
          Some(index) => {
            let vt = if self.config.verify_jaccard {
              Some(self.config.threshold)
            } else {
              None
            }
            index.build_clusters(verify_threshold=vt)
          }
          None => []
        }
      SimHash(..) =>
        match self.sim_index {
          Some(index) => index.build_clusters()
          None => []
        }
      _ => []
    }

    for local_group in raw_near_clusters {
      let orig_group : Array[Int32] = []
      for local_id in local_group {
        let rep = self.near_to_orig[local_id]
        let mapped = match exact_rep_to_winner.get(rep) {
          Some(w) => w
          None => rep
        }
        if self.keep_mask[mapped] {
          orig_group.push(mapped)
        }
      }
      if orig_group.length() >= 2 {
        let survivor = self.pick_survivor(orig_group)
        let dropped : Array[Int32] = []
        for id in orig_group {
          if id != survivor {
            self.keep_mask[id] = false
            self.drop_reasons[id] = "near_dup:" + near_kind
            dropped.push(id)
            dropped_near += 1
          }
        }
        clusters.push({
          cluster_id: next_cluster_id,
          kept_doc: survivor,
          dropped_docs: dropped,
          kind: near_kind,
        })
        next_cluster_id += 1
        near_clusters += 1
      }
    }
  }

  let mut kept_docs = 0
  let mut estimated_tokens_kept = 0L
  for id in 0..<self.keep_mask.length() {
    if self.keep_mask[id] {
      kept_docs += 1
      estimated_tokens_kept += self.metas[id].estimated_tokens.to_int64()
    }
  }
  let estimated_tokens_saved = self.estimated_tokens_total -
    estimated_tokens_kept
  let language_counts : LanguageStats = {
    zh: self.lang_zh,
    en: self.lang_en,
    mixed: self.lang_mixed,
    other: self.lang_other,
  }

  let report : DedupReport = {
    total_docs: self.total_docs,
    kept_docs,
    dropped_quality: self.dropped_quality,
    dropped_decontaminated: self.dropped_decontaminated,
    dropped_historical_exact: self.dropped_historical_exact,
    dropped_historical_near: self.dropped_historical_near,
    dropped_exact,
    dropped_near,
    cluster_count: clusters.length(),
    exact_clusters,
    near_clusters,
    bands: self.params.bands,
    rows: self.params.rows,
    quality_rejects: self.quality_rejects,
    estimated_tokens_total: self.estimated_tokens_total,
    estimated_tokens_kept,
    estimated_tokens_saved,
    language_counts,
  }
  {
    keep_mask: self.keep_mask,
    drop_reasons: self.drop_reasons,
    clusters,
    report,
  }
}

///|
/// Export a merged, compact `DedupIndex` combining any loaded historical `base_index`
/// with all surviving (kept) documents from this batch for rolling incremental persistence.
pub fn StreamingEngine::export_index(
  self : StreamingEngine,
  result : DedupResult,
) -> DedupIndex {
  let exact_hashes : Array[(UInt64, UInt64)] = []
  let minhash_sigs : Array[@minhash.MinHashSignature] = []
  let simhash_fps : Array[UInt64] = []
  let mut base_docs = 0

  match self.base_index {
    Some(hist) => {
      base_docs = hist.doc_count()
      for k in hist.exact_hashes {
        exact_hashes.push(k)
      }
      for s in hist.minhash_sigs {
        minhash_sigs.push(s)
      }
      for fp in hist.simhash_fps {
        simhash_fps.push(fp)
      }
    }
    None => ()
  }

  // Export newly kept exact hashes (Exact / Hybrid)
  match self.config.mode {
    Exact | Hybrid =>
      for key in self.exact_keys_order {
        match self.exact_map.get(key) {
          Some(group) => {
            let mut any_kept = false
            for id in group {
              if id < result.keep_mask.length() && result.keep_mask[id] {
                any_kept = true
                break
              }
            }
            if any_kept {
              exact_hashes.push(key)
            }
          }
          None => ()
        }
      }
    _ => ()
  }

  // Export newly kept MinHash signatures (MinHash / Hybrid)
  match self.config.mode {
    MinHash | Hybrid =>
      match self.lsh {
        Some(index) =>
          for local_id in 0..<self.near_to_orig.length() {
            let orig_id = self.near_to_orig[local_id]
            let mut survived = orig_id < result.keep_mask.length() &&
              result.keep_mask[orig_id]
            if !survived {
              // In Hybrid mode, another exact-duplicate member in the same exact group
              // may have won under KeepPolicy::Longest / HighestQuality.
              match self.near_to_exact_key[local_id] {
                Some(ekey) =>
                  match self.exact_map.get(ekey) {
                    Some(group) =>
                      for id in group {
                        if id < result.keep_mask.length() &&
                          result.keep_mask[id] {
                          survived = true
                          break
                        }
                      }
                    None => ()
                  }
                None => ()
              }
            }
            if survived {
              match index.signature_at(local_id) {
                Some(sig) => minhash_sigs.push(sig)
                None => ()
              }
            }
          }
        None => ()
      }
    _ => ()
  }

  // Export newly kept SimHash fingerprints
  match self.config.mode {
    SimHash(..) =>
      match self.sim_index {
        Some(index) =>
          for local_id in 0..<self.near_to_orig.length() {
            let orig_id = self.near_to_orig[local_id]
            if orig_id < result.keep_mask.length() && result.keep_mask[orig_id] {
              match index.fingerprint_at(local_id) {
                Some(fp) => simhash_fps.push(fp)
                None => ()
              }
            }
          }
        None => ()
      }
    _ => ()
  }

  let bloom_out : @hash.BloomFilter? = match self.config.mode {
    ExactBloom(..) =>
      match self.bloom {
        Some(bf) => Some(bf.clone())
        None => None
      }
    _ => None
  }

  let header : IndexHeader = {
    version: INDEX_FORMAT_VERSION,
    mode_name: mode_to_name(self.config.mode),
    threshold: self.config.threshold,
    num_perm: self.config.num_perm,
    ngram: self.config.ngram,
    max_hamming: mode_max_hamming(self.config.mode),
    seed: self.config.seed,
    verify_jaccard: self.config.verify_jaccard,
    normalize: self.config.normalize,
    doc_count: base_docs + result.report.kept_docs,
  }
  DedupIndex::from_parts(
    header, exact_hashes, minhash_sigs, simhash_fps, bloom_out,
  )
}

///|
/// High-level in-memory convenience API for deduplicating an array of texts,
/// optionally decontaminating against an indexed evaluation reference set.
/// Target-neutral: runs on `native`, `wasm`, `wasm-gc`, and `js`.
pub fn dedup_texts(
  texts : Array[String],
  config~ : DedupConfig = DedupConfig::default(),
  decontaminator~ : DecontaminationIndex? = None,
) -> DedupResult {
  let engine = StreamingEngine::new(config~, decontaminator~)
  for text in texts {
    ignore(engine.ingest(text))
  }
  engine.finalize()
}
