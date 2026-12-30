///|
/// Coarse document language classification used in `DedupReport` audit summaries.
#derive(Eq, Debug)
pub(all) enum DocLanguage {
  /// Predominantly Chinese (Han ideographs >= 80% of Han + Latin letters).
  Zh
  /// Predominantly English / Latin (Latin letters >= 80% of Han + Latin letters).
  En
  /// Bilingual Chinese/English mix (both Han and Latin > 20% of Han + Latin letters).
  Mixed
  /// Neither Chinese nor Latin letters present (e.g. symbols, numbers, empty, or other scripts).
  Other
}

///|
/// Lowercase string key for `DocLanguage` in JSON reports.
pub fn DocLanguage::tag(self : DocLanguage) -> String {
  match self {
    Zh => "zh"
    En => "en"
    Mixed => "mixed"
    Other => "other"
  }
}

///|
/// Per-language document counts for a deduplicated corpus.
#derive(Eq, Debug)
pub(all) struct LanguageStats {
  zh : Int32
  en : Int32
  mixed : Int32
  other : Int32
}

///|
/// Total documents counted across all language buckets.
pub fn LanguageStats::total(self : LanguageStats) -> Int32 {
  self.zh + self.en + self.mixed + self.other
}

///|
/// Serialize document counts per language to JSON.
pub fn LanguageStats::to_counts_json(self : LanguageStats) -> Json {
  Json::object({
    "zh": Json::number(self.zh.to_double()),
    "en": Json::number(self.en.to_double()),
    "mixed": Json::number(self.mixed.to_double()),
    "other": Json::number(self.other.to_double()),
  })
}

///|
/// Serialize language proportions (`count / total`, or `0.0` when empty) to JSON.
pub fn LanguageStats::to_ratios_json(self : LanguageStats) -> Json {
  let total = self.total()
  if total == 0 {
    Json::object({
      "zh": Json::number(0.0),
      "en": Json::number(0.0),
      "mixed": Json::number(0.0),
      "other": Json::number(0.0),
    })
  } else {
    let denom = total.to_double()
    Json::object({
      "zh": Json::number(self.zh.to_double() / denom),
      "en": Json::number(self.en.to_double() / denom),
      "mixed": Json::number(self.mixed.to_double() / denom),
      "other": Json::number(self.other.to_double() / denom),
    })
  }
}

///|
fn is_han_char(c : Char) -> Bool {
  let cp = c.to_int()
  (cp >= 0x4E00 && cp <= 0x9FFF) ||
  (cp >= 0x3400 && cp <= 0x4DBF) ||
  (cp >= 0xF900 && cp <= 0xFAFF)
}

///|
fn is_cjk_token_char(c : Char) -> Bool {
  let cp = c.to_int()
  is_han_char(c) ||
  (cp >= 0x3040 && cp <= 0x30FF) ||
  (cp >= 0xAC00 && cp <= 0xD7AF)
}

///|
fn is_latin_letter(c : Char) -> Bool {
  let cp = c.to_int()
  (cp >= 0x41 && cp <= 0x5A) ||
  (cp >= 0x61 && cp <= 0x7A) ||
  (cp >= 0xC0 && cp <= 0x024F)
}

///|
fn is_ws_char(c : Char) -> Bool {
  let cp = c.to_int()
  c == ' ' || c == '\t' || c == '\n' || c == '\r' || cp == 0x3000
}

///|
/// Estimate LLM BPE token count for `text` using a deterministic multilingual heuristic:
/// - Each CJK / Kana / Hangul character counts as `1` token.
/// - All other non-whitespace characters count at `4` characters per token,
///   rounded up (`(other_non_ws + 3) / 4`).
/// - Empty or whitespace-only strings return `0`.
pub fn estimate_tokens(text : String) -> Int32 {
  let mut cjk = 0
  let mut other_non_ws = 0
  for ch in text {
    if is_ws_char(ch) {
      continue
    }
    if is_cjk_token_char(ch) {
      cjk += 1
    } else {
      other_non_ws += 1
    }
  }
  cjk + (other_non_ws + 3) / 4
}

///|
/// Classify `text` into `Zh`, `En`, `Mixed`, or `Other` by comparing token-equivalent
/// Han ideograph weight (`han * 4`) against Latin alphabetic letter weight (`latin`):
/// - `han == 0 && latin == 0` -> `Other`
/// - `han_weight / (han_weight + latin) >= 0.8` -> `Zh`
/// - `latin / (han_weight + latin) >= 0.8` -> `En`
/// - Otherwise (both languages exceed 20% of token-equivalent script mass) -> `Mixed`
pub fn classify_language(text : String) -> DocLanguage {
  let mut han = 0
  let mut latin = 0
  for ch in text {
    if is_han_char(ch) {
      han += 1
    } else if is_latin_letter(ch) {
      latin += 1
    }
  }
  if han == 0 && latin == 0 {
    return Other
  }
  let han_weight = (han * 4).to_double()
  let latin_weight = latin.to_double()
  let han_share = han_weight / (han_weight + latin_weight)
  if han_share >= 0.8 {
    Zh
  } else if han_share <= 0.2 {
    En
  } else {
    Mixed
  }
}
