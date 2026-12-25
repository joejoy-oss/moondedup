///|
/// Category of sensitive PII or credential detected in corpus text.
#derive(Eq, Debug)
pub(all) enum PiiKind {
  Email
  Phone
  Ipv4
  ApiKey
  Jwt
  PrivateKey
}

///|
/// Short tag name used for audit counts and default replacement placeholders.
pub fn PiiKind::tag(self : PiiKind) -> String {
  match self {
    Email => "email"
    Phone => "phone"
    Ipv4 => "ipv4"
    ApiKey => "api_key"
    Jwt => "jwt"
    PrivateKey => "private_key"
  }
}

///|
/// Default replacement token emitted when redacting a match.
pub fn PiiKind::placeholder(self : PiiKind) -> String {
  match self {
    Email => "<EMAIL>"
    Phone => "<PHONE>"
    Ipv4 => "<IP>"
    ApiKey => "<API_KEY>"
    Jwt => "<JWT>"
    PrivateKey => "<PRIVATE_KEY>"
  }
}

///|
/// Configuration controlling which PII/secret categories are scanned and redacted.
#derive(Eq, Debug)
pub(all) struct PiiConfig {
  emails : Bool
  phones : Bool
  ipv4 : Bool
  api_keys : Bool
  jwts : Bool
  private_keys : Bool
}

///|
/// Enable all PII and secret detectors by default.
pub fn PiiConfig::default() -> PiiConfig {
  {
    emails: true,
    phones: true,
    ipv4: true,
    api_keys: true,
    jwts: true,
    private_keys: true,
  }
}

///|
/// A single detected sensitive span `[start, end)` in UTF-16 code unit indices.
#derive(Eq, Debug)
pub(all) struct PiiMatch {
  kind : PiiKind
  start : Int32
  end : Int32
}

///|
/// Result of redacting a string, including per-category replacement counts.
#derive(Eq, Debug)
pub(all) struct RedactResult {
  text : String
  total_redactions : Int32
  counts : Map[String, Int32]
}

///|
fn is_ascii_alpha(u : UInt16) -> Bool {
  (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A)
}

///|
fn is_ascii_digit(u : UInt16) -> Bool {
  u >= 0x30 && u <= 0x39
}

///|
fn is_ascii_alnum(u : UInt16) -> Bool {
  is_ascii_alpha(u) || is_ascii_digit(u)
}

///|
fn is_word_boundary_char(u : UInt16) -> Bool {
  is_ascii_alnum(u) || u == 0x5F // '_'
}

///|
fn is_token_char(u : UInt16) -> Bool {
  is_ascii_alnum(u) || u == 0x5F || u == 0x2D // '_' or '-'
}

///|
fn is_b64url_char(u : UInt16) -> Bool {
  is_ascii_alnum(u) || u == 0x5F || u == 0x2D
}

///|
fn is_email_local_char(u : UInt16) -> Bool {
  is_ascii_alnum(u) ||
  u == 0x2E ||
  u == 0x5F ||
  u == 0x25 ||
  u == 0x2B ||
  u == 0x2D
}

///|
fn is_domain_char(u : UInt16) -> Bool {
  is_ascii_alnum(u) || u == 0x2D || u == 0x2E
}

///|
fn has_prefix_at(s : String, pos : Int32, prefix : String) -> Bool {
  let plen = prefix.length()
  if pos + plen > s.length() {
    return false
  }
  for i in 0..<plen {
    if s.code_unit_at(pos + i) != prefix.code_unit_at(i) {
      return false
    }
  }
  true
}

///|
fn find_substring_from(s : String, start : Int32, needle : String) -> Int32 {
  let nlen = needle.length()
  let slen = s.length()
  if nlen == 0 || start + nlen > slen {
    return -1
  }
  let last = slen - nlen
  for i in start..<=last {
    if has_prefix_at(s, i, needle) {
      return i
    }
  }
  -1
}

///|
/// Match a PEM private key block: `-----BEGIN ... PRIVATE KEY----- ... -----END ... PRIVATE KEY-----`.
fn try_match_private_key(s : String, pos : Int32) -> Int32 {
  if !has_prefix_at(s, pos, "-----BEGIN ") {
    return -1
  }
  let hdr_end = find_substring_from(s, pos + 11, "PRIVATE KEY-----")
  if hdr_end < 0 || hdr_end - pos > 64 {
    return -1
  }
  let end_marker = find_substring_from(s, hdr_end + 16, "-----END ")
  if end_marker < 0 {
    return hdr_end + 16
  }
  let tail_end = find_substring_from(s, end_marker + 9, "PRIVATE KEY-----")
  if tail_end < 0 {
    hdr_end + 16
  } else {
    tail_end + 16
  }
}

///|
/// Match common API key prefixes (OpenAI, Anthropic, GitHub, AWS, HuggingFace, Slack).
fn try_match_api_key(s : String, pos : Int32) -> Int32 {
  if pos > 0 && is_word_boundary_char(s.code_unit_at(pos - 1)) {
    return -1
  }
  let slen = s.length()
  let prefixes : Array[(String, Int32)] = [
    ("sk-proj-", 24),
    ("sk-ant-", 24),
    ("sk-", 20),
    ("ghp_", 20),
    ("gho_", 20),
    ("ghu_", 20),
    ("ghs_", 20),
    ("github_pat_", 24),
    ("hf_", 20),
    ("xoxb-", 20),
    ("xoxp-", 20),
    ("AKIA", 20),
  ]
  for entry in prefixes {
    let (prefix, min_total) = entry
    if has_prefix_at(s, pos, prefix) {
      let mut end = pos + prefix.length()
      while end < slen && is_token_char(s.code_unit_at(end)) {
        end += 1
      }
      if end - pos >= min_total {
        // Extra guard for AWS AKIA: must be 20 uppercase alnum chars
        if prefix == "AKIA" {
          let mut ok = end - pos == 20
          if ok {
            for k in (pos + 4)..<end {
              let u = s.code_unit_at(k)
              if !((u >= 0x41 && u <= 0x5A) || is_ascii_digit(u)) {
                ok = false
                break
              }
            }
          }
          if ok {
            return end
          }
        } else {
          return end
        }
      }
    }
  }
  -1
}

///|
/// Match JWT (`eyJ... . eyJ... . ...`).
fn try_match_jwt(s : String, pos : Int32) -> Int32 {
  if pos > 0 && is_word_boundary_char(s.code_unit_at(pos - 1)) {
    return -1
  }
  if !has_prefix_at(s, pos, "eyJ") {
    return -1
  }
  let slen = s.length()
  let mut i = pos
  while i < slen && is_b64url_char(s.code_unit_at(i)) {
    i += 1
  }
  if i - pos < 10 || i >= slen || s.code_unit_at(i) != 0x2E {
    return -1
  }
  i += 1
  if !has_prefix_at(s, i, "eyJ") {
    return -1
  }
  let p2 = i
  while i < slen && is_b64url_char(s.code_unit_at(i)) {
    i += 1
  }
  if i - p2 < 10 || i >= slen || s.code_unit_at(i) != 0x2E {
    return -1
  }
  i += 1
  let p3 = i
  while i < slen && is_b64url_char(s.code_unit_at(i)) {
    i += 1
  }
  if i - p3 < 8 {
    -1
  } else {
    i
  }
}

///|
/// Match email address starting at `pos`.
fn try_match_email(s : String, pos : Int32) -> Int32 {
  if pos > 0 && is_email_local_char(s.code_unit_at(pos - 1)) {
    return -1
  }
  let slen = s.length()
  if !is_ascii_alnum(s.code_unit_at(pos)) {
    return -1
  }
  let mut i = pos
  while i < slen && is_email_local_char(s.code_unit_at(i)) {
    i += 1
  }
  if i == pos || i >= slen || s.code_unit_at(i) != 0x40 {
    // '@'
    return -1
  }
  if s.code_unit_at(i - 1) == 0x2E {
    return -1
  }
  let domain_start = i + 1
  i = domain_start
  let mut last_dot = -1
  let mut prev_dot = true
  while i < slen && is_domain_char(s.code_unit_at(i)) {
    let u = s.code_unit_at(i)
    if u == 0x2E {
      if prev_dot {
        break
      }
      last_dot = i
      prev_dot = true
    } else {
      prev_dot = false
    }
    i += 1
  }
  // Trim trailing dot if sentence-ending punctuation was absorbed
  if i > domain_start && s.code_unit_at(i - 1) == 0x2E {
    i -= 1
    // Recompute last_dot strictly before i
    last_dot = -1
    for k in domain_start..<i {
      if s.code_unit_at(k) == 0x2E {
        last_dot = k
      }
    }
  }
  if last_dot < domain_start + 1 {
    return -1
  }
  let tld_len = i - last_dot - 1
  if tld_len < 2 || tld_len > 12 {
    return -1
  }
  for k in (last_dot + 1)..<i {
    if !is_ascii_alpha(s.code_unit_at(k)) {
      return -1
    }
  }
  i
}

///|
/// Match strict IPv4 address `a.b.c.d` where each octet is in `0..=255`.
fn try_match_ipv4(s : String, pos : Int32) -> Int32 {
  if pos > 0 {
    let prev = s.code_unit_at(pos - 1)
    if is_ascii_alnum(prev) || prev == 0x2E || prev == 0x5F {
      return -1
    }
  }
  let slen = s.length()
  let mut i = pos
  for octet_idx in 0..<4 {
    if i >= slen || !is_ascii_digit(s.code_unit_at(i)) {
      return -1
    }
    let start = i
    let mut val = 0
    while i < slen && is_ascii_digit(s.code_unit_at(i)) {
      val = val * 10 + (s.code_unit_at(i).to_int() - 0x30)
      i += 1
      if i - start > 3 {
        return -1
      }
    }
    if val > 255 || (i - start > 1 && s.code_unit_at(start) == 0x30) {
      return -1
    }
    if octet_idx < 3 {
      if i >= slen || s.code_unit_at(i) != 0x2E {
        return -1
      }
      i += 1
    }
  }
  if i < slen {
    let next = s.code_unit_at(i)
    if is_ascii_alnum(next) || next == 0x2E {
      return -1
    }
  }
  i
}

///|
/// Match Chinese 11-digit mobile numbers (`1[3-9]xxxxxxxxx`, with optional `+86` / `-` / space)
/// or standard formatted international numbers (`+1-xxx-xxx-xxxx`, `xxx-xxx-xxxx`).
fn try_match_phone(s : String, pos : Int32) -> Int32 {
  if pos > 0 {
    let prev = s.code_unit_at(pos - 1)
    if is_ascii_alnum(prev) || prev == 0x2E || prev == 0x5F {
      return -1
    }
  }
  let slen = s.length()
  let first = s.code_unit_at(pos)
  // Case 1: +<cc> formatted phone (e.g. +86 138-0013-8000, +1-415-555-0199)
  if first == 0x2B {
    let mut i = pos + 1
    let mut digits = 0
    let mut sep_count = 0
    while i < slen {
      let u = s.code_unit_at(i)
      if is_ascii_digit(u) {
        digits += 1
        i += 1
      } else if (u == 0x2D || u == 0x20) &&
        digits > 0 &&
        i + 1 < slen &&
        is_ascii_digit(s.code_unit_at(i + 1)) {
        sep_count += 1
        i += 1
      } else {
        break
      }
    }
    if digits >= 10 && digits <= 15 && (sep_count >= 1 || digits >= 11) {
      if i < slen && is_ascii_alnum(s.code_unit_at(i)) {
        return -1
      }
      return i
    }
    return -1
  }
  // Case 2: Bare or hyphenated Chinese mobile number `1[3-9]xxxxxxxxx`
  if first == 0x31 && pos + 1 < slen {
    let second = s.code_unit_at(pos + 1)
    if second >= 0x33 && second <= 0x39 {
      let mut i = pos
      let mut digits = 0
      while i < slen && digits < 11 {
        let u = s.code_unit_at(i)
        if is_ascii_digit(u) {
          digits += 1
          i += 1
        } else if (u == 0x2D || u == 0x20) &&
          (digits == 3 || digits == 7) &&
          i + 1 < slen &&
          is_ascii_digit(s.code_unit_at(i + 1)) {
          i += 1
        } else {
          break
        }
      }
      if digits == 11 {
        if i < slen && is_ascii_alnum(s.code_unit_at(i)) {
          return -1
        }
        return i
      }
    }
  }
  // Case 3: US-style `xxx-xxx-xxxx`
  if is_ascii_digit(first) && pos + 12 <= slen {
    let mut ok = true
    for k in 0..<12 {
      let u = s.code_unit_at(pos + k)
      if k == 3 || k == 7 {
        if u != 0x2D {
          ok = false
          break
        }
      } else if !is_ascii_digit(u) {
        ok = false
        break
      }
    }
    if ok {
      let end = pos + 12
      if end < slen &&
        (is_ascii_alnum(s.code_unit_at(end)) || s.code_unit_at(end) == 0x2D) {
        return -1
      }
      return end
    }
  }
  -1
}

///|
/// Scan `text` for non-overlapping PII and credential spans in linear time.
pub fn scan_pii(
  text : String,
  config~ : PiiConfig = PiiConfig::default(),
) -> Array[PiiMatch] {
  let matches : Array[PiiMatch] = []
  let len = text.length()
  let mut i = 0
  while i < len {
    let u = text.code_unit_at(i)
    if config.private_keys && u == 0x2D {
      let end = try_match_private_key(text, i)
      if end > i {
        matches.push({ kind: PrivateKey, start: i, end, })
        i = end
        continue
      }
    }
    if config.jwts && u == 0x65 {
      // 'e'
      let end = try_match_jwt(text, i)
      if end > i {
        matches.push({ kind: Jwt, start: i, end, })
        i = end
        continue
      }
    }
    if config.api_keys &&
      (u == 0x73 || u == 0x67 || u == 0x68 || u == 0x78 || u == 0x41) {
      let end = try_match_api_key(text, i)
      if end > i {
        matches.push({ kind: ApiKey, start: i, end, })
        i = end
        continue
      }
    }
    if config.emails && is_ascii_alnum(u) {
      let end = try_match_email(text, i)
      if end > i {
        matches.push({ kind: Email, start: i, end, })
        i = end
        continue
      }
    }
    if config.ipv4 && is_ascii_digit(u) {
      let end = try_match_ipv4(text, i)
      if end > i {
        matches.push({ kind: Ipv4, start: i, end, })
        i = end
        continue
      }
    }
    if config.phones && (u == 0x2B || is_ascii_digit(u)) {
      let end = try_match_phone(text, i)
      if end > i {
        matches.push({ kind: Phone, start: i, end, })
        i = end
        continue
      }
    }
    i += 1
  }
  matches
}

///|
/// Redact all matched PII/secrets in `text` with structured placeholders (`<EMAIL>`,
/// `<PHONE>`, `<IP>`, `<API_KEY>`, `<JWT>`, `<PRIVATE_KEY>`).
pub fn redact_pii(
  text : String,
  config~ : PiiConfig = PiiConfig::default(),
) -> RedactResult {
  let matches = scan_pii(text, config~)
  if matches.length() == 0 {
    return { text, total_redactions: 0, counts: Map([]), }
  }
  let buf = StringBuilder()
  let counts : Map[String, Int32] = Map([])
  let mut cursor = 0
  for m in matches {
    if m.start > cursor {
      buf.write_string(text.unsafe_substring(start=cursor, end=m.start))
    }
    buf.write_string(m.kind.placeholder())
    let tag = m.kind.tag()
    let prev = match counts.get(tag) {
      Some(v) => v
      None => 0
    }
    counts[tag] = prev + 1
    cursor = m.end
  }
  if cursor < text.length() {
    buf.write_string(text.unsafe_substring(start=cursor, end=text.length()))
  }
  { text: buf.to_string(), total_redactions: matches.length(), counts, }
}
