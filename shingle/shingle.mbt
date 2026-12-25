///|
/// Text normalization configuration applied before shingling or exact hashing.
#derive(Eq, Debug)
pub(all) struct NormalizeConfig {
  lowercase : Bool
  strip_punctuation : Bool
  collapse_whitespace : Bool
}

///|
/// Default normalization: lowercase, strip punctuation, collapse whitespace.
pub fn NormalizeConfig::default() -> NormalizeConfig {
  { lowercase: true, strip_punctuation: true, collapse_whitespace: true, }
}

///|
/// Check whether a Unicode scalar value belongs to CJK ideographs, Kana, or Hangul.
pub fn is_cjk(c : Char) -> Bool {
  let cp = c.to_int()
  (cp >= 0x4E00 && cp <= 0x9FFF) ||
  (cp >= 0x3400 && cp <= 0x4DBF) ||
  (cp >= 0xF900 && cp <= 0xFAFF) ||
  (cp >= 0x3040 && cp <= 0x30FF) ||
  (cp >= 0xAC00 && cp <= 0xD7AF) ||
  (cp >= 0x20000 && cp <= 0x2A6DF)
}

///|
fn is_ascii_alpha(c : Char) -> Bool {
  let cp = c.to_int()
  (cp >= 0x41 && cp <= 0x5A) || (cp >= 0x61 && cp <= 0x7A)
}

///|
fn is_ascii_digit(c : Char) -> Bool {
  let cp = c.to_int()
  cp >= 0x30 && cp <= 0x39
}

///|
fn is_whitespace_char(c : Char) -> Bool {
  let cp = c.to_int()
  cp == 0x20 ||
  cp == 0x09 ||
  cp == 0x0A ||
  cp == 0x0D ||
  cp == 0x0B ||
  cp == 0x0C ||
  cp == 0x00A0 ||
  cp == 0x3000
}

///|
fn to_lower_basic(c : Char) -> Char {
  let cp = c.to_int()
  if cp >= 0x41 && cp <= 0x5A {
    Int32::unsafe_to_char(cp + 32)
  } else if cp >= 0xFF21 && cp <= 0xFF3A {
    // Full-width uppercase Latin -> ASCII lowercase
    Int32::unsafe_to_char(cp - 0xFF21 + 0x61)
  } else if cp >= 0xFF41 && cp <= 0xFF5A {
    // Full-width lowercase Latin -> ASCII lowercase
    Int32::unsafe_to_char(cp - 0xFF41 + 0x61)
  } else if cp >= 0xFF10 && cp <= 0xFF19 {
    // Full-width ASCII digits -> ASCII digits
    Int32::unsafe_to_char(cp - 0xFF10 + 0x30)
  } else {
    c
  }
}

///|
fn is_word_char(c : Char) -> Bool {
  is_ascii_alpha(c) || is_ascii_digit(c) || c == '_' || c.to_int() >= 0x00C0
}

///|
/// Normalize text for exact and near-duplicate comparison.
pub fn normalize_text(
  s : String,
  config~ : NormalizeConfig = NormalizeConfig::default(),
) -> String {
  let buf = StringBuilder::StringBuilder()
  let mut prev_space = true
  for raw_c in s {
    let c = if config.lowercase { to_lower_basic(raw_c) } else { raw_c }
    if is_whitespace_char(c) {
      if config.collapse_whitespace {
        if !prev_space {
          buf.write_char(' ')
          prev_space = true
        }
      } else {
        buf.write_char(c)
        prev_space = true
      }
    } else if is_cjk(c) || is_word_char(c) {
      buf.write_char(c)
      prev_space = false
    } else if !config.strip_punctuation {
      buf.write_char(c)
      prev_space = false
    } else if config.collapse_whitespace && !prev_space {
      // Treat stripped punctuation as a token separator so words do not glue together.
      buf.write_char(' ')
      prev_space = true
    }
  }
  let result = buf.to_string()
  if config.collapse_whitespace && result.has_suffix(" ") {
    result.unsafe_substring(start=0, end=result.length() - 1)
  } else {
    result
  }
}

///|
/// Hybrid CJK + Latin tokenizer:
/// - Contiguous ASCII/Latin alphanumeric sequences become word tokens.
/// - Each CJK character becomes an individual token so n-gram shingling captures
///   character n-grams on Chinese/Japanese/Korean text without an external segmenter.
pub fn tokenize_hybrid(s : String, normalize~ : Bool = true) -> Array[String] {
  let tokens : Array[String] = []
  let cur = StringBuilder::StringBuilder()
  let mut cur_len = 0
  let flush = fn() {
    if cur_len > 0 {
      tokens.push(cur.to_string())
      cur.reset()
      cur_len = 0
    }
  }
  for raw_c in s {
    let c = if normalize { to_lower_basic(raw_c) } else { raw_c }
    if is_cjk(c) {
      flush()
      let cbuf = StringBuilder::StringBuilder()
      cbuf.write_char(c)
      tokens.push(cbuf.to_string())
    } else if is_ascii_alpha(c) || is_ascii_digit(c) || c == '_' {
      cur.write_char(c)
      cur_len += 1
    } else if !is_whitespace_char(c) &&
      c.to_int() >= 0x00C0 &&
      c.to_int() < 0x2000 {
      // Extended Latin / Cyrillic / Greek letters
      cur.write_char(c)
      cur_len += 1
    } else {
      flush()
    }
  }
  flush()
  tokens
}

///|
/// Zero-allocation hybrid CJK + Latin tokenizer that hashes every token inline
/// into `Array[UInt64]` without allocating intermediate `String` or `StringBuilder` objects.
/// Produces bit-for-bit identical hashes to `@hash.hash64_string(tok, seed=0x517cc1b727220a95UL)`.
pub fn tokenize_hashes_hybrid(
  s : String,
  normalize~ : Bool = true,
) -> Array[UInt64] {
  let tok_seed_init = 0xcbf29ce484222325UL ^
    @hash.splitmix64(0x517cc1b727220a95UL)
  let prime = 0x100000001b3UL
  let out : Array[UInt64] = []
  let mut cur_h = tok_seed_init
  let mut cur_u16_len = 0
  let flush = fn() {
    if cur_u16_len > 0 {
      out.push(@hash.splitmix64(cur_h ^ cur_u16_len.to_uint64()))
      cur_h = tok_seed_init
      cur_u16_len = 0
    }
  }
  for raw_c in s {
    let c = if normalize { to_lower_basic(raw_c) } else { raw_c }
    let cp = c.to_int()
    if is_cjk(c) {
      flush()
      let u16 = if cp > 0xFFFF { 2UL } else { 1UL }
      let ch = (tok_seed_init ^ cp.to_uint64()) * prime
      out.push(@hash.splitmix64(ch ^ u16))
    } else if is_ascii_alpha(c) || is_ascii_digit(c) || c == '_' {
      cur_h = (cur_h ^ cp.to_uint64()) * prime
      cur_u16_len += 1
    } else if !is_whitespace_char(c) && cp >= 0x00C0 && cp < 0x2000 {
      cur_h = (cur_h ^ cp.to_uint64()) * prime
      cur_u16_len += 1
    } else {
      flush()
    }
  }
  flush()
  out
}

///|
/// Extract deduplicated 64-bit hashes of token n-grams (shingles) from text.
/// If a document has fewer tokens than `ngram`, hashes the entire token sequence
/// as a single shingle so short documents still receive a valid fingerprint.
pub fn shingle_hashes(
  text : String,
  ngram~ : Int32 = 5,
  normalize~ : Bool = true,
) -> Array[UInt64] {
  let n = if ngram < 1 { 1 } else { ngram }
  let tok_hashes = tokenize_hashes_hybrid(text, normalize~)
  let total = tok_hashes.length()
  if total == 0 {
    return []
  }
  if total <= n {
    let h = @hash.hash64_u64_array_slice(
      tok_hashes,
      0,
      total,
      seed=0x9e3779b97f4a7c15UL,
    )
    return [h]
  }
  let count = total - n + 1
  let seen : @hashset.HashSet[UInt64] = @hashset.HashSet([], capacity=count)
  let out : Array[UInt64] = Array(capacity=count)
  for i in 0..<count {
    let h = @hash.hash64_u64_array_slice(
      tok_hashes,
      i,
      n,
      seed=0x9e3779b97f4a7c15UL,
    )
    if !seen.contains(h) {
      seen.insert(h)
      out.push(h)
    }
  }
  out
}

///|
/// Exact Jaccard similarity `|A ∩ B| / |A ∪ B|` between two deduplicated shingle hash sets.
/// Serves as the ground-truth oracle for LSH verification and optional exact re-checking.
pub fn exact_jaccard(a : Array[UInt64], b : Array[UInt64]) -> Double {
  if a.length() == 0 && b.length() == 0 {
    return 1.0
  }
  if a.length() == 0 || b.length() == 0 {
    return 0.0
  }
  let set_a : @hashset.HashSet[UInt64] = @hashset.HashSet(
    [],
    capacity=a.length(),
  )
  for x in a {
    set_a.insert(x)
  }
  let seen_b : @hashset.HashSet[UInt64] = @hashset.HashSet(
    [],
    capacity=b.length(),
  )
  let mut inter = 0
  for y in b {
    if !seen_b.contains(y) {
      seen_b.insert(y)
      if set_a.contains(y) {
        inter += 1
      }
    }
  }
  let union_size = set_a.length() + seen_b.length() - inter
  if union_size == 0 {
    1.0
  } else {
    inter.to_double() / union_size.to_double()
  }
}
