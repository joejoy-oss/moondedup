///|
/// Streaming benchmark decontamination index.
/// Indexes held-out evaluation/reference documents using only compact 128-bit content
/// hashes and MinHash-LSH signatures (raw reference text is discarded immediately),
/// then checks incoming training documents for exact or near-duplicate overlap.
pub struct DecontaminationIndex {
  threshold : Double
  ngram : Int32
  verify_jaccard : Bool
  normalize : Bool
  params : @minhash.MinHashParams
  hasher : @minhash.MinHasher
  lsh : @minhash.LshIndex
  exact_hashes : @hashmap.HashMap[(UInt64, UInt64), Int32]
  mut ref_docs : Int32
}

///|
/// Construct a `DecontaminationIndex` with explicit MinHash-LSH parameters.
/// Uses recall-favored LSH weights `(0.2, 0.8)` when `verify_jaccard` is enabled,
/// matching `StreamingEngine`.
pub fn DecontaminationIndex::new(
  threshold~ : Double = 0.8,
  num_perm~ : Int32 = 128,
  ngram~ : Int32 = 5,
  verify_jaccard~ : Bool = true,
  seed~ : UInt64 = 42UL,
  normalize~ : Bool = true,
) -> DecontaminationIndex {
  let (fp_w, fn_w) = if verify_jaccard { (0.2, 0.8) } else { (0.5, 0.5) }
  let params = @minhash.MinHashParams::from_threshold(
    threshold,
    num_perm~,
    fp_weight=fp_w,
    fn_weight=fn_w,
  )
  let hasher = @minhash.MinHasher::new(params, seed~)
  let lsh = @minhash.LshIndex::new(params, store_signatures=verify_jaccard)
  {
    threshold,
    ngram,
    verify_jaccard,
    normalize,
    params,
    hasher,
    lsh,
    exact_hashes: @hashmap.HashMap([]),
    ref_docs: 0,
  }
}

///|
/// Construct a `DecontaminationIndex` reusing the threshold, permutation, n-gram,
/// verification, seed, and normalization settings of a `DedupConfig`.
pub fn DecontaminationIndex::from_config(
  config : DedupConfig,
) -> DecontaminationIndex {
  DecontaminationIndex::new(
    threshold=config.threshold,
    num_perm=config.num_perm,
    ngram=config.ngram,
    verify_jaccard=config.verify_jaccard,
    seed=config.seed,
    normalize=config.normalize,
  )
}

///|
/// Number of reference/evaluation documents indexed so far.
pub fn DecontaminationIndex::ref_count(self : DecontaminationIndex) -> Int32 {
  self.ref_docs
}

///|
/// Index a single reference/evaluation document. Raw text is never retained.
/// Returns the sequential reference document ID.
pub fn DecontaminationIndex::add_reference(
  self : DecontaminationIndex,
  text : String,
) -> Int32 {
  let norm_text = if self.normalize {
    @shingle.normalize_text(text)
  } else {
    text
  }
  let exact_key = @hash.hash128_string(norm_text)
  let shingles = @shingle.shingle_hashes(
    text,
    ngram=self.ngram,
    normalize=self.normalize,
  )
  let sig = self.hasher.signature(shingles)
  let ref_id = self.lsh.insert(sig)
  if !self.exact_hashes.contains(exact_key) {
    self.exact_hashes.set(exact_key, ref_id)
  }
  self.ref_docs += 1
  ref_id
}

///|
/// Check whether a training document overlaps with any indexed reference document.
/// Returns `Some(ref_doc_id)` if contaminated (exact hash match or MinHash-LSH match
/// passing Jaccard verification >= `threshold`), or `None` if clean.
pub fn DecontaminationIndex::check_with_key(
  self : DecontaminationIndex,
  text : String,
  exact_key : (UInt64, UInt64),
) -> Int32? {
  if self.ref_docs == 0 {
    return None
  }
  match self.exact_hashes.get(exact_key) {
    Some(ref_id) => return Some(ref_id)
    None => ()
  }
  let shingles = @shingle.shingle_hashes(
    text,
    ngram=self.ngram,
    normalize=self.normalize,
  )
  if shingles.length() == 0 {
    return None
  }
  let sig = self.hasher.signature(shingles)
  let candidates = self.lsh.query_candidates(sig)
  if candidates.length() == 0 {
    return None
  }
  if !self.verify_jaccard {
    return Some(candidates[0])
  }
  for ref_id in candidates {
    match self.lsh.signature_at(ref_id) {
      Some(ref_sig) =>
        if sig.jaccard(ref_sig) >= self.threshold {
          return Some(ref_id)
        }
      None => ()
    }
  }
  None
}

///|
/// Check whether a training document is contaminated by any indexed reference document.
/// Returns `Some(ref_doc_id)` on match, or `None` if clean.
pub fn DecontaminationIndex::check(
  self : DecontaminationIndex,
  text : String,
) -> Int32? {
  let norm_text = if self.normalize {
    @shingle.normalize_text(text)
  } else {
    text
  }
  let exact_key = @hash.hash128_string(norm_text)
  self.check_with_key(text, exact_key)
}
