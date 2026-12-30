///|
/// Stream non-empty lines from either a plain text/JSONL file or a Gzip-compressed
/// (`.gz`, including multi-member `.jsonl.gz`) file with bounded O(1) memory.
async fn for_each_input_line(
  path : String,
  on_line : async (String) -> Unit,
) -> Unit {
  let file = @fs.open(path, mode=@fs.Mode::ReadOnly)
  let is_gz = match file.peek() {
    Some(first) => @gzip.is_gzip_magic(first) || path.has_suffix(".gz")
    None => false
  }
  if !is_gz {
    for ;; {
      match file.text.read_line() {
        None => break
        Some(raw_line) => {
          let line = raw_line.trim_end(chars="\r\n").to_owned()
          if line.length() > 0 {
            on_line(line)
          }
        }
      }
    }
    file.close()
    return
  }

  // Streaming RFC 1952 Gzip line reader
  let decoder = @gzip.StreamDecoder::new(buffer_size=65536)
  let line_buf = Buffer(capacity=4096)
  let chunk_lines : Array[String] = []
  let push_buffered_line = fn() {
    let raw_bytes = line_buf.to_bytes()
    line_buf.reset()
    let mut end = raw_bytes.length()
    if end > 0 && raw_bytes[end - 1] == b'\r' {
      end -= 1
    }
    if end > 0 {
      chunk_lines.push(@utf8.decode_lossy(raw_bytes[:end]))
    }
  }
  for ;; {
    match file.read() {
      None => break
      Some(chunk) => {
        decoder.feed(chunk[:], fn(decompressed) {
          let mut start = 0
          let n = decompressed.length()
          for i in 0..<n {
            if decompressed[i] == b'\n' {
              if i > start {
                line_buf.write_bytesview(decompressed[start:i])
              }
              push_buffered_line()
              start = i + 1
            }
          }
          if start < n {
            line_buf.write_bytesview(decompressed[start:n])
          }
        })
        for line in chunk_lines {
          on_line(line)
        }
        chunk_lines.clear()
      }
    }
  }
  ignore(decoder.finish())
  if line_buf.length() > 0 {
    push_buffered_line()
    for line in chunk_lines {
      on_line(line)
    }
  }
  file.close()
}

///|
/// Write a single diagnostic or summary line to `stderr` so `stdout` stays clean
/// when streaming records via `--output -`.
async fn write_stderr_line(msg : String) -> Unit {
  let encoded = @utf8.encode(msg + "\n")
  @stdio.stderr.write(encoded[:])
}

///|
/// Stream non-empty lines from `stdin` with bounded O(1) memory.
/// Automatically detects Gzip-compressed streams via RFC 1952 magic bytes (`0x1f 0x8b`)
/// and transparently falls back to plain UTF-8 line streaming otherwise.
async fn for_each_stdin_line(on_line : async (String) -> Unit) -> Unit {
  let is_gz = match @stdio.stdin.peek() {
    Some(first) => @gzip.is_gzip_magic(first)
    None => return
  }
  let line_buf = Buffer(capacity=4096)
  let chunk_lines : Array[String] = []
  let push_buffered_line = fn() {
    let raw_bytes = line_buf.to_bytes()
    line_buf.reset()
    let mut end = raw_bytes.length()
    if end > 0 && raw_bytes[end - 1] == b'\r' {
      end -= 1
    }
    if end > 0 {
      chunk_lines.push(@utf8.decode_lossy(raw_bytes[:end]))
    }
  }
  let feed_plain_bytes = fn(data : BytesView) {
    let mut start = 0
    let n = data.length()
    for i in 0..<n {
      if data[i] == b'\n' {
        if i > start {
          line_buf.write_bytesview(data[start:i])
        }
        push_buffered_line()
        start = i + 1
      }
    }
    if start < n {
      line_buf.write_bytesview(data[start:n])
    }
  }

  if !is_gz {
    for ;; {
      match @stdio.stdin.read() {
        None => break
        Some(chunk) => {
          feed_plain_bytes(chunk[:])
          for line in chunk_lines {
            on_line(line)
          }
          chunk_lines.clear()
        }
      }
    }
  } else {
    let decoder = @gzip.StreamDecoder::new(buffer_size=65536)
    for ;; {
      match @stdio.stdin.read() {
        None => break
        Some(chunk) => {
          decoder.feed(chunk[:], feed_plain_bytes)
          for line in chunk_lines {
            on_line(line)
          }
          chunk_lines.clear()
        }
      }
    }
    ignore(decoder.finish())
  }
  if line_buf.length() > 0 {
    push_buffered_line()
    for line in chunk_lines {
      on_line(line)
    }
  }
}

///|
enum SinkTarget {
  FileSink(@fs.File, @io.BufferedWriter[@fs.File])
  StdoutSink(@io.BufferedWriter[@stdio.Output])
}

///|
/// Transparent line writer supporting plain files, chunked multi-member `.gz` files,
/// and `stdout` (`-`).
struct LineSink {
  target : SinkTarget
  gzip_mode : Bool
  gz_chunk_buf : Buffer
  gz_flush_threshold : Int32
}

///|
async fn LineSink::open(path : String) -> LineSink {
  if path == "-" {
    let writer = @io.BufferedWriter(@stdio.stdout, size=65536)
    return {
      target: StdoutSink(writer),
      gzip_mode: false,
      gz_chunk_buf: Buffer(capacity=0),
      gz_flush_threshold: 262144,
    }
  }
  let file = @fs.open(
    path,
    mode=@fs.Mode::WriteOnly,
    create_mode=@fs.CreateMode::CreateOrTruncate,
  )
  let writer = @io.BufferedWriter(file, size=65536)
  let gzip_mode = path.has_suffix(".gz")
  {
    target: FileSink(file, writer),
    gzip_mode,
    gz_chunk_buf: Buffer(capacity=if gzip_mode { 262144 } else { 0 }),
    gz_flush_threshold: 262144,
  }
}

///|
async fn LineSink::write_bytes(self : LineSink, data : BytesView) -> Unit {
  match self.target {
    FileSink(_, writer) => writer.write(data)
    StdoutSink(writer) => writer.write(data)
  }
}

///|
async fn LineSink::flush_gzip_member(self : LineSink) -> Unit {
  if self.gz_chunk_buf.length() == 0 {
    return
  }
  let raw = self.gz_chunk_buf.to_bytes()
  self.gz_chunk_buf.reset()
  let gz_frame = @gzip.compress(raw[:])
  self.write_bytes(gz_frame[:])
}

///|
async fn LineSink::write_line(self : LineSink, line : String) -> Unit {
  let encoded = @utf8.encode(line + "\n")
  if self.gzip_mode {
    self.gz_chunk_buf.write_bytesview(encoded[:])
    if self.gz_chunk_buf.length() >= self.gz_flush_threshold {
      self.flush_gzip_member()
    }
  } else {
    self.write_bytes(encoded[:])
  }
}

///|
async fn LineSink::close(self : LineSink) -> Unit {
  if self.gzip_mode {
    self.flush_gzip_member()
  }
  match self.target {
    FileSink(file, writer) => {
      writer.flush()
      file.close()
    }
    StdoutSink(writer) => writer.flush()
  }
}

///|
fn trim_trailing_slashes(path : String) -> String {
  let mut end = path.length()
  while end > 1 && path.code_unit_at(end - 1) == 0x2F {
    end -= 1
  }
  if end == path.length() {
    path
  } else {
    path.unsafe_substring(start=0, end~)
  }
}

///|
/// Resolve input shard paths from `--input` or `--input-dir`.
/// Enforces mutual exclusion, validates directory existence/kind, sorts matching
/// `.jsonl` and `.jsonl.gz` files deterministically, and returns clear errors
/// on empty directories or directories with no matching shards.
async fn resolve_input_shards(
  input_path : String,
  input_dir : String,
) -> Result[Array[String], String] {
  let has_file = input_path.length() > 0
  let has_dir = input_dir.length() > 0
  if has_file && has_dir {
    return Err(
      "--input and --input-dir are mutually exclusive; specify only one",
    )
  }
  if !has_file && !has_dir {
    return Err("either --input <PATH> or --input-dir <DIR> is required")
  }
  if has_file {
    return Ok([input_path])
  }
  let dir = trim_trailing_slashes(input_dir)
  if !@fs.exists(dir) {
    return Err("input directory does not exist: " + input_dir)
  }
  let kind = @fs.kind(dir) catch {
    _ => return Err("failed to inspect --input-dir path: " + input_dir)
  }
  match kind {
    @fs.FileKind::Directory => ()
    _ => return Err("--input-dir path is not a directory: " + input_dir)
  }
  let entries = @fs.readdir(
    dir,
    include_hidden=false,
    include_special=false,
    sort=true,
  ) catch {
    _ => return Err("failed to read directory: " + input_dir)
  }
  if entries.length() == 0 {
    return Err("input directory is empty: " + input_dir)
  }
  let candidates = @lib.select_sorted_shards(entries)
  let shard_paths : Array[String] = []
  let prefix = if dir == "/" { "/" } else { dir + "/" }
  for name in candidates {
    let full = prefix + name
    let fk = @fs.kind(full) catch { _ => continue }
    match fk {
      @fs.FileKind::Directory => continue
      _ => shard_paths.push(full)
    }
  }
  if shard_paths.length() == 0 {
    return Err("no .jsonl or .jsonl.gz files found in directory: " + input_dir)
  }
  Ok(shard_paths)
}

///|
/// Stream-write a compact binary `DedupIndex` to `path` in ~32 KB chunks with O(1) buffer memory.
async fn save_index_file(path : String, index : @lib.DedupIndex) -> Unit {
  let file = @fs.open(
    path,
    mode=@fs.Mode::WriteOnly,
    create_mode=@fs.CreateMode::CreateOrTruncate,
  )
  let writer = @io.BufferedWriter(file, size=65536)
  let encoder = @lib.IndexEncoder::new(index, chunk_size=32768)
  for ;; {
    match encoder.next_chunk() {
      None => break
      Some(chunk) => writer.write(chunk[:])
    }
  }
  writer.flush()
  file.close()
}

///|
/// Load and integrity-check a persisted binary `DedupIndex` from `path`.
async fn load_index_file(path : String) -> Result[@lib.DedupIndex, String] {
  if !@fs.exists(path) {
    return Err("index file does not exist: " + path)
  }
  let bytes = @fs.read_binary(path) catch {
    _ => return Err("failed to read index file: " + path)
  }
  let idx = @lib.DedupIndex::from_bytes(bytes[:]) catch {
    e => return Err(e.message())
  }
  Ok(idx)
}
