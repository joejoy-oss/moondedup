///|
const INDEX_FORMAT_VERSION : UInt32 = 1U

///|
const INDEX_HEADER_BYTES : Int32 = 72

///|
/// Errors raised while loading or validating a persisted `DedupIndex`.
#derive(Eq, Debug)
pub suberror IndexError {
  InvalidMagic(String)
  UnsupportedVersion(found~ : UInt32, supported~ : UInt32)
  Truncated(String)
  CrcMismatch(expected~ : UInt32, actual~ : UInt32)
  ConfigMismatch(String)
}

///|
/// Human-readable error message for CLI and diagnostics.
pub fn IndexError::message(self : IndexError) -> String {
  match self {
    InvalidMagic(msg) => "invalid index file: " + msg
    UnsupportedVersion(found~, supported~) =>
      "unsupported index format version \{found} (supported: \{supported})"
    Truncated(msg) => "corrupted or truncated index file: " + msg
    CrcMismatch(expected~, actual~) =>
      "index CRC32 checksum mismatch (expected=\{expected}, actual=\{actual})"
    ConfigMismatch(msg) => "index parameter mismatch: " + msg
  }
}

///|
/// Metadata stored in the header of a persisted `DedupIndex`.
#derive(Eq, Debug)
pub(all) struct IndexHeader {
  version : UInt32
  mode_name : String
  threshold : Double
  num_perm : Int32
  ngram : Int32
  max_hamming : Int32
  seed : UInt64
  verify_jaccard : Bool
  normalize : Bool
  doc_count : Int32
}

///|
fn mode_byte_to_name(b : Byte) -> String? {
  match b {
    b'\x00' => Some("exact")
    b'\x01' => Some("bloom")
    b'\x02' => Some("minhash")
    b'\x03' => Some("simhash")
    b'\x04' => Some("hybrid")
    _ => None
  }
}

///|
fn mode_to_name(mode : DedupMode) -> String {
  match mode {
    Exact => "exact"
    ExactBloom(..) => "bloom"
    MinHash => "minhash"
    SimHash(..) => "simhash"
    Hybrid => "hybrid"
  }
}

///|
fn mode_max_hamming(mode : DedupMode) -> Int32 {
  match mode {
    SimHash(max_hamming~) => max_hamming
    _ => 3
  }
}

///|
/// Compact persisted deduplication index for cross-batch rolling incremental deduplication.
/// Stores only compact fingerprints/signatures (exact 128-bit hashes, MinHash signatures,
/// SimHash fingerprints, or Bloom Filter bitset) — never raw document text.
pub struct DedupIndex {
  header : IndexHeader
  exact_hashes : Array[(UInt64, UInt64)]
  minhash_sigs : Array[@minhash.MinHashSignature]
  simhash_fps : Array[UInt64]
  bloom : @hash.BloomFilter?
  exact_set : @hashmap.HashMap[(UInt64, UInt64), Bool]
  lsh : @minhash.LshIndex?
  sim_index : @simhash.SimHashIndex?
}

///|
/// Return the metadata header of this index.
pub fn DedupIndex::header(self : DedupIndex) -> IndexHeader {
  self.header
}

///|
/// Total number of historical kept documents represented by this index.
pub fn DedupIndex::doc_count(self : DedupIndex) -> Int32 {
  self.header.doc_count
}

///|
/// Construct a `DedupIndex` from raw components and rebuild its in-memory lookup structures.
fn DedupIndex::from_parts(
  header : IndexHeader,
  exact_hashes : Array[(UInt64, UInt64)],
  minhash_sigs : Array[@minhash.MinHashSignature],
  simhash_fps : Array[UInt64],
  bloom : @hash.BloomFilter?,
) -> DedupIndex {
  let exact_set : @hashmap.HashMap[(UInt64, UInt64), Bool] = @hashmap.HashMap([])
  for key in exact_hashes {
    exact_set.set(key, true)
  }
  let lsh : @minhash.LshIndex? = if header.mode_name == "minhash" ||
    header.mode_name == "hybrid" {
    let (fp_w, fn_w) = if header.verify_jaccard {
      (0.2, 0.8)
    } else {
      (0.5, 0.5)
    }
    let params = @minhash.MinHashParams::from_threshold(
      header.threshold,
      num_perm=header.num_perm,
      fp_weight=fp_w,
      fn_weight=fn_w,
    )
    let idx = @minhash.LshIndex::new(
      params,
      store_signatures=header.verify_jaccard,
    )
    for sig in minhash_sigs {
      ignore(idx.insert(sig))
    }
    Some(idx)
  } else {
    None
  }
  let sim_index : @simhash.SimHashIndex? = if header.mode_name == "simhash" {
    let idx = @simhash.SimHashIndex::new(max_hamming=header.max_hamming)
    for fp in simhash_fps {
      ignore(idx.insert(fp))
    }
    Some(idx)
  } else {
    None
  }
  {
    header,
    exact_hashes,
    minhash_sigs,
    simhash_fps,
    bloom,
    exact_set,
    lsh,
    sim_index,
  }
}

///|
/// Strictly validate that this persisted index's parameters match `config`.
/// Raises `IndexError::ConfigMismatch` if mode, threshold, num_perm, ngram,
/// max_hamming, seed, verify_jaccard, or normalize differ.
pub fn DedupIndex::validate_against(
  self : DedupIndex,
  config : DedupConfig,
) -> Unit raise IndexError {
  let h = self.header
  let cfg_mode = mode_to_name(config.mode)
  if h.mode_name != cfg_mode {
    raise ConfigMismatch(
      "index mode '\{h.mode_name}' conflicts with current --mode '\{cfg_mode}'",
    )
  }
  if h.normalize != config.normalize {
    raise ConfigMismatch(
      "index normalize=\{h.normalize} conflicts with current normalize=\{config.normalize}",
    )
  }
  match config.mode {
    MinHash | Hybrid => {
      let diff = if h.threshold > config.threshold {
        h.threshold - config.threshold
      } else {
        config.threshold - h.threshold
      }
      if diff > 1.0e-9 {
        raise ConfigMismatch(
          "index threshold=\{h.threshold} conflicts with current --threshold=\{config.threshold}",
        )
      }
      if h.num_perm != config.num_perm {
        raise ConfigMismatch(
          "index num_perm=\{h.num_perm} conflicts with current --num-perm=\{config.num_perm}",
        )
      }
      if h.ngram != config.ngram {
        raise ConfigMismatch(
          "index ngram=\{h.ngram} conflicts with current --ngram=\{config.ngram}",
        )
      }
      if h.seed != config.seed {
        raise ConfigMismatch(
          "index seed=\{h.seed} conflicts with current seed=\{config.seed}",
        )
      }
      if h.verify_jaccard != config.verify_jaccard {
        raise ConfigMismatch(
          "index verify_jaccard=\{h.verify_jaccard} conflicts with current verify_jaccard=\{config.verify_jaccard}",
        )
      }
    }
    SimHash(max_hamming~) => {
      if h.max_hamming != max_hamming {
        raise ConfigMismatch(
          "index max_hamming=\{h.max_hamming} conflicts with current --max-hamming=\{max_hamming}",
        )
      }
      if h.ngram != config.ngram {
        raise ConfigMismatch(
          "index ngram=\{h.ngram} conflicts with current --ngram=\{config.ngram}",
        )
      }
    }
    Exact | ExactBloom(..) => ()
  }
}

///|
/// Check whether a normalized 128-bit exact hash exists in the historical index.
pub fn DedupIndex::contains_exact(
  self : DedupIndex,
  key : (UInt64, UInt64),
) -> Bool {
  self.exact_set.contains(key)
}

///|
/// Check whether a 128-bit hash exists in the historical Bloom Filter.
pub fn DedupIndex::contains_bloom(
  self : DedupIndex,
  key : (UInt64, UInt64),
) -> Bool {
  match self.bloom {
    Some(bf) => bf.contains_hash(key.0, key.1)
    None => false
  }
}

///|
/// Check whether `sig` is a near-duplicate of any historical MinHash signature.
pub fn DedupIndex::matches_minhash(
  self : DedupIndex,
  sig : @minhash.MinHashSignature,
) -> Bool {
  match self.lsh {
    None => false
    Some(idx) => {
      let candidates = idx.query_candidates(sig)
      if candidates.length() == 0 {
        return false
      }
      if !self.header.verify_jaccard {
        return true
      }
      for hist_id in candidates {
        match idx.signature_at(hist_id) {
          Some(hsig) =>
            if sig.jaccard(hsig) >= self.header.threshold {
              return true
            }
          None => ()
        }
      }
      false
    }
  }
}

///|
/// Check whether `fp` is within `max_hamming` of any historical SimHash fingerprint.
pub fn DedupIndex::matches_simhash(self : DedupIndex, fp : UInt64) -> Bool {
  match self.sim_index {
    None => false
    Some(idx) => idx.query(fp).length() > 0
  }
}

///|
fn put_u32_le(buf : Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xFFU).to_byte())
  buf.write_byte(((v >> 8) & 0xFFU).to_byte())
  buf.write_byte(((v >> 16) & 0xFFU).to_byte())
  buf.write_byte(((v >> 24) & 0xFFU).to_byte())
}

///|
fn put_i32_le(buf : Buffer, v : Int32) -> Unit {
  put_u32_le(buf, v.reinterpret_as_uint())
}

///|
fn put_u64_le(buf : Buffer, v : UInt64) -> Unit {
  put_u32_le(buf, (v & 0xFFFFFFFFUL).to_uint())
  put_u32_le(buf, ((v >> 32) & 0xFFFFFFFFUL).to_uint())
}

///|
fn get_u32_le(data : BytesView, off : Int32) -> UInt32 {
  data[off].to_uint() |
  (data[off + 1].to_uint() << 8) |
  (data[off + 2].to_uint() << 16) |
  (data[off + 3].to_uint() << 24)
}

///|
fn get_i32_le(data : BytesView, off : Int32) -> Int32 {
  get_u32_le(data, off).reinterpret_as_int()
}

///|
fn get_u64_le(data : BytesView, off : Int32) -> UInt64 {
  let lo = get_u32_le(data, off).to_uint64()
  let hi = get_u32_le(data, off + 4).to_uint64()
  lo | (hi << 32)
}

///|
/// Stream-encode this `DedupIndex` into compact binary chunks (~32 KB each)
/// followed by a 4-byte little-endian CRC32 integrity trailer.
pub fn DedupIndex::encode_chunks(
  self : DedupIndex,
  on_chunk : (BytesView) -> Unit,
) -> Unit {
  let chunk_limit = 32768
  let buf = Buffer(capacity=chunk_limit + 1024)
  let crc = @crc32.Crc32()
  let flush = fn() {
    if buf.length() > 0 {
      let bytes = buf.to_bytes()
      buf.reset()
      let view = bytes[:]
      crc.update(view)
      on_chunk(view)
    }
  }
  let maybe_flush = fn() { if buf.length() >= chunk_limit { flush() } }

  let h = self.header
  let mode_byte : Byte = match h.mode_name {
    "exact" => b'\x00'
    "bloom" => b'\x01'
    "minhash" => b'\x02'
    "simhash" => b'\x03'
    _ => b'\x04'
  }
  let mut flags = 0
  if h.verify_jaccard {
    flags = flags | 1
  }
  if h.normalize {
    flags = flags | 2
  }
  let (bloom_words_len, bloom_k, bloom_inserted) = match self.bloom {
    Some(bf) => (bf.words().length(), bf.hash_count(), bf.count())
    None => (0, 0, 0)
  }

  // 72-byte fixed binary header
  let magic = b"MDUPIDX\x00"
  buf.write_bytesview(magic[:])
  put_u32_le(buf, h.version)
  buf.write_byte(mode_byte)
  buf.write_byte(flags.to_byte())
  buf.write_byte(b'\x00')
  buf.write_byte(b'\x00')
  put_u64_le(buf, h.threshold.reinterpret_as_uint64())
  put_i32_le(buf, h.num_perm)
  put_i32_le(buf, h.ngram)
  put_i32_le(buf, h.max_hamming)
  put_u64_le(buf, h.seed)
  put_i32_le(buf, h.doc_count)
  put_i32_le(buf, self.exact_hashes.length())
  put_i32_le(buf, self.minhash_sigs.length())
  put_i32_le(buf, self.simhash_fps.length())
  put_i32_le(buf, bloom_words_len)
  put_i32_le(buf, bloom_k)
  put_i32_le(buf, bloom_inserted)

  for key in self.exact_hashes {
    put_u64_le(buf, key.0)
    put_u64_le(buf, key.1)
    maybe_flush()
  }
  for sig in self.minhash_sigs {
    let vals = sig.values()
    for i in 0..<vals.length() {
      put_u32_le(buf, vals[i])
    }
    maybe_flush()
  }
  for fp in self.simhash_fps {
    put_u64_le(buf, fp)
    maybe_flush()
  }
  match self.bloom {
    Some(bf) => {
      let words = bf.words()
      for i in 0..<words.length() {
        put_u64_le(buf, words[i])
        maybe_flush()
      }
    }
    None => ()
  }
  flush()

  // 4-byte CRC32 trailer
  let trailer = Buffer(capacity=4)
  put_u32_le(trailer, crc.finish())
  let tbytes = trailer.to_bytes()
  on_chunk(tbytes[:])
}

///|
/// Serialize this `DedupIndex` into an owned `Bytes` buffer.
pub fn DedupIndex::to_bytes(self : DedupIndex) -> Bytes {
  let out = Buffer()
  self.encode_chunks(fn(chunk) { out.write_bytesview(chunk) })
  out.to_bytes()
}

///|
enum EncodeStage {
  Header
  Exact
  MinHash
  SimHash
  Bloom
  Trailer
  Done
}

///|
/// Pull-based O(1)-memory streaming binary encoder for `DedupIndex`.
/// Yields ~32 KB binary chunks via `next_chunk()` and finishes with a 4-byte CRC32 trailer,
/// allowing async file writers to stream large indices to disk without buffering the full file.
pub struct IndexEncoder {
  index : DedupIndex
  chunk_size : Int32
  mut stage : EncodeStage
  mut cursor : Int32
  crc : @crc32.Crc32
}

///|
/// Create a pull-based streaming encoder for `index`.
pub fn IndexEncoder::new(
  index : DedupIndex,
  chunk_size~ : Int32 = 32768,
) -> IndexEncoder {
  let csize = if chunk_size < 1024 { 1024 } else { chunk_size }
  { index, chunk_size: csize, stage: Header, cursor: 0, crc: @crc32.Crc32(), }
}

///|
/// Produce the next encoded binary chunk, or `None` once the CRC32 trailer has been emitted.
pub fn IndexEncoder::next_chunk(self : IndexEncoder) -> Bytes? {
  match self.stage {
    Done => None
    Trailer => {
      let t = Buffer(capacity=4)
      put_u32_le(t, self.crc.finish())
      self.stage = Done
      Some(t.to_bytes())
    }
    _ => {
      let buf = Buffer(capacity=self.chunk_size + 1024)
      while buf.length() < self.chunk_size {
        match self.stage {
          Header => {
            let h = self.index.header
            let mode_byte : Byte = match h.mode_name {
              "exact" => b'\x00'
              "bloom" => b'\x01'
              "minhash" => b'\x02'
              "simhash" => b'\x03'
              _ => b'\x04'
            }
            let mut flags = 0
            if h.verify_jaccard {
              flags = flags | 1
            }
            if h.normalize {
              flags = flags | 2
            }
            let (bloom_words_len, bloom_k, bloom_inserted) = match
              self.index.bloom {
              Some(bf) => (bf.words().length(), bf.hash_count(), bf.count())
              None => (0, 0, 0)
            }
            let magic = b"MDUPIDX\x00"
            buf.write_bytesview(magic[:])
            put_u32_le(buf, h.version)
            buf.write_byte(mode_byte)
            buf.write_byte(flags.to_byte())
            buf.write_byte(b'\x00')
            buf.write_byte(b'\x00')
            put_u64_le(buf, h.threshold.reinterpret_as_uint64())
            put_i32_le(buf, h.num_perm)
            put_i32_le(buf, h.ngram)
            put_i32_le(buf, h.max_hamming)
            put_u64_le(buf, h.seed)
            put_i32_le(buf, h.doc_count)
            put_i32_le(buf, self.index.exact_hashes.length())
            put_i32_le(buf, self.index.minhash_sigs.length())
            put_i32_le(buf, self.index.simhash_fps.length())
            put_i32_le(buf, bloom_words_len)
            put_i32_le(buf, bloom_k)
            put_i32_le(buf, bloom_inserted)
            self.stage = Exact
            self.cursor = 0
          }
          Exact =>
            if self.cursor < self.index.exact_hashes.length() {
              let key = self.index.exact_hashes[self.cursor]
              put_u64_le(buf, key.0)
              put_u64_le(buf, key.1)
              self.cursor += 1
            } else {
              self.stage = MinHash
              self.cursor = 0
            }
          MinHash =>
            if self.cursor < self.index.minhash_sigs.length() {
              let vals = self.index.minhash_sigs[self.cursor].values()
              for i in 0..<vals.length() {
                put_u32_le(buf, vals[i])
              }
              self.cursor += 1
            } else {
              self.stage = SimHash
              self.cursor = 0
            }
          SimHash =>
            if self.cursor < self.index.simhash_fps.length() {
              put_u64_le(buf, self.index.simhash_fps[self.cursor])
              self.cursor += 1
            } else {
              self.stage = Bloom
              self.cursor = 0
            }
          Bloom =>
            match self.index.bloom {
              Some(bf) => {
                let words = bf.words()
                if self.cursor < words.length() {
                  put_u64_le(buf, words[self.cursor])
                  self.cursor += 1
                } else {
                  self.stage = Trailer
                  break
                }
              }
              None => {
                self.stage = Trailer
                break
              }
            }
          Trailer | Done => break
        }
      }
      let out = buf.to_bytes()
      self.crc.update(out[:])
      Some(out)
    }
  }
}

///|
/// Decode and integrity-check a persisted `DedupIndex` from bytes.
/// Verifies magic, format version, CRC32 checksum, and section lengths.
pub fn DedupIndex::from_bytes(data : BytesView) -> DedupIndex raise IndexError {
  let total = data.length()
  if total < INDEX_HEADER_BYTES + 4 {
    raise Truncated(
      "file too small (\{total} bytes; minimum is \{INDEX_HEADER_BYTES + 4})",
    )
  }
  let magic = b"MDUPIDX\x00"
  for i in 0..<8 {
    if data[i] != magic[i] {
      raise InvalidMagic("missing MDUPIDX magic header")
    }
  }
  let version = get_u32_le(data, 8)
  if version != INDEX_FORMAT_VERSION {
    raise UnsupportedVersion(found=version, supported=INDEX_FORMAT_VERSION)
  }

  // Verify trailing CRC32 before parsing payload
  let payload_end = total - 4
  let expected_crc = get_u32_le(data, payload_end)
  let actual_crc = @crc32.checksum(data[:payload_end])
  if actual_crc != expected_crc {
    raise CrcMismatch(expected=expected_crc, actual=actual_crc)
  }

  let mode_name = match mode_byte_to_name(data[12]) {
    Some(name) => name
    None => raise InvalidMagic("unknown mode identifier byte")
  }
  let flags = data[13].to_int()
  let verify_jaccard = (flags & 1) != 0
  let normalize = (flags & 2) != 0
  let threshold = get_u64_le(data, 16).reinterpret_as_double()
  let num_perm = get_i32_le(data, 24)
  let ngram = get_i32_le(data, 28)
  let max_hamming = get_i32_le(data, 32)
  let seed = get_u64_le(data, 36)
  let doc_count = get_i32_le(data, 44)
  let exact_count = get_i32_le(data, 48)
  let minhash_count = get_i32_le(data, 52)
  let simhash_count = get_i32_le(data, 56)
  let bloom_word_count = get_i32_le(data, 60)
  let bloom_k = get_i32_le(data, 64)
  let bloom_inserted = get_i32_le(data, 68)

  if doc_count < 0 ||
    exact_count < 0 ||
    minhash_count < 0 ||
    simhash_count < 0 ||
    bloom_word_count < 0 ||
    num_perm < 1 ||
    ngram < 1 {
    raise Truncated("invalid negative count or parameter in header")
  }

  let expected_bytes = INDEX_HEADER_BYTES.to_int64() +
    exact_count.to_int64() * 16L +
    minhash_count.to_int64() * num_perm.to_int64() * 4L +
    simhash_count.to_int64() * 8L +
    bloom_word_count.to_int64() * 8L
  if expected_bytes != payload_end.to_int64() {
    raise Truncated(
      "payload length mismatch (expected \{expected_bytes} bytes, found \{payload_end})",
    )
  }

  let mut pos = INDEX_HEADER_BYTES
  let exact_hashes : Array[(UInt64, UInt64)] = Array(capacity=exact_count)
  for _ in 0..<exact_count {
    let h1 = get_u64_le(data, pos)
    let h2 = get_u64_le(data, pos + 8)
    exact_hashes.push((h1, h2))
    pos += 16
  }
  let minhash_sigs : Array[@minhash.MinHashSignature] = Array(
    capacity=minhash_count,
  )
  for _ in 0..<minhash_count {
    let vals = FixedArray::make(num_perm, 0U)
    for j in 0..<num_perm {
      vals[j] = get_u32_le(data, pos)
      pos += 4
    }
    minhash_sigs.push(@minhash.MinHashSignature::from_values(vals))
  }
  let simhash_fps : Array[UInt64] = Array(capacity=simhash_count)
  for _ in 0..<simhash_count {
    simhash_fps.push(get_u64_le(data, pos))
    pos += 8
  }
  let bloom : @hash.BloomFilter? = if bloom_word_count > 0 {
    let words = FixedArray::make(bloom_word_count, 0UL)
    for i in 0..<bloom_word_count {
      words[i] = get_u64_le(data, pos)
      pos += 8
    }
    Some(@hash.BloomFilter::from_raw(words, bloom_k, bloom_inserted))
  } else {
    None
  }

  let header : IndexHeader = {
    version,
    mode_name,
    threshold,
    num_perm,
    ngram,
    max_hamming,
    seed,
    verify_jaccard,
    normalize,
    doc_count,
  }
  DedupIndex::from_parts(header, exact_hashes, minhash_sigs, simhash_fps, bloom)
}
