# MPEG Stream Edit

Native macOS Apple Silicon replacement for MPEG Streamclip.

## What it does
Simple lossless editor for MPEG-2, VOB, and TS streams. Marks stay on the chosen frame. While Preserve GOPs is off, a cut extends In backward and Out forward. Stream copy by default. No forced re-encoding.

## Why
Existing MPEG-2 tools only convert formats. This one edits the stream in place, like the original Streamclip.

## Tech
- Swift 6, SwiftUI + AppKit
- libmpv for playback (VideoToolbox decode, drawn into a Metal layer)
- Bundled arm64 ffmpeg/ffprobe
- Direct distribution (not Mac App Store)

## Status
The edit model plans every kept segment, keeps audio, and leaves In and Out on the chosen frame. While Preserve GOPs is off, a cut extends In backward and Out forward, never to the nearest keyframe. The runner uses a bundled or Homebrew ffmpeg, returns the real exit status, and cancels with SIGTERM then SIGKILL. The player is in the tree: JKL shuttle, frame step, click-to-seek, and a Metal viewport. The timeline sits under the picture: keyframe ticks, In and Out marks that stay where you put them, and ⌘X to cut that span out to the GOP edges. Delete and Forward Delete do not cut. Playback time is the kept timeline, so a removed section is skipped. Export… writes that timeline with stream copy by default. A folder drop runs one or two of those copies at a time.

## Development setup on macOS

Use an Apple Silicon Mac running macOS 14 or later. Install Xcode 16 or later (Swift 6 toolchain), launch it once to finish setup, and accept its license. The standalone Command Line Tools package is not enough to build and run the SwiftUI app. If Xcode is installed at the standard path but its tools are not selected:

```bash
sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
sudo xcodebuild -license accept
```

Install the project generator and playback/export tools with Homebrew:

```bash
brew install xcodegen mpv ffmpeg
```

Confirm Xcode's tools are selected, then generate and open the project:

```bash
xcodebuild -version
swift --version
cd App
xcodegen generate
open MPEGStreamEdit.xcodeproj
```

In Xcode, select the `MPEGStreamEdit` scheme and run the app. `mpv` provides `libmpv.2.dylib`; Homebrew's `ffmpeg` and `ffprobe` are used for probing and export during development.

Core package tests do not require the app window or Xcode project generation. From the repository root, run:

```bash
swift test -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
```

For command-line app builds after generating the project:

```bash
xcodebuild -project App/MPEGStreamEdit.xcodeproj -scheme MPEGStreamEdit -destination 'platform=macOS' build
```

After cloning, enable the repository's commit hook with `git config core.hooksPath .githooks`. See [docs/TDD.md](docs/TDD.md) for the test-first workflow.

## Package a zip

`scripts/package-app.sh` builds the app, copies libmpv, ffmpeg, and ffprobe inside it, and writes `dist/MPEGStreamEdit-<version>-arm64.zip`. The default minimum OS is 14.0.

Homebrew on macOS 26 builds binaries that need macOS 26. The script refuses those. On that machine, stage Sonoma or Sequoia bottles (a `lib/` and `bin/` tree) and pass them in:

```bash
scripts/package-app.sh --min-macos 14.0 --deps-prefix /path/to/arm64_sonoma
```

After the copy, every bundled binary and dylib is checked. The build stops if any minimum OS is newer than `--min-macos`, or if any `/opt/homebrew` or `/usr/local` install name is left behind.

## Build from GitHub Actions

Open Actions, select **Build app**, and choose **Run workflow**. **Use workflow from** selects the branch. Leave **ref** empty to build that branch, or set it to a pull request head such as `refs/pull/58/head`.

The run uploads `MPEGStreamEdit-<version>-<short SHA>-arm64`. The app is ad-hoc signed and includes libmpv, ffmpeg, and ffprobe. The workflow uses no secrets. A ref whose `scripts/package-app.sh` does not accept `--xcode-setting` is still built Release arm64 with those bundled tools. The workflow checks that the bundled binaries need no macOS newer than 15.0.

The download is Apple Silicon only and requires macOS 15 or later. Homebrew no longer publishes Intel Mac bottles for mpv or ffmpeg, so the workflow builds arm64 only and does not produce a universal app. A local `scripts/package-app.sh` run still defaults to a minimum OS of 14.0.

## Working on the code

[AGENTS.md](AGENTS.md) is the rule set. GitHub Copilot reads [.github/copilot-instructions.md](.github/copilot-instructions.md). Behavior changes are test-first ([docs/TDD.md](docs/TDD.md)). Grok Build enforces that from `.grok/hooks/tdd.json` once this folder is trusted. After clone:

```bash
git config core.hooksPath .githooks
```
