# Contributing to Margin

Thanks for your interest in contributing to **Margin**! This document outlines the project's architecture, Swift 6 concurrency and real-time audio rules, and local verification workflow.

## Architecture (MVVM + Services)

Margin follows a clean **Model–View–ViewModel (MVVM)** structure under `Sources/` paired with a standalone CLI test suite under `Tests/`:

```text
Sources/
├── App/                  # @main MarginApp, NSApplicationDelegate ⌘Q flush/finalize, menu commands
├── Bridging/             # C bridging header for whisper.cpp & ggml-backend
├── Models/               # Pure Sendable & Codable domain models, preferences, catalogs, typed AppErrors
├── Services/             # Hardware, persistence, and local AI infrastructure (no SwiftUI views)
│   ├── AI/               # Streaming Codable OllamaClient, MeetingAIService, Engines & model downloads
│   ├── Audio/            # CoreAudio HAL & ProcessTap engines, SPSC AudioRingBuffer, POSIX AudioTrackWriter,
│   │                     # Recorder, CallMonitor, WhisperEngine, WhisperTranscriptionService & LiveWhisper
│   ├── Editor/           # NoteExporter (Markdown), SyntaxHighlighter & AttachmentPreviewCache
│   └── System/           # Privacy-safe AppLog (os.Logger), SystemMetrics & UsageMetricsService
├── ViewModels/           # @MainActor @Observable classes coordinating UI state & background services
│   ├── NoteStore.swift                   # Projects, meeting notes, block mutations, persistence & AI tasks
│   ├── RecordingSession.swift            # Recording lifecycle, CallMonitor, LiveWhisper & leaf AudioMeterModel
│   ├── AudioPlayerController.swift       # Synchronized dual-track playback, waveform scrubbing & passage sync
│   ├── ComposerDictationController.swift # Real-time local Whisper voice dictation for Ask Margin composer
│   ├── RuntimeViewModel.swift            # Visibility-aware telemetry, Ollama lifecycle & resumable model downloads
│   └── NoteEditorController.swift        # Selection-aware rich-text Markdown formatting for NSTextView
└── Views/                # Declarative SwiftUI views & @MainActor AppKit bridges
    ├── Animations/       # Flowing radial wave micro-pill launch intro (FullWindowIntroOverlay) & MarginMarkView
    ├── CommandPalette/   # ⌘K command & search palette
    ├── DesignSystem/     # Theme tokens, shared accessible controls, MarkdownText, provider & GitHub icons
    ├── Editor/           # Rich text NSTextView bridge, code blocks, tables, file/image previews
    ├── Notebook/         # Main window, sidebar, editor canvas, brief, transcript, chat, playback bar,
    │                     # Usage Explorer, project editor, view switcher & audio input popover
    ├── Onboarding/       # First-run Apple Silicon tier analysis, explanatory recommendations & setup wizard
    └── Settings/         # Split-sidebar Settings modal (SettingsView + SettingsShared) with Bento overview,
                          # local storage breakdown, TCC permission health & hardware-tier model advisor

Tests/                    # Standalone Swift 6 test suite (compiled via ./scripts/run_tests.sh)
├── TestMain.swift        # Async test runner entry point
├── TestHarness.swift     # Lightweight assertion & suite reporting primitives
└── *Tests.swift          # Unit, resilience, windowing, URLProtocol, UX & offline E2E audio soak tests
```

### Layer & Engineering Rules

1. **Swift 6 Strict Concurrency (`-swift-version 6`)**:
   - Every target builds under `-swift-version 6` targeting `arm64-apple-macos15.0` with **zero compiler warnings** and **zero external package dependencies**.
   - Prefer `Sendable` value types, `actor`s, and `Synchronization.Mutex` / `Atomic`. Never add `@unchecked Sendable` unless backed by raw atomics (`AudioRingBuffer`) or strict `dispatchPrecondition(.onQueue(...))` serial-queue confinement documented in a safety comment.
2. **Models**:
   - Keep models pure data types (`Codable`, `Identifiable`, `Hashable`, `Sendable`) with no UI, disk, or networking side effects.
3. **Services & Real-Time Audio**:
   - Services encapsulate Core Audio, `whisper.cpp`, Ollama HTTP, Metal/IOKit telemetry, and export rendering without importing SwiftUI views.
   - **Real-time HAL `IOProc` invariant**: Code running inside `cAudioIOProc` (`AudioRingBuffer.swift`) must execute **zero** heap allocations, **zero** Swift ARC retain/release traffic, **zero** Objective-C messages, **zero** locks, and **zero** kernel syscalls (no `kevent`, file I/O, or logging).
   - **Privacy invariant**: `AppLog` (`os.Logger`) calls must **never** interpolate user note text, chat prompts, file contents, or transcript strings — log only counts, durations, sample rates, byte sizes, non-sensitive device names, and status codes.
4. **ViewModels (`@MainActor @Observable`)**:
   - ViewModels are `@MainActor @Observable final class` types using Apple's `Observation` framework (`@State` / `@Bindable` in views — do **not** introduce legacy `ObservableObject`, `@Published`, or `@StateObject`).
   - Isolate high-frequency updates (such as ~16 Hz audio meter levels in `AudioMeterModel`) into dedicated leaf `@Observable` objects so `NotebookWindow` and `NoteEditorView` never re-evaluate unnecessarily.
5. **Views & Accessibility**:
   - Keep SwiftUI views declarative and thin; annotate AppKit `Coordinator` classes `@MainActor`, precompile regular expressions as `static let` constants, and decode thumbnails through `AttachmentPreviewCache`.
   - Provide meaningful `.accessibilityLabel` / `.accessibilityValue` metadata on icon controls and respect `@Environment(\.accessibilityReduceMotion)` in animated indicators.

## Prerequisites & Local Build

- macOS 15.0+ on Apple Silicon (`arm64`)
- Xcode Command Line Tools (`swiftc`)
- Homebrew `whisper-cpp`:
  ```sh
  brew install whisper-cpp
  ```
- [Ollama](https://ollama.com) for local meeting briefs and Ask Margin (`http://127.0.0.1:11434`)

> **Note**: Dev builds default to `BUNDLE_MODELS=0`, so you can compile and run the app and full offline test suite immediately without downloading multi-GB Whisper weights into `build/models/`.

### Build, Test & Pre-PR Verification

```sh
make build        # Compile & sign build/Margin.app (Dev config)
make reset        # Reset macOS TCC permissions, intro & setup wizard flags, and relaunch build/Margin.app
make test         # Run standalone unit & offline end-to-end audio tests
TSAN=1 make test  # Run test suite with Thread Sanitizer (-sanitize=thread)
make verify       # Run full verification gate (build + signing/entitlements + test + TSan + leaks)
```

Before opening a pull request, ensure `./scripts/verify_audio.sh` (`make verify`) exits with `0` and produces **zero compiler or linker warnings**.
