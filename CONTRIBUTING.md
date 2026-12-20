# Contributing to Margin

Thanks for helping improve **Margin**! Here is everything you need to get set up, follow the codebase conventions, and open a clean pull request.

## Local Setup

Prerequisites: macOS 15.0+ on Apple Silicon (`arm64`), Xcode Command Line Tools, and Homebrew.

```sh
# 1. Install whisper.cpp runtime
brew install whisper-cpp

# 2. Build and launch Margin (Dev build, no large model downloads required)
make run

# 3. Run the offline Swift 6 test suite
make test
```

## Pull Request Workflow

1. **Fork & branch:** Fork `Anass-23/margin` and create a feature or fix branch off `dev` (for example, `fix/editor-toolbar` or `feat/export-options`).
2. **Keep commits clean:** Use [Conventional Commits](https://www.conventionalcommits.org/) for your PR title (for example, `feat: add keyboard shortcut`, `fix(audio): handle Bluetooth rate swap`, `docs: update build steps`).
3. **Fill out the PR template:** Include a concise **Summary**, check at least one **Type of Change**, and attach before/after screenshots for UI changes.
4. **Automated PR checks:** Every PR targeting `dev` or `main` runs three checks:
   - `PR Template & Title` (validates Conventional Commits title and required template sections)
   - `Build & Test (macOS 15)` (`make build` and `make test` on Apple Silicon)
   - `Docs Build Check` (`sh scripts/build_docs.sh`)

## Engineering Guardrails

- **Swift 6 & zero SPM deps:** Everything compiles under `-swift-version 6` targeting `arm64-apple-macos15.0` with zero compiler warnings and no external Swift packages.
- **Real-time audio safety:** Code inside `cAudioIOProc` (`Sources/Services/Audio/AudioRingBuffer.swift`) must perform zero heap allocations, zero Swift ARC traffic, zero locks, and zero syscalls.
- **Privacy first:** `AppLog` (`os.Logger`) calls must never log user note text, chat prompts, file contents, or transcript strings. Log only counts, durations, sample rates, sizes, and status codes.
- **Modern SwiftUI state:** Use `@MainActor @Observable` (`@State` / `@Bindable`) instead of legacy `ObservableObject` / `@Published`, and keep high-frequency updates (like 16 Hz audio meters) isolated in leaf views.
- **Accessibility & polish:** Add `.accessibilityLabel` on icon-only buttons, respect `@Environment(\.accessibilityReduceMotion)`, and verify both Light and Dark mode.

## Useful Commands

```sh
make build        # Compile & sign build/Margin.app (Dev)
make test         # Run standalone unit & offline audio tests
TSAN=1 make test  # Run test suite with Thread Sanitizer
make verify       # Full gate: build + signing + tests + TSan + leaks (run for audio/concurrency PRs)
make reset        # Reset macOS TCC permissions & replay intro + Setup Wizard
```

See the [Architecture docs](https://anass-23.github.io/margin/architecture/overview/) for the full module map and interactive dependency graph.
