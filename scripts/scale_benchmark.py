#!/usr/bin/env python3
"""
50MB-Scale Throughput & Peak RSS Benchmark Harness for moondedup.

Generates a deterministic ~50 MB bilingual JSONL corpus (and compressed .jsonl.gz)
and measures wall time, throughput (MB/s, docs/s), deduplication ratio, and
Peak RSS memory (MB) across modes:
  - exact
  - bloom
  - simhash
  - hybrid (Exact + MinHash-LSH + Jaccard verify)
  - hybrid (.jsonl.gz -> .jsonl.gz streaming)
"""

import argparse
import gzip
import json
import os
import random
import subprocess
import tempfile
import time

EN_VOCAB = [
    "transformer", "attention", "gradient", "tokenization", "pretraining",
    "distributed", "checkpoint", "quantization", "inference", "latency",
    "throughput", "pipeline", "compiler", "webassembly", "memory", "bandwidth",
    "scheduler", "kernel", "tensor", "matrix", "parallel", "sharding", "cache",
    "vector", "retrieval", "embedding", "alignment", "evaluation", "benchmark",
    "regression", "deterministic", "streaming", "storage", "compression",
    "serialization", "protocol", "runtime", "verification", "architecture",
    "optimization", "profiling", "allocation", "concurrency", "cluster",
]

ZH_CHUNKS = [
    "大语言模型", "预训练语料", "去重引擎", "分布式计算", "流式处理",
    "内存优化", "编译器工具链", "高质量数据", "近似重复检测", "局部敏感哈希",
    "并查集聚类", "性能基准测试", "工程验证闭环", "开源基础设施", "语义检索",
]


def generate_scale_corpus(jsonl_path: str, gz_path: str, target_mb: float, seed: int = 2026):
    rng = random.Random(seed)
    target_bytes = int(target_mb * 1024 * 1024)
    # Build a pool of 200 templates to sample occasional exact/near duplicates realistically
    pool = []
    written = 0
    doc_id = 0
    with open(jsonl_path, "w", encoding="utf-8") as f:
        while written < target_bytes:
            r = rng.random()
            if pool and r < 0.15:
                # Exact dup from recent pool
                text = rng.choice(pool)
            elif pool and r < 0.30:
                # Near dup from recent pool
                parts = rng.choice(pool).split(" ")
                if len(parts) > 5:
                    pos = rng.randint(1, len(parts) - 2)
                    parts[pos] = rng.choice(EN_VOCAB) + str(rng.randint(1, 99))
                text = " ".join(parts)
            else:
                words = [rng.choice(EN_VOCAB) for _ in range(rng.randint(55, 85))]
                if doc_id % 3 == 0:
                    zh = "".join(rng.choice(ZH_CHUNKS) for _ in range(rng.randint(8, 12)))
                    text = f"doc{doc_id} " + " ".join(words) + " " + zh
                else:
                    text = f"doc{doc_id} " + " ".join(words)
                if len(pool) < 500:
                    pool.append(text)
                else:
                    pool[rng.randint(0, 499)] = text
            line = json.dumps({"id": doc_id, "text": text}, ensure_ascii=False) + "\n"
            f.write(line)
            written += len(line.encode("utf-8"))
            doc_id += 1

    # Also build a compressed .jsonl.gz copy
    with open(jsonl_path, "rb") as fin, gzip.open(gz_path, "wb", compresslevel=6) as fout:
        while True:
            buf = fin.read(262144)
            if not buf:
                break
            fout.write(buf)
    return doc_id, os.path.getsize(jsonl_path), os.path.getsize(gz_path)


def run_measured(cmd):
    """Run command and capture exact child Peak RSS via Linux os.wait4 rusage."""
    t0 = time.perf_counter()
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    _, status, rusage = os.wait4(proc.pid, 0)
    elapsed_s = time.perf_counter() - t0
    stdout = proc.stdout.read()
    stderr = proc.stderr.read()
    proc.stdout.close()
    proc.stderr.close()
    if status != 0:
        raise RuntimeError(f"Command failed ({status}): {stderr}")
    peak_rss_mb = rusage.ru_maxrss / 1024.0
    return elapsed_s, peak_rss_mb, stdout.strip()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", required=True)
    parser.add_argument("--size-mb", type=float, default=50.0)
    args = parser.parse_args()

    with tempfile.TemporaryDirectory() as tmp:
        jsonl_in = os.path.join(tmp, "corpus.jsonl")
        gz_in = os.path.join(tmp, "corpus.jsonl.gz")
        docs, raw_bytes, gz_bytes = generate_scale_corpus(jsonl_in, gz_in, args.size_mb)
        raw_mb = raw_bytes / (1024 * 1024)
        gz_mb = gz_bytes / (1024 * 1024)
        print(f"Generated scale corpus: {docs} docs | raw={raw_mb:.2f} MB | gzip={gz_mb:.2f} MB\n")

        cases = [
            ("exact", jsonl_in, os.path.join(tmp, "out_exact.jsonl"), ["--mode", "exact"]),
            ("bloom", jsonl_in, os.path.join(tmp, "out_bloom.jsonl"), ["--mode", "bloom", "--bloom-items", str(docs)]),
            ("simhash", jsonl_in, os.path.join(tmp, "out_simhash.jsonl"), ["--mode", "simhash", "--max-hamming", "3"]),
            ("hybrid (MinHash-LSH)", jsonl_in, os.path.join(tmp, "out_hybrid.jsonl"), ["--mode", "hybrid", "--threshold", "0.8", "--num-perm", "128"]),
            ("hybrid (.jsonl.gz -> .gz)", gz_in, os.path.join(tmp, "out_hybrid.jsonl.gz"), ["--mode", "hybrid", "--threshold", "0.8", "--num-perm", "128"]),
        ]

        print(f"{'Mode':<26} {'Time (s)':>9} {'MB/s':>8} {'Docs/s':>10} {'Peak RSS':>10}")
        print("-" * 68)
        for label, inp, outp, extra in cases:
            rep = outp + ".report.json"
            cmd = [args.bin, "dedup", "-i", inp, "-o", outp, "--report", rep] + extra
            sec, rss, _ = run_measured(cmd)
            rss_str = f"{rss:.1f} MB" if rss is not None else "n/a"
            print(f"{label:<26} {sec:>9.2f} {raw_mb/sec:>8.2f} {docs/sec:>10.0f} {rss_str:>10}")


if __name__ == "__main__":
    main()
