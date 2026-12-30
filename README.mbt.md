# moondedup

High-performance **LLM corpus deduplication, PII redaction, and quality filtering engine** written in pure MoonBit 1.0 (zero external dependencies).

Provides both:
1. A **target-neutral, Sans-IO core library** (`native`, `wasm`, `wasm-gc`, `js`) implementing Exact 128-bit hashing, Fixed-Memory Bloom Filter, zero-allocation Hybrid CJK/EN Shingling, division-free Mersenne-prime MinHash + LSH + Union-Find clustering, 64-bit SimHash pigeonhole indexing, cross-document paragraph dedup, linear-time PII/secret redaction, RFC 1952 streaming Gzip codec, and FineWeb/Gopher heuristic quality filters + ChatML validation.
2. A **~1.1 MB standalone Native streaming CLI** (`cmd/main`) that transparently processes plain and `.jsonl.gz` (multi-member Gzip) corpora in two streaming passes without loading raw corpora into RAM.

---

## Architecture (Sans-IO Layered Packages)

| Package | Targets | Responsibility |
| :--- | :--- | :--- |
| `joejoy-oss/moondedup/hash` | `native`, `wasm`, `wasm-gc`, `js` | SplitMix64 mixer, 64/128-bit hashing, branchless SWAR popcount, optimal-sizing `BloomFilter` |
| `joejoy-oss/moondedup/shingle` | `native`, `wasm`, `wasm-gc`, `js` | Unicode/full-width normalizer, **zero-alloc Hybrid CJK + EN shingler**, exact Jaccard oracle |
| `joejoy-oss/moondedup/minhash` | `native`, `wasm`, `wasm-gc`, `js` | Optimal `(bands, rows)` LSH S-curve solver, Mersenne-prime ($2^{31}-1$) `MinHasher`, verified `LshIndex`, `UnionFind` |
| `joejoy-oss/moondedup/simhash` | `native`, `wasm`, `wasm-gc`, `js` | 64-bit Charikar `simhash64` and zero-false-negative pigeonhole multi-band `SimHashIndex` |
| `joejoy-oss/moondedup/quality` | `native`, `wasm`, `wasm-gc`, `js` | FineWeb/Gopher heuristic quality filter & composite scorer, ChatML schema validator |
| `joejoy-oss/moondedup/pii` | `native`, `wasm`, `wasm-gc`, `js` | Linear-time scanner & redactor for emails, phones, IPv4, API keys, JWTs, PEM private keys |
| `joejoy-oss/moondedup/gzip` | `native`, `wasm`, `wasm-gc`, `js` | Pure-MoonBit RFC 1952 Gzip `compress` / `decompress` & Sans-IO multi-member `StreamDecoder` |
| `joejoy-oss/moondedup` | `native`, `wasm`, `wasm-gc`, `js` | High-level `StreamingEngine`, `ParagraphDeduplicator`, and `dedup_texts` facade |
| `joejoy-oss/moondedup/cmd/main` | `native` | Two-pass streaming plain + `.jsonl.gz` CLI (`dedup`, `scurve`, `help`) & JSON audit reports |

---

## Quick Start (Library API)

Every `mbt check` snippet below is type-checked and executed directly by `moon test`.

```mbt check
///|
test "readme_quickstart" {
  let docs = [
    "Large language model pretraining relies on corpus deduplication to reduce memorization and improve generalization.",
    "LARGE language model pretraining relies on corpus deduplication, to reduce memorization and improve generalization!!",
    "Large language model pretraining relies on corpus deduplication to reduce memorization and improve generalization across benchmarks.",
    "在人工智能基础设施中，流式语料清洗和近似去重工具能够显著减少分布式训练的显存和算力浪费，提升模型收敛速度。",
    "在人工智能基础设施中，流式语料清洗和近似去重工具能够显著减少分布式训练的显存和算力浪费，加快模型收敛速度。",
    "PostgreSQL uses multiversion concurrency control for concurrent snapshot isolation.",
  ]
  let res = @moondedup.dedup_texts(docs, config={
    ..@moondedup.DedupConfig::default(),
    mode: Hybrid,
    threshold: 0.7,
    ngram: 4,
    keep_policy: Longest,
  })
  assert_eq(res.report.total_docs, 6)
  assert_eq(res.report.kept_docs, 3)
  assert_eq(res.report.dropped_exact, 1)
  assert_eq(res.report.dropped_near, 2)
}
```

---

## Quick Start (Native Streaming CLI)

### Build Release Binary

```bash
moon build --target native --release
# Artifact: _build/native/release/build/cmd/main/main.exe (~1.1 MB)
```

### 1. Deduplicate Bilingual JSONL / `.jsonl.gz` with PII Redaction, Paragraph Dedup & Quality Filter

```bash
./_build/native/release/build/cmd/main/main.exe dedup \
  --input examples/sample_corpus.jsonl \
  --output /tmp/clean.jsonl.gz \
  --clusters /tmp/clusters.jsonl \
  --dropped /tmp/dropped.jsonl \
  --report /tmp/report.json \
  --mode hybrid \
  --threshold 0.7 \
  --ngram 4 \
  --keep longest \
  --quality-filter \
  --redact-pii \
  --paragraph-dedup
```

### 2. Deduplicate & Validate ChatML SFT Dataset

```bash
./_build/native/release/build/cmd/main/main.exe dedup \
  --input examples/sample_chatml.jsonl \
  --output /tmp/chatml_clean.jsonl \
  --format chatml \
  --mode hybrid \
  --threshold 0.75 \
  --quality-filter
```

### 3. Benchmark Decontamination (`--decontaminate`)

Stream a held-out evaluation reference set (`.jsonl` or `.jsonl.gz`, using the same `--field` / `--format` and `--threshold`) into a compact signature index (no raw reference text retained) and remove overlapping training samples. Reference documents never enter the output; removed training records are logged with `"reason": "decontaminated:ref=<id>"` in `--dropped` and counted as `summary.dropped_decontaminated` (with `decontaminate_ref_docs` at top level) in `--report`:

```bash
./_build/native/release/build/cmd/main/main.exe dedup \
  --input examples/sample_corpus.jsonl \
  --decontaminate examples/sample_eval.jsonl \
  --output /tmp/decontaminated.jsonl \
  --dropped /tmp/decontaminated_dropped.jsonl \
  --report /tmp/decontaminated_report.json \
  --threshold 0.7 \
  --ngram 4
```

### 4. Multi-Shard Directory Cross-File Deduplication (`--input-dir`)

Scan all `.jsonl` and `.jsonl.gz` shards inside a directory in deterministic sorted order and deduplicate globally across shards (`--keep` policy applies across all shards). Mutually exclusive with `--input`; fails with a clear error on empty directories or directories with no matching `.jsonl` / `.jsonl.gz` files. The JSON report includes `shards_processed` and the sorted `shards` list:

```bash
./_build/native/release/build/cmd/main/main.exe dedup \
  --input-dir /path/to/corpus_shards \
  --output /tmp/merged_clean.jsonl.gz \
  --clusters /tmp/clusters.jsonl \
  --dropped /tmp/dropped.jsonl \
  --report /tmp/report.json \
  --mode hybrid \
  --threshold 0.8 \
  --keep longest
```

### 5. Incremental Index Persistence (`--save-index` / `--load-index`)

Persist deduplication state (128-bit exact hashes, MinHash signatures, SimHash fingerprints, or Bloom Filter bitset) into a compact, versioned, CRC32-verified binary file (`MDUPIDX`) streamed to disk. Load a historical index on subsequent batches to deduplicate against both history and within-batch duplicates, or combine `--load-index` and `--save-index` for rolling incremental updates. Mismatched parameters (`--mode`, `--threshold`, `--ngram`, `--num-perm`, `--max-hamming`, `--no-normalize`) or corrupted files fail immediately with a clear error. Historical drops are tagged `historical_exact` / `historical_near:*` in `--dropped` and counted as `summary.dropped_historical` (`dropped_historical_exact`, `dropped_historical_near`) with top-level `loaded_index_docs` and `saved_index_docs` in `--report`:

```bash
# Batch 1: deduplicate and save compact binary index
./_build/native/release/build/cmd/main/main.exe dedup \
  --input batch1.jsonl \
  --output batch1_clean.jsonl \
  --save-index /tmp/corpus.idx \
  --mode hybrid --threshold 0.8

# Batch 2: load historical index, drop cross-batch duplicates, and save rolled-up index
./_build/native/release/build/cmd/main/main.exe dedup \
  --input batch2.jsonl \
  --load-index /tmp/corpus.idx \
  --save-index /tmp/corpus_v2.idx \
  --output batch2_clean.jsonl \
  --dropped /tmp/batch2_dropped.jsonl \
  --report /tmp/batch2_report.json \
  --mode hybrid --threshold 0.8
```

### 6. Unix Pipes (`--input -` / `--output -`) & Audit Report Metrics

Stream directly through Unix pipelines without temporary files. Both plain UTF-8 and gzip-compressed `stdin` streams (auto-detected via RFC 1952 magic bytes) are supported. To avoid buffering raw corpus text in RAM on non-rereadable `stdin`, `--input -` executes in **single-pass online streaming mode** (retaining only compact hashes/signatures and requiring `--keep first`; use `--input <file>` or `--input-dir <dir>` for two-pass `--keep longest` / `--keep quality`). When `--output -` is set, kept records stream cleanly to `stdout` while all human summary logs are routed to `stderr`:

```bash
# Plain JSONL stdin -> stdout pipe (keeps stdout 100% valid JSONL; logs go to stderr)
cat examples/sample_corpus.jsonl | \
  ./_build/native/release/build/cmd/main/main.exe dedup \
    --input - \
    --output - \
    --report /tmp/pipe_report.json \
    --threshold 0.7 --ngram 4 \
  > /tmp/pipe_clean.jsonl

# Gzip-compressed stdin stream -> stdout pipe (with decontamination & rolling index)
gzip -c examples/sample_corpus.jsonl | \
  ./_build/native/release/build/cmd/main/main.exe dedup \
    --input - --output - \
    --decontaminate examples/sample_eval.jsonl \
    --save-index /tmp/pipe.idx \
    --report /tmp/pipe_gz_report.json \
    --threshold 0.7 --ngram 4 \
  > /tmp/pipe_gz_clean.jsonl
```

Every `--report <PATH>` JSON summary automatically includes **token savings estimation** and **language breakdown**:

* **Token estimation rule** (`summary.estimated_tokens_total`, `estimated_tokens_kept`, `estimated_tokens_saved`, `estimated_token_save_ratio`):
  * Each CJK / Kana / Hangul character counts as **1 token**.
  * All other non-whitespace characters count at **4 characters per token, rounded up** (`(other_non_ws + 3) / 4`).
* **Language classification rule** (`summary.language_counts` and `summary.language_ratios` across `zh`, `en`, `mixed`, `other`):
  * Compare token-equivalent Han ideograph weight (`han_weight = han * 4`) against Latin letter count (`latin`):
  * `han == 0 && latin == 0` → `other`
  * `han_weight / (han_weight + latin) >= 0.8` → `zh`
  * `latin / (han_weight + latin) >= 0.8` → `en`
  * Otherwise (both Chinese and English exceed 20% of token-equivalent script mass) → `mixed`

### 7. Inspect Optimal LSH `(bands, rows)` and Theoretical S-Curve

```bash
./_build/native/release/build/cmd/main/main.exe scurve --threshold 0.8 --num-perm 128
```

---

## Verification & Benchmarks

See [BENCHMARKS.md](BENCHMARKS.md) for full methodology and optimization deltas.

### Multi-Target Static Checks & Oracle Tests

```bash
moon check --deny-warn --target all
moon test --deny-warn --target native
moon test --deny-warn --target wasm-gc
moon test --deny-warn --target js
moon bench --target native --release shingle
moon bench --target native --release minhash
```

### Measured Highlights (Release Native, Single Core)

* **Microbenchmarks (`moon bench`)**:
  * Zero-alloc bilingual shingling: **2.73 µs** (2.75× faster than allocating tokenizer)
  * 128-perm MinHash signature (100 shingles): **19.13 µs** (~52k signatures/sec)
* **50 MB Bilingual Scale & Peak RSS (`scripts/scale_benchmark.py`, 65,778 docs)**:
  * `bloom`: **2.03 s** (**24.59 MB/s**, **32,346 docs/s**, **12.9 MB Peak RSS**)
  * `exact`: **2.06 s** (**24.32 MB/s**, **31,993 docs/s**, **15.4 MB Peak RSS**)
  * `simhash`: **4.78 s** (**10.45 MB/s**, **13,748 docs/s**, **29.3 MB Peak RSS**)
  * `hybrid (.jsonl.gz → .jsonl.gz)`: **4.28 s** (**11.69 MB/s**, **15,378 docs/s**, **119.2 MB Peak RSS**)
* **Differential Comparison vs Pure-Python MinHash-LSH (`scripts/benchmark_vs_python.py`, 4,762 docs)**:
  * `moondedup`: **308.5 ms** (**10.70 MB/s**, **15,434 docs/s**, **0 false drops**) vs Python **11,438.5 ms** → **37.07× speedup**.

---

## License

Apache-2.0