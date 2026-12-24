///|
test "normalize_text handles punctuation, fullwidth, and whitespace" {
  let norm = @shingle.normalize_text(
    "  Hello,   WORLD!!  ＭｏｏｎＢｉｔ　１２３  ",
  )
  inspect(norm, content="hello world moonbit 123")
}

///|
test "tokenize_hybrid separates English words and CJK characters" {
  let toks = @shingle.tokenize_hybrid("MoonBit 语料去重 engine 2026!")
  assert_eq(toks, ["moonbit", "语", "料", "去", "重", "engine", "2026"])
}

///|
test "shingle_hashes and exact_jaccard on English and Chinese near duplicates" {
  let a = @shingle.shingle_hashes(
    "The quick brown fox jumps over the lazy dog near the river bank",
    ngram=3,
  )
  let b = @shingle.shingle_hashes(
    "The quick brown fox jumps over the lazy dog near the river side",
    ngram=3,
  )
  let j = @shingle.exact_jaccard(a, b)
  assert_true(j > 0.75 && j < 0.95)

  let zh1 = @shingle.shingle_hashes(
    "大语言模型训练数据去重可以显著提升模型训练效率与泛化能力",
    ngram=4,
  )
  let zh2 = @shingle.shingle_hashes(
    "大语言模型训练数据去重可以显著提升模型训练效果与泛化能力",
    ngram=4,
  )
  let jzh = @shingle.exact_jaccard(zh1, zh2)
  assert_true(jzh > 0.65 && jzh < 0.95)
}

///|
test "short text shorter than ngram still yields one shingle" {
  let s = @shingle.shingle_hashes("tiny text", ngram=5)
  assert_eq(s.length(), 1)
}
