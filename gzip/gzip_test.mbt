///|
test "gzip roundtrip single member and concatenated multi-member streams" {
  let part1 = b"{\"id\":0,\"text\":\"MoonBit gzip streaming codec\"}\n"
  let part2 = b"{\"id\":1,\"text\":\"Multi-member RFC 1952 stream support!\"}\n"
  let gz1 = @gzip.compress(part1[:])
  let gz2 = @gzip.compress(part2[:])
  assert_true(@gzip.is_gzip_magic(gz1[:]))

  // Single member roundtrip
  let dec1 = @gzip.decompress(gz1[:])
  assert_eq(dec1, part1)

  // Concatenate two gzip members (standard CommonCrawl/FineWeb .jsonl.gz layout)
  let buf = Buffer()
  buf.write_bytesview(gz1[:])
  buf.write_bytesview(gz2[:])
  let combined = buf.to_bytes()

  let expected_buf = Buffer()
  expected_buf.write_bytesview(part1[:])
  expected_buf.write_bytesview(part2[:])
  let expected = expected_buf.to_bytes()

  // Whole-buffer multi-member decompress
  let dec_all = @gzip.decompress(combined[:])
  assert_eq(dec_all, expected)

  // Incremental streaming decode feeding tiny 7-byte chunks across header/payload/trailer boundaries
  let sd = @gzip.StreamDecoder::new(buffer_size=1024)
  let out_buf = Buffer()
  let mut pos = 0
  while pos < combined.length() {
    let end = if pos + 7 < combined.length() {
      pos + 7
    } else {
      combined.length()
    }
    sd.feed(combined[pos:end], fn(chunk) { out_buf.write_bytesview(chunk) })
    pos = end
  }
  let members = sd.finish()
  assert_eq(members, 2)
  assert_eq(out_buf.to_bytes(), expected)
}

///|
test "gzip rejects corrupted CRC32 trailer" {
  let gz = @gzip.compress(b"integrity check payload"[:])
  let arr = gz.to_array()
  // Flip one bit in CRC32 trailer
  let idx = arr.length() - 6
  arr[idx] = (arr[idx].to_int() ^ 0x01).to_byte()
  let corrupted = Bytes::from_array(arr)
  try @gzip.decompress(corrupted[:]) catch {
    @gzip.GzipError::CrcMismatch(..) => ()
    _ => fail("expected CrcMismatch error")
  } noraise {
    _ => fail("expected corrupted gzip to fail")
  }
}
