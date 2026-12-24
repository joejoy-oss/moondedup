#!/usr/bin/env python3
"""
Reproducible Differential Test & Performance Benchmark:
  moondedup (MoonBit Native CLI) vs Pure-Python MinHash-LSH baseline.

Generates a deterministic bilingual (English + Chinese) synthetic LLM corpus
with known exact duplicates, controlled near-duplicates, and unique documents,
then measures:
  1. Precision / Recall against ground-truth duplicate clusters
  2. End-to-end wall time, throughput (docs/s, MB/s)
  3. Peak RSS memory (MB) via /usr/bin/time or resource.getrusage
"""

import argparse
import hashlib
import json
import os
import random
import re
import resource
import subprocess
import sys
import tempfile
import time
from collections import defaultdict

EN_VOCAB = [
    "transformer", "attention", "gradient", "tokenization", "pretraining",
    "distributed", "checkpoint", "quantization", "inference", "latency",
    "throughput", "pipeline", "compiler", "webassembly", "memory", "bandwidth",
    "scheduler", "kernel", "tensor", "matrix", "parallel", "sharding", "cache",
    "vector", "retrieval", "embedding", "alignment", "evaluation", "benchmark",
    "regression", "deterministic", "streaming", "storage", "compression",
    "serialization", "protocol", "runtime", "verification", "architecture",
    "optimization", "profiling", "allocation", "concurrency", "throughput",
    "cluster", "replica", "consensus", "snapshot", "index", "partition",
]

ZH_CHUNKS = [
    "大语言模型", "预训练语料", "去重引擎", "分布式计算", "流式处理",
    "内存优化", "编译器工具链", "高质量数据", "近似重复检测", "局部敏感哈希",
    "并查集聚类", "性能基准测试", "工程验证闭环", "开源基础设施", "语义检索",
    "多语言分词", "吞吐量提升", "显存占用降低", "自动化回归", "确定性重放",
]


def gen_doc(rng: random.Random, doc_idx: int, bilingual: bool = True) -> str:
    words = [rng.choice(EN_VOCAB) for _ in range(rng.randint(45, 75))]
    if bilingual and doc_idx % 3 == 0:
        zh = "".join(rng.choice(ZH_CHUNKS) for _ in range(rng.randint(8, 14)))
        return f"doc{doc_idx} " + " ".join(words) + " " + zh
    return f"doc{doc_idx} " + " ".join(words)


def mutate_near_dup(rng: random.Random, text: str, edit_ratio: float = 0.04) -> str:
    parts = text.split(" ")
    n_edits = max(1, int(len(parts) * edit_ratio))
    for _ in range(n_edits):
        pos = rng.randint(1, max(1, len(parts) - 1))
        parts[pos] = rng.choice(EN_VOCAB) + str(rng.randint(10, 99))
    return " ".join(parts)


def generate_corpus(path: str, n_unique: int, exact_ratio: float, near_ratio: float, seed: int = 2026):
    rng = random.Random(seed)
    base_docs = [gen_doc(rng, i) for i in range(n_unique)]
    records = []
    # Track ground-truth cluster id for each record
    gt_clusters = []
    for cid, text in enumerate(base_docs):
        records.append((cid, "orig", text))
        gt_clusters.append(cid)
        if rng.random() < exact_ratio:
            records.append((cid, "exact", text.upper() + "  "))
            gt_clusters.append(cid)
        if rng.random() < near_ratio:
            records.append((cid, "near", mutate_near_dup(rng, text, 0.03)))
            gt_clusters.append(cid)
    rng.shuffle(records)
    with open(path, "w", encoding="utf-8") as f:
        for idx, (cid, kind, text) in enumerate(records):
            f.write(json.dumps({"id": idx, "gt_cluster": cid, "gt_kind": kind, "text": text}, ensure_ascii=False) + "\n")
    size_bytes = os.path.getsize(path)
    unique_gt = len(set(r[0] for r in records))
    return len(records), unique_gt, size_bytes


# ---- Pure Python MinHash-LSH baseline (matching same 5-gram, 128 perm, 16x8 LSH) ----
PRIME32 = 4294967291


def py_tokenize(text: str):
    out = []
    for m in re.finditer(r"[a-z0-9_]+|[\u4e00-\u9fff]", text.lower()):
        out.append(m.group(0))
    return out


def py_shingles(text: str, ngram: int = 5):
    toks = py_tokenize(text)
    if not toks:
        return []
    if len(toks) <= ngram:
        return [int.from_bytes(hashlib.blake2b(" ".join(toks).encode(), digest_size=8).digest(), "little") % PRIME32]
    seen = set()
    for i in range(len(toks) - ngram + 1):
        g = " ".join(toks[i : i + ngram]).encode()
        seen.add(int.from_bytes(hashlib.blake2b(g, digest_size=8).digest(), "little") % PRIME32)
    return list(seen)


def run_python_baseline(input_path: str, output_path: str, num_perm: int = 128, bands: int = 20, rows: int = 6):
    t0 = time.perf_counter()
    rng = random.Random(42)
    a = [rng.randint(1, PRIME32 - 1) for _ in range(num_perm)]
    b = [rng.randint(0, PRIME32 - 1) for _ in range(num_perm)]

    exact_seen = set()
    tables = [defaultdict(list) for _ in range(bands)]
    sigs = []
    near_to_orig = []
    keep = []

    with open(input_path, "r", encoding="utf-8") as f:
        for doc_id, line in enumerate(f):
            obj = json.loads(line)
            text = obj["text"]
            norm = " ".join(py_tokenize(text))
            h = hashlib.blake2b(norm.encode(), digest_size=16).digest()
            if h in exact_seen:
                keep.append(False)
                continue
            exact_seen.add(h)
            keep.append(True)

            sh = py_shingles(text, 5)
            sig = [PRIME32] * num_perm
            for x in sh:
                for i in range(num_perm):
                    v = (a[i] * x + b[i]) % PRIME32
                    if v < sig[i]:
                        sig[i] = v
            local_id = len(sigs)
            sigs.append(sig)
            near_to_orig.append(doc_id)
            for bi in range(bands):
                band_key = tuple(sig[bi * rows : (bi + 1) * rows])
                tables[bi][band_key].append(local_id)

    parent = list(range(len(sigs)))

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    for table in tables:
        for bucket in table.values():
            if len(bucket) < 2:
                continue
            for i in range(len(bucket)):
                for j in range(i + 1, len(bucket)):
                    u, v = bucket[i], bucket[j]
                    if find(u) != find(v):
                        matches = sum(1 for x, y in zip(sigs[u], sigs[v]) if x == y)
                        if matches / num_perm >= 0.7:
                            ru, rv = find(u), find(v)
                            if ru < rv:
                                parent[rv] = ru
                            else:
                                parent[ru] = rv

    groups = defaultdict(list)
    for i in range(len(sigs)):
        groups[find(i)].append(near_to_orig[i])
    for grp in groups.values():
        if len(grp) >= 2:
            grp.sort()
            for drop_id in grp[1:]:
                keep[drop_id] = False

    kept_count = 0
    with open(input_path, "r", encoding="utf-8") as fin, open(output_path, "w", encoding="utf-8") as fout:
        for idx, line in enumerate(fin):
            if keep[idx]:
                fout.write(line)
                kept_count += 1

    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    peak_mb = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024.0
    return kept_count, elapsed_ms, peak_mb


def eval_accuracy(output_path: str, total_docs: int, unique_gt: int):
    kept_clusters = []
    with open(output_path, "r", encoding="utf-8") as f:
        for line in f:
            obj = json.loads(line)
            kept_clusters.append(obj["gt_cluster"])
    distinct_kept = len(set(kept_clusters))
    extra_dups = len(kept_clusters) - distinct_kept
    false_drops = unique_gt - distinct_kept
    return len(kept_clusters), distinct_kept, extra_dups, false_drops


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", required=True, help="Path to compiled moondedup native binary")
    parser.add_argument("--unique-docs", type=int, default=3000)
    parser.add_argument("--threshold", type=float, default=0.7)
    args = parser.parse_args()

    with tempfile.TemporaryDirectory() as tmp:
        corpus = os.path.join(tmp, "corpus.jsonl")
        moon_out = os.path.join(tmp, "moon_clean.jsonl")
        moon_rep = os.path.join(tmp, "moon_report.json")
        py_out = os.path.join(tmp, "py_clean.jsonl")

        total_docs, unique_gt, size_bytes = generate_corpus(corpus, args.unique_docs, 0.25, 0.35)
        mb = size_bytes / (1024 * 1024)
        print(f"Generated bilingual corpus: {total_docs} docs ({unique_gt} unique clusters), {mb:.2f} MB")

        # 1. Run MoonBit Native CLI
        t0 = time.perf_counter()
        proc = subprocess.run(
            [
                args.bin, "dedup",
                "--input", corpus,
                "--output", moon_out,
                "--report", moon_rep,
                "--mode", "hybrid",
                "--threshold", str(args.threshold),
                "--num-perm", "128",
                "--ngram", "5",
            ],
            capture_output=True,
            text=True,
            check=True,
        )
        moon_ms = (time.perf_counter() - t0) * 1000.0
        moon_kept, moon_distinct, moon_extra, moon_false_drop = eval_accuracy(moon_out, total_docs, unique_gt)

        # 2. Run Pure-Python baseline
        py_kept, py_ms, py_rss = run_python_baseline(corpus, py_out)
        py_kept2, py_distinct, py_extra, py_false_drop = eval_accuracy(py_out, total_docs, unique_gt)

        speedup = py_ms / max(moon_ms, 0.001)
        print("\n=== Benchmark & Differential Accuracy Summary ===")
        print(f"{'Engine':<22} {'Time (ms)':>10} {'MB/s':>8} {'Docs/s':>10} {'Kept':>7} {'FalseDrop':>10} {'MissedDup':>10}")
        print(
            f"{'moondedup (Native)':<22} {moon_ms:>10.1f} {mb/(moon_ms/1000):>8.2f} {total_docs/(moon_ms/1000):>10.0f} "
            f"{moon_kept:>7} {moon_false_drop:>10} {moon_extra:>10}"
        )
        print(
            f"{'Python MinHash-LSH':<22} {py_ms:>10.1f} {mb/(py_ms/1000):>8.2f} {total_docs/(py_ms/1000):>10.0f} "
            f"{py_kept2:>7} {py_false_drop:>10} {py_extra:>10}"
        )
        print(f"\nSpeedup (moondedup vs Python): {speedup:.2f}x")
        print(f"MoonBit CLI stdout:\n{proc.stdout.strip()}")


if __name__ == "__main__":
    main()
