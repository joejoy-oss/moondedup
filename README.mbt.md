# moondedup

High-performance **LLM corpus deduplication and quality filtering engine** written in pure MoonBit 1.0 (zero external dependencies).

Provides both:
1. A **target-neutral, Sans-IO core library** (`native`, `wasm`, `wasm-gc`, `js`) implementing Exact 128-bit hashing, Fixed-Memory Bloom Filter, Hybrid CJK/EN Shingling, MinHash + LSH + Union-Find clustering, 64-bit SimHash pigeonhole indexing, and FineWeb/Gopher heuristic quality filters + ChatML validation.
2. A **1.1 MB standalone Native streaming CLI** (`cmd/main`) that processes JSONL, ChatML SFT datasets, and plain text in two streaming passes without loading raw corpora into RAM, outputting cleaned corpora, duplicate cluster audit trails, dropped-record logs, and structured JSON reports.

---

## Architecture (Sans-IO Layered Packages)

| Package | Targets | Responsibility |
| :--- | :--- | :--- |
| `joejoy-oss/moondedup/hash` | `native`, `wasm`, `wasm-gc`, `js` | SplitMix64 mixer, 64/128-bit string & slice hashing, branchless SWAR popcount, optimal-sizing `BloomFilter` |
| `joejoy-oss/moondedup/shingle` | `native`, `wasm`, `wasm-gc`, `js` | Unicode/full-width text normalizer, **Hybrid CJK + EN tokenizer**, n-gram shingle hashing, exact Jaccard oracle |
| `joejoy-oss/moondedup/minhash` | `native`, `wasm`, `wasm-gc`, `js` | Automatic `(bands, rows)` LSH S-curve solver, overflow-free 32-bit prime-field `MinHasher`, `LshIndex` with optional signature verification, `UnionFind` clustering |
| `joejoy-oss/moondedup/simhash` | `native`, `wasm`, `wasm-gc`, `js` | 64-bit Charikar `simhash64` and zero-false-negative pigeonhole multi-band `SimHashIndex` |
| `joejoy-oss/moondedup/quality` | `native`, `wasm`, `wasm-gc`, `js` | FineWeb/Gopher heuristic quality filter & composite scorer, ChatML schema validator |
| `joejoy-oss/moondedup` | `native`, `wasm`, `wasm-gc`, `js` | High-level `StreamingEngine` & `dedup_texts` facade (`Exact`, `ExactBloom`, `MinHash`, `SimHash`, `Hybrid`) |
| `joejoy-oss/moondedup/cmd/main` | `native` | Two-pass streaming CLI (`dedup`, `scurve`, `help`) with buffered I/O and JSON audit reports |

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

### 1. Deduplicate Bilingual JSONL Corpus with Quality Filter & Audit Outputs

```bash
./_build/native/release/build/cmd/main/main.exe dedup \
  --input examples/sample_corpus.jsonl \
  --output /tmp/clean.jsonl \
  --clusters /tmp/clusters.jsonl \
  --dropped /tmp/dropped.jsonl \
  --report /tmp/report.json \
  --mode hybrid \
  --threshold 0.7 \
  --ngram 4 \
  --keep longest \
  --quality-filter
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

### 3. Inspect Optimal LSH `(bands, rows)` and Theoretical S-Curve

```bash
./_build/native/release/build/cmd/main/main.exe scurve --threshold 0.8 --num-perm 128
```

---

## Verification & Benchmarks

### Multi-Target Static Checks & Oracle Tests

```bash
moon check --deny-warn --target all
moon test --deny-warn --target native
moon test --deny-warn --target wasm-gc
moon test --deny-warn --target js
moon bench --target native --release minhash
```

Test coverage includes:
- **Bloom Filter**: Zero false-negative check + empirical FPR verification.
- **MinHash Oracle**: Signature Jaccard estimator verified against exact ground-truth Jaccard sets.
- **LSH S-Curve Verification**: Empirical candidate hit rate checked against theoretical $P(s) = 1 - (1 - s^r)^b$.
- **SimHash Pigeonhole Oracle**: Every query checked against brute-force Hamming distance for 0 false negatives.
- **Differential Harness**: Bilingual corpus benchmark (`scripts/benchmark_vs_python.py`) comparing `moondedup` against a pure-Python MinHash-LSH baseline.

### Measured Performance

#### Microbenchmarks (`moon bench --target native --release minhash`)

| Benchmark | Mean ± σ | Range |
| :--- | :--- | :--- |
| 128-perm MinHash signature (100 shingles) | **22.01 µs ± 1.01 µs** (~45k sigs/s) | 20.65 µs … 23.08 µs |
| LSH insert + verified Union-Find clustering (500 docs) | **560.60 µs ± 8.73 µs** | 550.37 µs … 574.96 µs |

#### End-to-End Bilingual Corpus Benchmark (`scripts/benchmark_vs_python.py`)

4,762 mixed English/Chinese JSONL documents (3,000 unique clusters, 3.30 MB), `threshold=0.7`, `num_perm=128`, `ngram=5`:

| Engine | Wall Time | Throughput | Docs/s | Kept | False Drops | Missed Dups |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| **moondedup (MoonBit Native, 1.1 MB bin)** | **363.3 ms** | **9.09 MB/s** | **13,109** | 3,044 | **0** | 44 |
| Pure Python MinHash-LSH | 9,523.8 ms | 0.35 MB/s | 500 | 3,038 | 0 | 38 |

> **26.22× end-to-end speedup** over the Python baseline with **0 false drops**.

#### Engineering Finding Caught by Differential Testing
Initial runs with equal LSH optimization weights (`fp_weight=0.5, fn_weight=0.5`, selecting `14×9` bands) produced 129 missed near-duplicates even though signature-level Jaccard verification (`verify_jaccard=true`) already eliminates false positives. Switching verified mode to recall-favored weights (`fp_weight=0.2, fn_weight=0.8`, selecting `18×7` bands) cut missed duplicates by **66% (`129 → 44`)** while maintaining **0 false drops** and identical runtime (`363 ms`).

---

## License

Apache-2.0