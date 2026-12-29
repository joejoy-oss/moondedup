///|
/// Return `true` when `name` is a supported corpus shard filename (`.jsonl` or `.jsonl.gz`)
/// and not a hidden dotfile.
pub fn is_supported_shard_filename(name : String) -> Bool {
  if name.length() == 0 || name.has_prefix(".") {
    return false
  }
  name.has_suffix(".jsonl") || name.has_suffix(".jsonl.gz")
}

///|
fn lexical_compare_string(a : String, b : String) -> Int32 {
  let len_a = a.length()
  let len_b = b.length()
  let min_len = if len_a < len_b { len_a } else { len_b }
  for i in 0..<min_len {
    let ca = a.code_unit_at(i).to_int()
    let cb = b.code_unit_at(i).to_int()
    if ca != cb {
      return ca - cb
    }
  }
  len_a - len_b
}

///|
/// Filter raw directory entry names to supported shard files (`.jsonl` / `.jsonl.gz`)
/// and return them sorted lexicographically for deterministic cross-shard ordering.
pub fn select_sorted_shards(entries : Array[String]) -> Array[String] {
  let out : Array[String] = []
  for name in entries {
    if is_supported_shard_filename(name) {
      out.push(name)
    }
  }
  out.sort_by(lexical_compare_string)
  out
}

///|
/// Deduplicate documents globally across multiple shards in deterministic order.
/// Returns `(result, shard_doc_counts)` where `result.keep_mask` is indexed across
/// the concatenated stream of all shards and `KeepPolicy` applies globally across shards.
/// Target-neutral: runs on `native`, `wasm`, `wasm-gc`, and `js`.
pub fn dedup_shards(
  shards : Array[Array[String]],
  config~ : DedupConfig = DedupConfig::default(),
  decontaminator~ : DecontaminationIndex? = None,
) -> (DedupResult, Array[Int32]) {
  let engine = StreamingEngine::new(config~, decontaminator~)
  let counts : Array[Int32] = []
  for shard in shards {
    counts.push(shard.length())
    for text in shard {
      ignore(engine.ingest(text))
    }
  }
  (engine.finalize(), counts)
}
