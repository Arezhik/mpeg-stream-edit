---
applyTo: "App/**"
---

# App shell

`App/` is the SwiftUI window only. Testable decisions belong in `PlayerBridge`, `MediaCore`, or `ProcessRunner`.

- Edit `App/project.yml`, then regenerate with XcodeGen from `App/`. Never hand-edit `project.pbxproj`.
- Minimum macOS 14.0. Swift 6 strict concurrency.
- Every transport command that exists as a key also exists in the menu.
- Do not start ffmpeg from the player model. The export sheet and the batch window own the runner.
- A layout change that contradicts [docs/DESIGN-CONTRACTS.md](../../docs/DESIGN-CONTRACTS.md) needs that contract updated first.
