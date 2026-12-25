///|
/// Errors raised while decoding RFC 1952 Gzip streams.
#derive(Eq, Debug)
pub suberror GzipError {
  InvalidHeader(String)
  UnsupportedMethod(Byte)
  Truncated(String)
  InflateFailed(String)
  CrcMismatch(expected~ : UInt32, actual~ : UInt32)
  SizeMismatch(expected~ : UInt32, actual~ : UInt32)
}

///|
/// Check whether `data` starts with the RFC 1952 Gzip magic bytes (`0x1F 0x8B`).
pub fn is_gzip_magic(data : BytesView) -> Bool {
  data.length() >= 2 && data[0] == b'\x1F' && data[1] == b'\x8B'
}

///|
fn write_u32_le(buf : Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xFFU).to_byte())
  buf.write_byte(((v >> 8) & 0xFFU).to_byte())
  buf.write_byte(((v >> 16) & 0xFFU).to_byte())
  buf.write_byte(((v >> 24) & 0xFFU).to_byte())
}

///|
fn read_u16_le(data : BytesView, off : Int32) -> Int32 {
  data[off].to_int() | (data[off + 1].to_int() << 8)
}

///|
fn read_u32_le(data : BytesView, off : Int32) -> UInt32 {
  data[off].to_uint() |
  (data[off + 1].to_uint() << 8) |
  (data[off + 2].to_uint() << 16) |
  (data[off + 3].to_uint() << 24)
}

///|
/// Parse an RFC 1952 Gzip header starting at `data[0..]`.
/// Returns `Some(header_byte_len)` once the entire header is available,
/// or `None` if `data` does not yet contain the complete header (for streaming).
fn parse_header_len(data : BytesView) -> Int32? raise GzipError {
  let len = data.length()
  if len < 10 {
    return None
  }
  if data[0] != b'\x1F' || data[1] != b'\x8B' {
    raise InvalidHeader("missing gzip magic bytes 1f 8b")
  }
  if data[2] != b'\x08' {
    raise UnsupportedMethod(data[2])
  }
  let flg = data[3].to_int()
  if (flg & 0xE0) != 0 {
    raise InvalidHeader("reserved gzip header flags set")
  }
  let mut pos = 10
  // FEXTRA
  if (flg & 0x04) != 0 {
    if pos + 2 > len {
      return None
    }
    let xlen = read_u16_le(data, pos)
    pos += 2
    if pos + xlen > len {
      return None
    }
    pos += xlen
  }
  // FNAME (zero-terminated)
  if (flg & 0x08) != 0 {
    while pos < len && data[pos] != b'\x00' {
      pos += 1
    }
    if pos >= len {
      return None
    }
    pos += 1
  }
  // FCOMMENT (zero-terminated)
  if (flg & 0x10) != 0 {
    while pos < len && data[pos] != b'\x00' {
      pos += 1
    }
    if pos >= len {
      return None
    }
    pos += 1
  }
  // FHCRC (2-byte lower 16 bits of CRC32 of header bytes up to here)
  if (flg & 0x02) != 0 {
    if pos + 2 > len {
      return None
    }
    let expected_hcrc = read_u16_le(data, pos)
    let actual_hcrc = (@crc32.checksum(data[:pos]) & 0xFFFFU).reinterpret_as_int()
    if expected_hcrc != actual_hcrc {
      raise InvalidHeader("gzip header CRC16 mismatch")
    }
    pos += 2
  }
  Some(pos)
}

///|
/// Compress `data` into a single valid RFC 1952 Gzip member.
/// Compatible with `gzip`, `gunzip`, `zcat`, and Python's `gzip` module.
pub fn compress(data : BytesView) -> Bytes {
  let deflated = @flate.deflate_all(data)
  let crc = @crc32.checksum(data)
  let isize = data.length().reinterpret_as_uint()
  let out = Buffer(capacity=deflated.length() + 18)
  // RFC 1952 10-byte minimal header: ID1, ID2, CM=8(deflate), FLG=0, MTIME=0, XFL=0, OS=255
  let hdr = b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff"
  out.write_bytesview(hdr[:])
  out.write_bytesview(deflated[:])
  write_u32_le(out, crc)
  write_u32_le(out, isize)
  out.to_bytes()
}

///|
/// Decompress one or more concatenated RFC 1952 Gzip members in memory,
/// verifying every member's CRC32 and ISIZE trailer.
pub fn decompress(data : BytesView) -> Bytes raise GzipError {
  if data.length() == 0 {
    raise Truncated("empty gzip input")
  }
  let out = Buffer()
  let mut pos = 0
  let total = data.length()
  while pos < total {
    let slice = data[pos:]
    let hdr_len = match parse_header_len(slice) {
      Some(n) => n
      None => raise Truncated("truncated gzip header")
    }
    pos += hdr_len
    let res = @flate.inflate_prefix(data[pos:]) catch {
      e => raise InflateFailed(e.to_string())
    }
    pos += res.consumed
    if pos + 8 > total {
      raise Truncated("truncated gzip trailer")
    }
    let expected_crc = read_u32_le(data, pos)
    let expected_size = read_u32_le(data, pos + 4)
    pos += 8
    let actual_crc = @crc32.checksum(res.data[:])
    if actual_crc != expected_crc {
      raise CrcMismatch(expected=expected_crc, actual=actual_crc)
    }
    let actual_size = res.data.length().reinterpret_as_uint()
    if actual_size != expected_size {
      raise SizeMismatch(expected=expected_size, actual=actual_size)
    }
    out.write_bytesview(res.data[:])
  }
  out.to_bytes()
}

///|
enum StreamState {
  ReadHeader
  Inflating
  ReadTrailer
}

///|
/// Sans-IO streaming RFC 1952 Gzip decoder supporting concatenated multi-member
/// `.jsonl.gz` streams with bounded O(1) memory overhead.
pub struct StreamDecoder {
  mut state : StreamState
  mut pending : Bytes
  mut pending_off : Int32
  decoder : @flate.IncrementalDecoder
  mut crc : @crc32.Crc32
  mut member_size : UInt32
  mut member_count : Int32
  out_buf : FixedArray[Byte]
}

///|
/// Create a new streaming Gzip decoder with configurable output scratch buffer size.
pub fn StreamDecoder::new(buffer_size~ : Int32 = 65536) -> StreamDecoder {
  let bsize = if buffer_size < 1024 { 1024 } else { buffer_size }
  {
    state: ReadHeader,
    pending: b"",
    pending_off: 0,
    decoder: @flate.IncrementalDecoder(),
    crc: @crc32.Crc32(),
    member_size: 0U,
    member_count: 0,
    out_buf: FixedArray::make(bsize, b'\x00'),
  }
}

///|
fn StreamDecoder::append_pending(
  self : StreamDecoder,
  chunk : BytesView,
) -> Unit {
  if chunk.length() == 0 {
    return
  }
  let rem = self.pending.length() - self.pending_off
  if rem == 0 {
    self.pending = chunk.to_owned()
    self.pending_off = 0
  } else {
    let buf = Buffer(capacity=rem + chunk.length())
    buf.write_bytesview(self.pending[self.pending_off:])
    buf.write_bytesview(chunk)
    self.pending = buf.to_bytes()
    self.pending_off = 0
  }
}

///|
fn StreamDecoder::compact_if_empty(self : StreamDecoder) -> Unit {
  if self.pending_off >= self.pending.length() {
    self.pending = b""
    self.pending_off = 0
  }
}

///|
/// Feed the next compressed byte chunk and invoke `on_output` for each decompressed slice.
pub fn StreamDecoder::feed(
  self : StreamDecoder,
  chunk : BytesView,
  on_output : (BytesView) -> Unit,
) -> Unit raise GzipError {
  self.append_pending(chunk)
  for ;; {
    let rem = self.pending.length() - self.pending_off
    match self.state {
      ReadHeader => {
        if rem == 0 {
          break
        }
        match parse_header_len(self.pending[self.pending_off:]) {
          None => break
          Some(hlen) => {
            self.pending_off += hlen
            self.decoder.reset()
            self.crc = @crc32.Crc32()
            self.member_size = 0U
            self.state = Inflating
          }
        }
      }
      Inflating => {
        if rem == 0 {
          break
        }
        let step = self.decoder.step(
          self.pending[self.pending_off:],
          self.out_buf.mut_view(),
        ) catch {
          e => raise InflateFailed(e.to_string())
        }
        self.pending_off += step.consumed
        if step.produced > 0 {
          let produced_bytes = Bytes::from_array(self.out_buf[:step.produced])
          let view = produced_bytes[:]
          self.crc.update(view)
          self.member_size += step.produced.reinterpret_as_uint()
          on_output(view)
        }
        match step.status {
          @flate.Status::Done => self.state = ReadTrailer
          @flate.Status::NeedMoreOutput => continue
          @flate.Status::NeedMoreInput =>
            if step.consumed == 0 && step.produced == 0 {
              break
            }
        }
      }
      ReadTrailer => {
        if rem < 8 {
          break
        }
        let expected_crc = read_u32_le(self.pending[:], self.pending_off)
        let expected_size = read_u32_le(self.pending[:], self.pending_off + 4)
        self.pending_off += 8
        let actual_crc = self.crc.finish()
        if actual_crc != expected_crc {
          raise CrcMismatch(expected=expected_crc, actual=actual_crc)
        }
        if self.member_size != expected_size {
          raise SizeMismatch(expected=expected_size, actual=self.member_size)
        }
        self.member_count += 1
        self.state = ReadHeader
      }
    }
  }
  self.compact_if_empty()
}

///|
/// Verify that the stream ended cleanly on a member boundary with at least one member decoded.
pub fn StreamDecoder::finish(self : StreamDecoder) -> Int32 raise GzipError {
  let rem = self.pending.length() - self.pending_off
  match self.state {
    ReadHeader =>
      if rem > 0 {
        raise Truncated("trailing bytes after gzip stream")
      } else if self.member_count == 0 {
        raise Truncated("empty gzip stream")
      } else {
        self.member_count
      }
    Inflating => raise Truncated("unexpected EOF inside DEFLATE payload")
    ReadTrailer => raise Truncated("unexpected EOF inside gzip trailer")
  }
}
