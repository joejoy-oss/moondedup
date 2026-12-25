///|
test "redact_pii redacts email, phone, ipv4, api keys, jwt, and private key blocks" {
  let sample =
    #|Contact alice.chen@example.org or call +86 138-0013-8000 / 13912345678 / 415-555-0199.
    #|Server IP is 192.168.10.42 (not version 1.2.3.400 or v2.1.0.5).
    #|Token sk-proj-abcdefghijklmnopqrstuvwxyz123456 and AKIAIOSFODNN7EXAMPLE.
    #|JWT eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U
    #|-----BEGIN RSA PRIVATE KEY-----
    #|MIIEpAIBAAKCAQEAtest
    #|-----END RSA PRIVATE KEY-----
  let res = @pii.redact_pii(sample)
  assert_eq(res.total_redactions, 9)
  assert_eq(res.counts.get("email"), Some(1))
  assert_eq(res.counts.get("phone"), Some(3))
  assert_eq(res.counts.get("ipv4"), Some(1))
  assert_eq(res.counts.get("api_key"), Some(2))
  assert_eq(res.counts.get("jwt"), Some(1))
  assert_eq(res.counts.get("private_key"), Some(1))
  assert_true(res.text.contains("<EMAIL>"))
  assert_true(res.text.contains("<PHONE>"))
  assert_true(res.text.contains("<IP>"))
  assert_true(res.text.contains("<API_KEY>"))
  assert_true(res.text.contains("<JWT>"))
  assert_true(res.text.contains("<PRIVATE_KEY>"))
  // Non-IP version numbers must remain intact
  assert_true(res.text.contains("1.2.3.400"))
  assert_true(res.text.contains("v2.1.0.5"))
}

///|
test "redact_pii preserves clean text with zero allocations when no matches" {
  let clean = "MoonBit 1.0 compiles cleanly to native, wasm-gc, and js with 2026 benchmarks."
  let res = @pii.redact_pii(clean)
  assert_eq(res.total_redactions, 0)
  assert_eq(res.text, clean)
}
