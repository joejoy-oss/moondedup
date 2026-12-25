///|
/// Configuration for cross-document and intra-document paragraph-level exact deduplication.
#derive(Eq, Debug)
pub(all) struct ParagraphDedupConfig {
  /// Only paragraphs with at least this many normalized characters are deduplicated.
  /// Short lines (headings, bullets) are preserved untouched.
  min_paragraph_chars : Int32
  /// Normalize case, punctuation, and whitespace before hashing paragraphs.
  normalize : Bool
  /// When true, splits on single newlines (`\n`) instead of blank-line blocks (`\n\n`).
  split_lines : Bool
}

///|
/// Default paragraph dedup configuration: blank-line blocks, >= 40 normalized chars.
pub fn ParagraphDedupConfig::default() -> ParagraphDedupConfig {
  { min_paragraph_chars: 40, normalize: true, split_lines: false, }
}

///|
/// Summary metrics for paragraph-level deduplication.
#derive(Eq, Debug)
pub(all) struct ParagraphStats {
  total_paragraphs : Int32
  removed_paragraphs : Int32
  modified_docs : Int32
}

///|
/// Serialize paragraph dedup stats to JSON.
pub fn ParagraphStats::to_json(self : ParagraphStats) -> Json {
  Json::object({
    "total_paragraphs": Json::number(self.total_paragraphs.to_double()),
    "removed_paragraphs": Json::number(self.removed_paragraphs.to_double()),
    "modified_docs": Json::number(self.modified_docs.to_double()),
  })
}

///|
/// Stateful paragraph-level exact deduplicator (FineWeb / Dolma style).
/// Strips repeated boilerplate headers, footers, legal notices, and navigation blocks
/// both within a document and across an entire corpus using 128-bit content hashes.
pub struct ParagraphDeduplicator {
  config : ParagraphDedupConfig
  seen : @hashmap.HashMap[(UInt64, UInt64), Bool]
  mut total_paragraphs : Int32
  mut removed_paragraphs : Int32
  mut modified_docs : Int32
}

///|
/// Create a new `ParagraphDeduplicator`.
pub fn ParagraphDeduplicator::new(
  config~ : ParagraphDedupConfig = ParagraphDedupConfig::default(),
) -> ParagraphDeduplicator {
  {
    config,
    seen: @hashmap.HashMap([]),
    total_paragraphs: 0,
    removed_paragraphs: 0,
    modified_docs: 0,
  }
}

///|
/// Deduplicate paragraphs in a single document, updating global seen paragraph hashes.
/// Returns `(cleaned_text, removed_count_in_this_doc)`.
pub fn ParagraphDeduplicator::process(
  self : ParagraphDeduplicator,
  text : String,
) -> (String, Int32) {
  let sep = if self.config.split_lines { "\n" } else { "\n\n" }
  let kept : Array[String] = []
  let mut removed_here = 0
  for raw_part in text.split(sep) {
    let para = raw_part.to_owned()
    self.total_paragraphs += 1
    let key_text = if self.config.normalize {
      @shingle.normalize_text(para)
    } else {
      para
    }
    if key_text.length() < self.config.min_paragraph_chars {
      kept.push(para)
    } else {
      let h = @hash.hash128_string(key_text)
      if self.seen.contains(h) {
        removed_here += 1
        self.removed_paragraphs += 1
      } else {
        self.seen.set(h, true)
        kept.push(para)
      }
    }
  }
  if removed_here > 0 {
    self.modified_docs += 1
    let buf = StringBuilder()
    for i in 0..<kept.length() {
      if i > 0 {
        buf.write_string(sep)
      }
      buf.write_string(kept[i])
    }
    (buf.to_string(), removed_here)
  } else {
    (text, 0)
  }
}

///|
/// Return cumulative paragraph deduplication metrics.
pub fn ParagraphDeduplicator::stats(
  self : ParagraphDeduplicator,
) -> ParagraphStats {
  {
    total_paragraphs: self.total_paragraphs,
    removed_paragraphs: self.removed_paragraphs,
    modified_docs: self.modified_docs,
  }
}
