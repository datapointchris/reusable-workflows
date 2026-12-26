run "greeting" {
  command = plan

  assert {
    condition     = output.greeting == "hello"
    error_message = "the greeting output changed"
  }
}
