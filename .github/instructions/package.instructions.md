---
applyTo: "Sources/**/*.swift,Tests/**/*.swift"
---

# Package code

Follow [AGENTS.md](../../AGENTS.md) and [docs/TDD.md](../../docs/TDD.md).

- Change a test before the production code it specifies. The test must fail for the missing behavior, then pass.
- `MediaCore` and `ProcessRunner` import neither AppKit, SwiftUI, nor libmpv.
- Command arguments stay `[String]`. No shell.
- In snaps backward, Out snaps forward. Timeline time skips removed spans.
- Keep the change inside the issue. Do not refactor neighbors.
- New tests use generated fixtures, not real MPEG files.
- Validate with `swift test -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors`.
