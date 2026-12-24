///|
test "quality filter accepts clean English and Chinese text and rejects junk" {
  let clean_en = @quality.evaluate_text(
    "MoonBit is a fast programming language designed for cloud and edge computing with strong static types.",
  )
  assert_true(clean_en.passed)
  assert_true(clean_en.score > 0.7)

  let clean_zh = @quality.evaluate_text(
    "大语言模型预训练语料去重能够有效降低过拟合风险并显著提升训练吞吐。",
  )
  assert_true(clean_zh.passed)

  let too_short = @quality.evaluate_text("hi")
  assert_true(!too_short.passed)

  let digits_dump = @quality.evaluate_text(
    "1234567890 9876543210 1122334455 6677889900 1234567890",
  )
  assert_true(!digits_dump.passed)

  let spam_lines = @quality.evaluate_text(
    "Click here now!\nClick here now!\nClick here now!\nClick here now!\nClick here now!",
  )
  assert_true(!spam_lines.passed)
}

///|
test "extract_chatml_text and evaluate_chatml validate schemas" {
  let valid_json = Json::object({
    "messages": Json::array([
      Json::object({
        "role": Json::string("user"),
        "content": Json::string(
          "Explain MinHash LSH deduplication in one paragraph.",
        ),
      }),
      Json::object({
        "role": Json::string("assistant"),
        "content": Json::string(
          "MinHash estimates Jaccard similarity using random permutations, and LSH bands group likely duplicates in near-linear time.",
        ),
      }),
    ]),
  })
  let outcome = @quality.evaluate_chatml(valid_json)
  assert_true(outcome.passed)

  let bad_role = Json::object({
    "messages": Json::array([
      Json::object({
        "role": Json::string("hacker"),
        "content": Json::string("hello world"),
      }),
    ]),
  })
  let bad_outcome = @quality.evaluate_chatml(bad_role)
  assert_true(!bad_outcome.passed)
}
