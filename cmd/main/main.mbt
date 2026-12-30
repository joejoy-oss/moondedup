///|
struct CliOptions {
  mut subcommand : String
  mut input_path : String
  mut input_dir : String
  mut output_path : String
  mut clusters_path : String
  mut dropped_path : String
  mut report_path : String
  mut format : String
  mut field : String
  mut mode : String
  mut threshold : Double
  mut num_perm : Int32
  mut ngram : Int32
  mut max_hamming : Int32
  mut bloom_items : Int32
  mut bloom_fpr : Double
  mut verify_jaccard : Bool
  mut normalize : Bool
  mut keep_policy : String
  mut quality_filter : Bool
  mut min_chars : Int32
  mut redact_pii : Bool
  mut paragraph_dedup : Bool
  mut min_para_chars : Int32
  mut decontaminate_path : String
  mut save_index_path : String
  mut load_index_path : String
}

///|
fn CliOptions::default() -> CliOptions {
  {
    subcommand: "help",
    input_path: "",
    input_dir: "",
    output_path: "",
    clusters_path: "",
    dropped_path: "",
    report_path: "",
    format: "jsonl",
    field: "text",
    mode: "hybrid",
    threshold: 0.8,
    num_perm: 128,
    ngram: 5,
    max_hamming: 3,
    bloom_items: 100000,
    bloom_fpr: 0.001,
    verify_jaccard: true,
    normalize: true,
    keep_policy: "first",
    quality_filter: false,
    min_chars: 20,
    redact_pii: false,
    paragraph_dedup: false,
    min_para_chars: 40,
    decontaminate_path: "",
    save_index_path: "",
    load_index_path: "",
  }
}

///|
fn print_usage() -> Unit {
  let msg =
    #|moondedup — High-performance LLM corpus deduplication & quality filtering CLI (MoonBit)
    #|
    #|USAGE:
    #|  moondedup dedup (--input <IN> | --input-dir <DIR>) [--output <OUT>] [OPTIONS]
    #|  moondedup scurve [--threshold 0.8] [--num-perm 128]
    #|  moondedup help
    #|
    #|DEDUP OPTIONS:
    #|  -i, --input <PATH>          Input file path (JSONL, ChatML JSONL, or plain text; supports .gz)
    #|      --input-dir <DIR>       Directory of .jsonl / .jsonl.gz shards for cross-shard dedup (mutually exclusive with --input)
    #|  -o, --output <PATH>         Output file path for kept records (supports .gz)
    #|      --decontaminate <PATH>  Reference/eval file (.jsonl or .jsonl.gz) to remove overlapping train docs
    #|      --load-index <PATH>     Load persisted binary dedup index for incremental deduplication
    #|      --save-index <PATH>     Save compact binary dedup index (merges with --load-index if provided)
    #|      --format <FMT>          jsonl | chatml | text  (default: jsonl)
    #|      --field <KEY>           JSON text field name for jsonl format (default: text)
    #|      --mode <MODE>           hybrid | minhash | exact | bloom | simhash (default: hybrid)
    #|      --threshold <FLOAT>     MinHash Jaccard threshold in [0.05, 0.99] (default: 0.8)
    #|      --num-perm <INT>        Number of MinHash permutations (default: 128)
    #|      --ngram <INT>           Hybrid CJK/EN shingle n-gram size (default: 5)
    #|      --max-hamming <INT>     Max Hamming distance for simhash mode 0..=7 (default: 3)
    #|      --bloom-items <INT>     Expected items for bloom mode (default: 100000)
    #|      --bloom-fpr <FLOAT>     Target FPR for bloom mode (default: 0.001)
    #|      --no-verify             Skip signature Jaccard re-check inside LSH buckets
    #|      --no-normalize          Disable lowercase/punctuation normalization
    #|      --keep <POLICY>         first | longest | quality (default: first)
    #|      --quality-filter        Enable FineWeb/Gopher heuristic quality filtering
    #|      --min-chars <INT>       Minimum char count when quality-filter is on (default: 20)
    #|      --redact-pii            Redact emails, phones, IPv4, API keys, JWTs, private keys
    #|      --paragraph-dedup       Strip repeated boilerplate paragraphs across/within docs
    #|      --min-para-chars <INT>  Min normalized chars for paragraph dedup (default: 40)
    #|      --clusters <PATH>       Write duplicate clusters JSONL audit file
    #|      --dropped <PATH>        Write dropped records with reasons to JSONL file
    #|      --report <PATH>         Write structured JSON summary report
  println(msg)
}

///|
fn parse_args(args : Array[String]) -> Result[CliOptions, String] {
  let opts = CliOptions::default()
  if args.length() <= 1 {
    return Ok(opts)
  }
  let mut idx = 1
  let first = args[1]
  if first == "dedup" || first == "scurve" || first == "help" {
    opts.subcommand = first
    idx = 2
  } else if first == "-h" || first == "--help" {
    opts.subcommand = "help"
    return Ok(opts)
  } else {
    opts.subcommand = "dedup"
  }

  let next_val = fn(flag : String) -> Result[String, String] {
    if idx + 1 >= args.length() {
      Err("missing value for " + flag)
    } else {
      idx += 1
      Ok(args[idx])
    }
  }

  while idx < args.length() {
    let arg = args[idx]
    match arg {
      "-h" | "--help" => {
        opts.subcommand = "help"
        return Ok(opts)
      }
      "-i" | "--input" =>
        match next_val(arg) {
          Ok(v) => opts.input_path = v
          Err(e) => return Err(e)
        }
      "--input-dir" =>
        match next_val(arg) {
          Ok(v) => opts.input_dir = v
          Err(e) => return Err(e)
        }
      "-o" | "--output" =>
        match next_val(arg) {
          Ok(v) => opts.output_path = v
          Err(e) => return Err(e)
        }
      "--clusters" =>
        match next_val(arg) {
          Ok(v) => opts.clusters_path = v
          Err(e) => return Err(e)
        }
      "--dropped" =>
        match next_val(arg) {
          Ok(v) => opts.dropped_path = v
          Err(e) => return Err(e)
        }
      "--report" =>
        match next_val(arg) {
          Ok(v) => opts.report_path = v
          Err(e) => return Err(e)
        }
      "--format" =>
        match next_val(arg) {
          Ok(v) => opts.format = v
          Err(e) => return Err(e)
        }
      "--field" =>
        match next_val(arg) {
          Ok(v) => opts.field = v
          Err(e) => return Err(e)
        }
      "--mode" =>
        match next_val(arg) {
          Ok(v) => opts.mode = v
          Err(e) => return Err(e)
        }
      "--keep" =>
        match next_val(arg) {
          Ok(v) => opts.keep_policy = v
          Err(e) => return Err(e)
        }
      "--threshold" =>
        match next_val(arg) {
          Ok(v) =>
            opts.threshold = @string.parse_double(v) catch {
              _ => return Err("invalid --threshold float: " + v)
            }
          Err(e) => return Err(e)
        }
      "--bloom-fpr" =>
        match next_val(arg) {
          Ok(v) =>
            opts.bloom_fpr = @string.parse_double(v) catch {
              _ => return Err("invalid --bloom-fpr float: " + v)
            }
          Err(e) => return Err(e)
        }
      "--num-perm" =>
        match next_val(arg) {
          Ok(v) =>
            opts.num_perm = @string.parse_int(v) catch {
              _ => return Err("invalid --num-perm int: " + v)
            }
          Err(e) => return Err(e)
        }
      "--ngram" =>
        match next_val(arg) {
          Ok(v) =>
            opts.ngram = @string.parse_int(v) catch {
              _ => return Err("invalid --ngram int: " + v)
            }
          Err(e) => return Err(e)
        }
      "--max-hamming" =>
        match next_val(arg) {
          Ok(v) =>
            opts.max_hamming = @string.parse_int(v) catch {
              _ => return Err("invalid --max-hamming int: " + v)
            }
          Err(e) => return Err(e)
        }
      "--bloom-items" =>
        match next_val(arg) {
          Ok(v) =>
            opts.bloom_items = @string.parse_int(v) catch {
              _ => return Err("invalid --bloom-items int: " + v)
            }
          Err(e) => return Err(e)
        }
      "--min-chars" =>
        match next_val(arg) {
          Ok(v) =>
            opts.min_chars = @string.parse_int(v) catch {
              _ => return Err("invalid --min-chars int: " + v)
            }
          Err(e) => return Err(e)
        }
      "--no-verify" => opts.verify_jaccard = false
      "--no-normalize" => opts.normalize = false
      "--quality-filter" => opts.quality_filter = true
      "--redact-pii" => opts.redact_pii = true
      "--paragraph-dedup" => opts.paragraph_dedup = true
      "--min-para-chars" =>
        match next_val(arg) {
          Ok(v) =>
            opts.min_para_chars = @string.parse_int(v) catch {
              _ => return Err("invalid --min-para-chars int: " + v)
            }
          Err(e) => return Err(e)
        }
      "--decontaminate" =>
        match next_val(arg) {
          Ok(v) => opts.decontaminate_path = v
          Err(e) => return Err(e)
        }
      "--save-index" =>
        match next_val(arg) {
          Ok(v) => opts.save_index_path = v
          Err(e) => return Err(e)
        }
      "--load-index" =>
        match next_val(arg) {
          Ok(v) => opts.load_index_path = v
          Err(e) => return Err(e)
        }
      _ => return Err("unknown argument: " + arg)
    }
    idx += 1
  }
  Ok(opts)
}

///|
fn build_config(opts : CliOptions) -> Result[@lib.DedupConfig, String] {
  let mode : @lib.DedupMode = match opts.mode {
    "hybrid" => Hybrid
    "minhash" => MinHash
    "exact" => Exact
    "bloom" => ExactBloom(expected_items=opts.bloom_items, fpr=opts.bloom_fpr)
    "simhash" => SimHash(max_hamming=opts.max_hamming)
    other => return Err("unsupported --mode: " + other)
  }
  let keep_policy : @lib.KeepPolicy = match opts.keep_policy {
    "first" => First
    "longest" => Longest
    "quality" => HighestQuality
    other => return Err("unsupported --keep policy: " + other)
  }
  let q_default = @quality.QualityConfig::default()
  let q_cfg : @quality.QualityConfig = {
    ..q_default,
    min_chars: opts.min_chars,
  }
  Ok({
    mode,
    threshold: opts.threshold,
    num_perm: opts.num_perm,
    ngram: opts.ngram,
    verify_jaccard: opts.verify_jaccard,
    seed: 42UL,
    normalize: opts.normalize,
    quality_filter: opts.quality_filter,
    quality_config: q_cfg,
    keep_policy,
  })
}

///|
fn extract_line_text(
  line : String,
  format : String,
  field : String,
) -> Result[String, String] {
  match format {
    "text" => Ok(line)
    "jsonl" => {
      let parsed = @json.parse(line) catch { _ => return Err("invalid_json") }
      match parsed {
        Object(map) =>
          match map.get(field) {
            Some(String(s)) => Ok(s)
            _ => Err("missing_field")
          }
        _ => Err("json_not_object")
      }
    }
    "chatml" => {
      let parsed = @json.parse(line) catch { _ => return Err("invalid_json") }
      match @quality.extract_chatml_text(parsed) {
        Ok(s) => Ok(s)
        Err(_) => Err("invalid_chatml")
      }
    }
    _ => Err("unsupported_format")
  }
}

///|
fn run_scurve(opts : CliOptions) -> Unit {
  let p = @minhash.MinHashParams::from_threshold(
    opts.threshold,
    num_perm=opts.num_perm,
  )
  println(
    "MinHash LSH Optimal Parameters: threshold=\{p.threshold}, num_perm=\{p.num_perm} => bands=\{p.bands}, rows=\{p.rows}",
  )
  println("Jaccard(s)\tP(candidate)")
  let points = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.75, 0.8, 0.85, 0.9, 0.95]
  for s in points {
    let prob = @minhash.lsh_hit_probability(s, p.bands, p.rows)
    println("\{s}\t\t\{prob}")
  }
}

///|
fn apply_text_transforms(
  text : String,
  opts : CliOptions,
  pdedup : @lib.ParagraphDeduplicator?,
  pii_counts : Map[String, Int32]?,
) -> (String, Bool) {
  let mut cur = text
  let mut changed = false
  if opts.redact_pii {
    let r = @pii.redact_pii(cur)
    if r.total_redactions > 0 {
      cur = r.text
      changed = true
      match pii_counts {
        Some(acc) =>
          r.counts.each(fn(k, v) {
            let prev = match acc.get(k) {
              Some(p) => p
              None => 0
            }
            acc[k] = prev + v
          })
        None => ()
      }
    }
  }
  match pdedup {
    Some(pd) => {
      let (cleaned, removed) = pd.process(cur)
      if removed > 0 {
        cur = cleaned
        changed = true
      }
    }
    None => ()
  }
  (cur, changed)
}

///|
fn transform_output_line(
  line : String,
  opts : CliOptions,
  pdedup : @lib.ParagraphDeduplicator?,
) -> String {
  if !opts.redact_pii && !opts.paragraph_dedup {
    return line
  }
  match opts.format {
    "text" => {
      let (cleaned, _) = apply_text_transforms(line, opts, pdedup, None)
      cleaned
    }
    "jsonl" => {
      let parsed = @json.parse(line) catch { _ => return line }
      match parsed {
        Object(map) =>
          match map.get(opts.field) {
            Some(String(s)) => {
              let (cleaned, changed) = apply_text_transforms(
                s,
                opts,
                pdedup,
                None,
              )
              if !changed {
                line
              } else {
                let updated : Map[String, Json] = Map([])
                map.each(fn(k, v) { updated[k] = v })
                updated[opts.field] = Json::string(cleaned)
                Json::object(updated).stringify()
              }
            }
            _ => line
          }
        _ => line
      }
    }
    "chatml" => {
      let parsed = @json.parse(line) catch { _ => return line }
      match parsed {
        Object(map) =>
          match map.get("messages") {
            Some(Array(msgs)) => {
              let new_msgs : Array[Json] = []
              let mut any_changed = false
              for m in msgs {
                match m {
                  Object(mm) =>
                    match mm.get("content") {
                      Some(String(c)) => {
                        let (cleaned, changed) = apply_text_transforms(
                          c,
                          opts,
                          pdedup,
                          None,
                        )
                        if changed {
                          any_changed = true
                          let nm : Map[String, Json] = Map([])
                          mm.each(fn(k, v) { nm[k] = v })
                          nm["content"] = Json::string(cleaned)
                          new_msgs.push(Json::object(nm))
                        } else {
                          new_msgs.push(m)
                        }
                      }
                      _ => new_msgs.push(m)
                    }
                  _ => new_msgs.push(m)
                }
              }
              if !any_changed {
                line
              } else {
                let updated : Map[String, Json] = Map([])
                map.each(fn(k, v) { updated[k] = v })
                updated["messages"] = Json::array(new_msgs)
                Json::object(updated).stringify()
              }
            }
            _ => line
          }
        _ => line
      }
    }
    _ => line
  }
}

///|
async fn run_dedup(opts : CliOptions) -> Unit {
  let shard_paths = match
    resolve_input_shards(opts.input_path, opts.input_dir) {
    Ok(paths) => paths
    Err(msg) => {
      println("Error: " + msg)
      @env.exit(1)
    }
  }
  let config = match build_config(opts) {
    Ok(c) => c
    Err(msg) => {
      println("Error: " + msg)
      @env.exit(1)
    }
  }
  let t0 = @env.now()
  // Optional Pass 0: stream reference/eval file into compact DecontaminationIndex
  // (raw reference text is never retained in memory and never enters output).
  let decontam : @lib.DecontaminationIndex? = if opts.decontaminate_path.length() >
    0 {
    let idx = @lib.DecontaminationIndex::from_config(config)
    for_each_input_line(opts.decontaminate_path, fn(line) {
      match extract_line_text(line, opts.format, opts.field) {
        Ok(text) => {
          let ref_text = if opts.redact_pii {
            @pii.redact_pii(text).text
          } else {
            text
          }
          ignore(idx.add_reference(ref_text))
        }
        Err(_) => ()
      }
    })
    Some(idx)
  } else {
    None
  }
  let loaded_index : @lib.DedupIndex? = if opts.load_index_path.length() > 0 {
    match load_index_file(opts.load_index_path) {
      Ok(idx) => Some(idx)
      Err(msg) => {
        println("Error: " + msg)
        @env.exit(1)
      }
    }
  } else {
    None
  }
  let retain_for_save = opts.save_index_path.length() > 0
  let engine = match loaded_index {
    Some(base) =>
      @lib.StreamingEngine::with_index(
        base,
        config~,
        decontaminator=decontam,
        retain_for_save~,
      ) catch {
        e => {
          println("Error: " + e.message())
          @env.exit(1)
        }
      }
    None =>
      @lib.StreamingEngine::new(
        config~,
        decontaminator=decontam,
        retain_for_save~,
      )
  }
  let pdedup_cfg : @lib.ParagraphDedupConfig = {
    min_paragraph_chars: opts.min_para_chars,
    normalize: opts.normalize,
    split_lines: false,
  }
  let pdedup1 : @lib.ParagraphDeduplicator? = if opts.paragraph_dedup {
    Some(@lib.ParagraphDeduplicator::new(config=pdedup_cfg))
  } else {
    None
  }
  let pii_counts : Map[String, Int32] = Map([])

  // Pass 1: Streaming ingest across all sorted shards (plain or .gz; raw text never retained)
  let mut line_count = 0
  let mut input_bytes = 0L
  for shard_path in shard_paths {
    for_each_input_line(shard_path, fn(line) {
      input_bytes += line.length().to_int64() + 1L
      line_count += 1
      match extract_line_text(line, opts.format, opts.field) {
        Ok(text) => {
          let (cleaned, _) = apply_text_transforms(
            text,
            opts,
            pdedup1,
            Some(pii_counts),
          )
          ignore(engine.ingest(cleaned))
        }
        Err(tag) => ignore(engine.ingest_rejected(tag))
      }
    })
  }

  let t1 = @env.now()
  let result = engine.finalize()
  let t2 = @env.now()

  // Pass 2: Streaming write kept records (plain or .gz) and optional dropped records
  if opts.output_path.length() > 0 || opts.dropped_path.length() > 0 {
    let pdedup2 : @lib.ParagraphDeduplicator? = if opts.paragraph_dedup {
      Some(@lib.ParagraphDeduplicator::new(config=pdedup_cfg))
    } else {
      None
    }
    let out_sink : LineSink? = if opts.output_path.length() > 0 {
      Some(LineSink::open(opts.output_path))
    } else {
      None
    }
    let drop_sink : LineSink? = if opts.dropped_path.length() > 0 {
      Some(LineSink::open(opts.dropped_path))
    } else {
      None
    }

    let mut doc_id = 0
    for shard_path in shard_paths {
      for_each_input_line(shard_path, async fn(line) {
        // Advance Pass-2 paragraph state identically to Pass 1 to keep outputs deterministic
        let emitted_line = transform_output_line(line, opts, pdedup2)
        if doc_id < result.keep_mask.length() {
          if result.keep_mask[doc_id] {
            match out_sink {
              Some(s) => s.write_line(emitted_line)
              None => ()
            }
          } else {
            match drop_sink {
              Some(s) => {
                let entry = Json::object({
                  "doc_id": Json::number(doc_id.to_double()),
                  "reason": Json::string(result.drop_reasons[doc_id]),
                  "raw": Json::string(line),
                })
                s.write_line(entry.stringify())
              }
              None => ()
            }
          }
        }
        doc_id += 1
      })
    }
    match out_sink {
      Some(s) => s.close()
      None => ()
    }
    match drop_sink {
      Some(s) => s.close()
      None => ()
    }
  }

  // Optional duplicate clusters JSONL export (plain or .gz)
  if opts.clusters_path.length() > 0 {
    let cs = LineSink::open(opts.clusters_path)
    for c in result.clusters {
      cs.write_line(c.to_json().stringify())
    }
    cs.close()
  }

  // Optional incremental index persistence (compact binary + CRC32)
  let saved_index_docs = if opts.save_index_path.length() > 0 {
    let merged_index = engine.export_index(result)
    save_index_file(opts.save_index_path, merged_index)
    merged_index.doc_count()
  } else {
    0
  }

  let t3 = @env.now()
  let total_ms = (t3 - t0).to_double()
  let ingest_ms = (t1 - t0).to_double()
  let cluster_ms = (t2 - t1).to_double()
  let write_ms = (t3 - t2).to_double()
  let r = result.report

  let pii_obj : Map[String, Json] = Map([])
  let mut pii_total = 0
  pii_counts.each(fn(k, v) {
    pii_obj[k] = Json::number(v.to_double())
    pii_total += v
  })
  let para_json = match pdedup1 {
    Some(pd) => pd.stats().to_json()
    None => Json::null()
  }

  let decontam_refs = match decontam {
    Some(d) => d.ref_count()
    None => 0
  }
  let loaded_index_docs = match loaded_index {
    Some(idx) => idx.doc_count()
    None => 0
  }
  let shards_json : Array[Json] = []
  for p in shard_paths {
    shards_json.push(Json::string(p))
  }

  let full_report = Json::object({
    "mode": Json::string(opts.mode),
    "format": Json::string(opts.format),
    "keep_policy": Json::string(opts.keep_policy),
    "redact_pii": Json::boolean(opts.redact_pii),
    "paragraph_dedup": Json::boolean(opts.paragraph_dedup),
    "shards_processed": Json::number(shard_paths.length().to_double()),
    "shards": Json::array(shards_json),
    "decontaminate_ref_docs": Json::number(decontam_refs.to_double()),
    "loaded_index_docs": Json::number(loaded_index_docs.to_double()),
    "saved_index_docs": Json::number(saved_index_docs.to_double()),
    "input_bytes": Json::number(input_bytes.to_double()),
    "elapsed_ms": Json::number(total_ms),
    "ingest_ms": Json::number(ingest_ms),
    "cluster_ms": Json::number(cluster_ms),
    "write_ms": Json::number(write_ms),
    "pii_redactions": Json::object(pii_obj),
    "paragraph_stats": para_json,
    "summary": r.to_json(),
  })

  if opts.report_path.length() > 0 {
    @fs.write_text(opts.report_path, full_report.stringify(indent=2) + "\n")
  }

  println(
    "moondedup completed (\{opts.mode}, \{shard_paths.length()} shard(s), \{line_count} docs)",
  )
  let dropped_hist = r.dropped_historical_exact + r.dropped_historical_near
  println(
    "  kept: \{r.kept_docs} / \{r.total_docs} (dropped \{r.total_docs - r.kept_docs}: exact=\{r.dropped_exact}, near=\{r.dropped_near}, historical=\{dropped_hist}, decontaminated=\{r.dropped_decontaminated}, quality=\{r.dropped_quality})",
  )
  println(
    "  clusters: \{r.cluster_count} (exact=\{r.exact_clusters}, near=\{r.near_clusters}, bands=\{r.bands}, rows=\{r.rows})",
  )
  if loaded_index_docs > 0 || saved_index_docs > 0 {
    println(
      "  index: loaded=\{loaded_index_docs} docs, saved=\{saved_index_docs} docs (historical_exact=\{r.dropped_historical_exact}, historical_near=\{r.dropped_historical_near})",
    )
  }
  if decontam_refs > 0 {
    println(
      "  decontaminate: indexed \{decontam_refs} reference docs, dropped \{r.dropped_decontaminated} overlapping train docs",
    )
  }
  if opts.redact_pii {
    println("  pii_redactions: \{pii_total}")
  }
  match pdedup1 {
    Some(pd) => {
      let st = pd.stats()
      println(
        "  paragraph_dedup: removed \{st.removed_paragraphs} / \{st.total_paragraphs} paragraphs across \{st.modified_docs} docs",
      )
    }
    None => ()
  }
  println(
    "  timing: total=\{total_ms}ms (ingest=\{ingest_ms}ms, cluster=\{cluster_ms}ms, write=\{write_ms}ms)",
  )
}

///|
async fn main {
  let args = @env.args()
  let opts = match parse_args(args) {
    Ok(o) => o
    Err(msg) => {
      println("Argument error: " + msg)
      print_usage()
      @env.exit(1)
    }
  }
  match opts.subcommand {
    "help" => print_usage()
    "scurve" => run_scurve(opts)
    "dedup" => run_dedup(opts)
    other => {
      println("Unknown subcommand: " + other)
      print_usage()
      @env.exit(1)
    }
  }
}
