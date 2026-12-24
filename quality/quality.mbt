///|
/// Heuristic LLM corpus quality filter configuration (FineWeb / Gopher inspired).
#derive(Eq, Debug)
pub(all) struct QualityConfig {
  min_chars : Int32
  max_chars : Int32
  min_tokens : Int32
  min_alpha_cjk_ratio : Double
  max_digit_ratio : Double
  max_dup_line_ratio : Double
}

///|
/// Sensible default thresholds suitable for mixed English/Chinese pretrain & SFT corpora.
pub fn QualityConfig::default() -> QualityConfig {
  {
    min_chars: 20,
    max_chars: 1000000,
    min_tokens: 4,
    min_alpha_cjk_ratio: 0.45,
    max_digit_ratio: 0.45,
    max_dup_line_ratio: 0.5,
  }
}

///|
/// Reason a document was rejected by the quality filter.
#derive(Eq, Debug)
pub(all) enum QualityReject {
  TooShort(chars~ : Int32, min_chars~ : Int32)
  TooLong(chars~ : Int32, max_chars~ : Int32)
  TooFewTokens(tokens~ : Int32, min_tokens~ : Int32)
  LowAlphaCjkRatio(ratio~ : Double, min_ratio~ : Double)
  HighDigitRatio(ratio~ : Double, max_ratio~ : Double)
  HighDuplicateLineRatio(ratio~ : Double, max_ratio~ : Double)
  InvalidChatML(reason~ : String)
}

///|
/// Short machine-readable tag for reporting reject counts.
pub fn QualityReject::tag(self : QualityReject) -> String {
  match self {
    TooShort(..) => "too_short"
    TooLong(..) => "too_long"
    TooFewTokens(..) => "too_few_tokens"
    LowAlphaCjkRatio(..) => "low_alpha_cjk_ratio"
    HighDigitRatio(..) => "high_digit_ratio"
    HighDuplicateLineRatio(..) => "high_dup_line_ratio"
    InvalidChatML(..) => "invalid_chatml"
  }
}

///|
/// Outcome of evaluating a document's heuristic quality.
#derive(Eq, Debug)
pub(all) struct QualityOutcome {
  passed : Bool
  score : Double
  reject : QualityReject?
}

///|
fn is_cjk_q(c : Char) -> Bool {
  let cp = c.to_int()
  (cp >= 0x4E00 && cp <= 0x9FFF) ||
  (cp >= 0x3400 && cp <= 0x4DBF) ||
  (cp >= 0x3040 && cp <= 0x30FF) ||
  (cp >= 0xAC00 && cp <= 0xD7AF)
}

///|
fn is_alpha_q(c : Char) -> Bool {
  let cp = c.to_int()
  (cp >= 0x41 && cp <= 0x5A) || (cp >= 0x61 && cp <= 0x7A)
}

///|
fn is_digit_q(c : Char) -> Bool {
  let cp = c.to_int()
  cp >= 0x30 && cp <= 0x39
}

///|
fn is_space_q(c : Char) -> Bool {
  c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

///|
/// Evaluate a document against heuristic quality rules and compute a `[0.0, 1.0]`
/// quality score (higher = cleaner, richer, less repetitive) for `--keep quality`.
pub fn evaluate_text(
  text : String,
  config~ : QualityConfig = QualityConfig::default(),
) -> QualityOutcome {
  let mut total_chars = 0
  let mut non_space = 0
  let mut alpha_cjk = 0
  let mut digits = 0
  let mut tokens = 0
  let mut in_word = false
  for c in text {
    total_chars += 1
    if is_space_q(c) {
      in_word = false
    } else {
      non_space += 1
      if is_cjk_q(c) {
        alpha_cjk += 1
        tokens += 1
        in_word = false
      } else if is_alpha_q(c) {
        alpha_cjk += 1
        if !in_word {
          tokens += 1
          in_word = true
        }
      } else if is_digit_q(c) {
        digits += 1
        if !in_word {
          tokens += 1
          in_word = true
        }
      } else {
        in_word = false
      }
    }
  }

  let denom = if non_space == 0 { 1.0 } else { non_space.to_double() }
  let alpha_ratio = alpha_cjk.to_double() / denom
  let digit_ratio = digits.to_double() / denom

  // Duplicate non-empty line ratio (catches repetitive boilerplate/scraping dumps)
  let seen_lines : @hashmap.HashMap[String, Int32] = @hashmap.HashMap([])
  let mut line_count = 0
  let mut dup_lines = 0
  for part in text.split("\n") {
    let trimmed = part.trim().to_owned()
    if trimmed.length() > 0 {
      line_count += 1
      match seen_lines.get(trimmed) {
        Some(cnt) => {
          dup_lines += 1
          seen_lines.set(trimmed, cnt + 1)
        }
        None => seen_lines.set(trimmed, 1)
      }
    }
  }
  let dup_line_ratio = if line_count <= 1 {
    0.0
  } else {
    dup_lines.to_double() / line_count.to_double()
  }

  // Compute composite quality score in [0.0, 1.0]
  let len_bonus = if total_chars >= 200 {
    1.0
  } else {
    total_chars.to_double() / 200.0
  }
  let raw_score = 0.5 * alpha_ratio +
    0.3 * (1.0 - dup_line_ratio) +
    0.2 * len_bonus -
    0.2 * digit_ratio
  let score = if raw_score < 0.0 {
    0.0
  } else if raw_score > 1.0 {
    1.0
  } else {
    raw_score
  }

  if total_chars < config.min_chars {
    return {
      passed: false,
      score,
      reject: Some(TooShort(chars=total_chars, min_chars=config.min_chars)),
    }
  }
  if total_chars > config.max_chars {
    return {
      passed: false,
      score,
      reject: Some(TooLong(chars=total_chars, max_chars=config.max_chars)),
    }
  }
  if tokens < config.min_tokens {
    return {
      passed: false,
      score,
      reject: Some(TooFewTokens(tokens~, min_tokens=config.min_tokens)),
    }
  }
  if alpha_ratio < config.min_alpha_cjk_ratio {
    return {
      passed: false,
      score,
      reject: Some(
        LowAlphaCjkRatio(
          ratio=alpha_ratio,
          min_ratio=config.min_alpha_cjk_ratio,
        ),
      ),
    }
  }
  if digit_ratio > config.max_digit_ratio {
    return {
      passed: false,
      score,
      reject: Some(
        HighDigitRatio(ratio=digit_ratio, max_ratio=config.max_digit_ratio),
      ),
    }
  }
  if line_count >= 4 && dup_line_ratio > config.max_dup_line_ratio {
    return {
      passed: false,
      score,
      reject: Some(
        HighDuplicateLineRatio(
          ratio=dup_line_ratio,
          max_ratio=config.max_dup_line_ratio,
        ),
      ),
    }
  }
  { passed: true, score, reject: None, }
}

///|
/// Validate and flatten a ChatML JSON object (`{"messages": [{"role": ..., "content": ...}]}`).
/// Checks that `messages` is non-empty, roles are valid (`system`/`user`/`assistant`/`tool`),
/// and at least one non-empty message exists.
pub fn extract_chatml_text(obj : Json) -> Result[String, String] {
  match obj {
    Object(map) =>
      match map.get("messages") {
        Some(Array(msgs)) => {
          if msgs.length() == 0 {
            return Err("empty messages array")
          }
          let buf = StringBuilder::StringBuilder()
          let mut non_empty = 0
          for i in 0..<msgs.length() {
            match msgs[i] {
              Object(m) => {
                let role = match m.get("role") {
                  Some(String(r)) => r
                  _ => return Err("message missing string 'role'")
                }
                if role != "system" &&
                  role != "user" &&
                  role != "assistant" &&
                  role != "tool" {
                  return Err("unsupported ChatML role: " + role)
                }
                let content = match m.get("content") {
                  Some(String(c)) => c
                  Some(Null) => ""
                  _ => return Err("message missing string 'content'")
                }
                if content.trim().length() > 0 {
                  non_empty += 1
                }
                if i > 0 {
                  buf.write_char('\n')
                }
                buf.write_string(role)
                buf.write_string(": ")
                buf.write_string(content)
              }
              _ => return Err("message entry is not a JSON object")
            }
          }
          if non_empty == 0 {
            Err("all ChatML messages have empty content")
          } else {
            Ok(buf.to_string())
          }
        }
        _ => Err("missing 'messages' array")
      }
    _ => Err("JSON record is not an object")
  }
}

///|
/// Validate a ChatML JSON record and evaluate the flattened conversation text
/// against heuristic quality rules.
pub fn evaluate_chatml(
  obj : Json,
  config~ : QualityConfig = QualityConfig::default(),
) -> QualityOutcome {
  match extract_chatml_text(obj) {
    Ok(text) => evaluate_text(text, config~)
    Err(reason) =>
      { passed: false, score: 0.0, reject: Some(InvalidChatML(reason~)), }
  }
}
