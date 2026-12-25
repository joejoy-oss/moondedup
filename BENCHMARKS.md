# moondedup Performance & Verification Benchmarks

All numbers below are reproducible from this repository on Linux x86-64 using MoonBit `v1.0.0-rc3` (`--target native --release`).

---

## 1. Hot-Path Optimization Delta (`moon bench --target native --release`)

Two targeted optimizations were implemented and verified bit-for-bit against their reference implementations:

1. **Zero-Allocation Hybrid Shingler (`shingle/shingle.mbt`)**: Replaced per-token `StringBuilder` / `String` allocation with inline streaming FNV-1a + SplitMix64 hashing (`tokenize_hashes_hybrid`), verified bit-for-bit identical against `tokenize_hybrid + hash64_string`.
2. **Inlined Division-Free Mersenne Prime ($2^{31} - 1$) MinHash + Hoisted Bounds Checks (`minhash/minhash.mbt`)**: Replaced 64-bit `% PRIME32` division and 3× per-iteration bounds checks with inlined bitwise shift-add reduction (`mod_mersenne31`) over `P = 2^31 - 1` and a single hoisted length invariant outside the inner loop.

| Microbenchmark (`moon bench`) | Before | After | Speedup |
| :--- | ---: | ---: | ---: |
| `bench_shingle_hashes_bilingual_doc` (EN+ZH doc, 5-gram) | 7.50 µs ± 150 ns | **2.73 µs ± 10 ns** | **2.75×** |
| `bench_minhash_128_signature_100_shingles` (128 perms) | 21.70 µs ± 174 ns | **19.13 µs ± 232 ns** | **1.13×** (~52.3k sigs/s) |

Reproduce:
```bash
moon bench --target native --release shingle
moon bench --target native --release minhash
```

---

## 2. 50 MB Bilingual Scale & Peak RSS Benchmark (`scripts/scale_benchmark.py`)

Corpus: **65,778 mixed English/Chinese JSONL documents** (`50.00 MB` uncompressed / `6.70 MB` `.jsonl.gz`), single-threaded, measured via Linux `os.wait4` `ru_maxrss`:

| Mode | Wall Time | Throughput (raw) | Docs/s | Peak RSS |
| :--- | ---: | ---: | ---: | ---: |
| `exact` (128-bit content hash) | **2.06 s** | **24.32 MB/s** | **31,993** | **15.4 MB** |
| `bloom` (Fixed-memory Bloom Filter) | **2.03 s** | **24.59 MB/s** | **32,346** | **12.9 MB** |
| `simhash` (64-bit pigeonhole, `k=3`) | **4.78 s** | **10.45 MB/s** | **13,748** | **29.3 MB** |
| `hybrid` (Exact + 128-perm MinHash-LSH + verify) | **4.74 s** | **10.54 MB/s** | **13,869** | **118.1 MB** |
| `hybrid` (`.jsonl.gz → .jsonl.gz` streaming) | **4.28 s** | **11.69 MB/s** | **15,378** | **119.2 MB** |

Key takeaways:
- **True O(1) raw-text memory footprint**: `bloom` and `exact` process 50 MB of text in **12.9–15.4 MB Peak RSS** (3–4× smaller than the input file itself).
- **Zero-dependency streaming `.jsonl.gz` is faster than plain JSONL**: Our pure-MoonBit RFC 1952 `StreamDecoder` + chunked multi-member writer finishes 50 MB in **4.28 s** (faster than plain JSONL's `4.74 s` due to 7.5× smaller disk I/O) with only **+1.1 MB** extra RSS overhead (`118.1 MB → 119.2 MB`).

Reproduce:
```bash
moon build --target native --release
python3 scripts/scale_benchmark.py --bin ./_build/native/release/build/cmd/main/main.exe --size-mb 50
```
