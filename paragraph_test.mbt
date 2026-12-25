///|
test "ParagraphDeduplicator strips repeated web footers across documents while keeping headings" {
  let footer = "Copyright 2026 Example Corp. All rights reserved. Subscribe to our newsletter for weekly updates."
  let doc1 = "# Article One\n\nMoonBit compiles rapidly to native binaries and compact WebAssembly modules for cloud and edge workloads.\n\n" +
    footer
  let doc2 = "# Article Two\n\nLocality-Sensitive Hashing enables near-linear clustering of massive pretraining datasets with bounded memory.\n\n" +
    footer
  let pdedup = @moondedup.ParagraphDeduplicator::new(config={
    min_paragraph_chars: 30,
    normalize: true,
    split_lines: false,
  })
  let (clean1, rem1) = pdedup.process(doc1)
  let (clean2, rem2) = pdedup.process(doc2)
  assert_eq(rem1, 0)
  assert_eq(rem2, 1)
  assert_true(clean1.contains("Copyright 2026"))
  assert_true(!clean2.contains("Copyright 2026"))
  assert_true(clean2.contains("# Article Two"))
  let st = pdedup.stats()
  assert_eq(st.total_paragraphs, 6)
  assert_eq(st.removed_paragraphs, 1)
  assert_eq(st.modified_docs, 1)
}
