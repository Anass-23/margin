<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Brand/margin-lockup-white.svg" />
  <source media="(prefers-color-scheme: light)" srcset="Assets/Brand/margin-lockup.svg" />
  <img src="Assets/Brand/margin-lockup.svg" alt="Margin" width="260" />
</picture>

<br />

**A native, 100% local macOS meeting notebook for Apple Silicon.**  
No bots. No cloud. Just your meetings, transcribed and summarized on your Mac.

<br />

<p>
  <a href="https://github.com/Anass-23/margin/releases">
    <img src="https://img.shields.io/badge/version-0.1.0%20Beta-111111?style=flat" alt="Version 0.1.0 Beta" />
  </a>
  <img src="https://img.shields.io/badge/macOS-15%2B%20Apple%20Silicon-2b2b2b?style=flat&logo=apple&logoColor=white" alt="macOS 15+ Apple Silicon" />
  <img src="https://img.shields.io/badge/Swift-6%20%C2%B7%200%20SPM%20Deps-F05138?style=flat&logo=swift&logoColor=white" alt="Swift 6" />
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/license-MIT-3b82f6?style=flat" alt="MIT License" />
  </a>
  <a href="https://anass-23.github.io/margin/">
    <img src="https://img.shields.io/badge/docs-live-16a34a?style=flat" alt="Documentation" />
  </a>
</p>

<p>
  <a href="https://anass-23.github.io/margin/">Documentation</a>
  &nbsp;&middot;&nbsp;
  <a href="https://anass-23.github.io/margin/architecture/overview/">Architecture</a>
  &nbsp;&middot;&nbsp;
  <a href="https://anass-23.github.io/margin/audio-lab/">Audio Lab</a>
  &nbsp;&middot;&nbsp;
  <a href="#quick-start">Build from Source</a>
</p>

<br />

<img src="Assets/Screenshots/margin-workspace.png" alt="Margin native macOS meeting notebook workspace" width="900" />

</div>

<br />

## Highlights

- **Crash-Safe Dual-Track Local Recording:** Captures your microphone (CoreAudio HAL `AudioDeviceIOProc`) and system or per-app call audio (macOS 15+ CoreAudio Process Tap) into separate synchronized 48 kHz Float32 `.caf` tracks (`Microphone.caf` and `Call.caf`) with live call detection, sleep/wake recovery, and automatic crash repair.
- **Real-Time & Post-Meeting Whisper + Domain Vocabulary:** Live draft transcription via in-process `whisper.cpp` on Metal (`flash_attn`) during recording, followed by a bounded 10-minute chunked high-accuracy pass with SIMD adaptive VAD, cross-track acoustic bleed deduplication, exact passage timestamps, and two-level vocabulary (`Project` + `Personal` + inline `` `backticked` `` note terms) biasing Whisper's `initial_prompt` for acronyms, product names, and people.
- **Focused Meeting Views & Full-Meeting Playback:** Switch across **Summary**, **Email follow up**, **Action items**, **Notes**, and **Transcript** (`⌘1` to `⌘5`) from a native segmented Liquid Glass toolbar with built-in (`General`, `Engineering`, `1:1`, `Brainstorm`) and custom AI templates, per-project descriptions shared with Ollama, and synchronized dual-track playback with waveform scrubbing and variable speed (`0.75x` to `2x`).
- **Fast Block-Based Note Editor:** Live Markdown styling, responsive toolbar, smart lists, inline editable tables, auto-detected syntax-highlighted code blocks, drag-and-drop images and PDFs with live drop indicators, `⌘V` image paste, Quick Preview, **Copy as Markdown** (stripping raw transcripts and inline passage timestamps for clean sharing), and full **Export as Markdown…**.
- **Local Ask Margin + Voice Dictation:** Query any meeting with local Ollama text or vision models, attach images, dictate prompts hands-free with local Whisper, and jump straight to cited audio timestamps.
- **Hybrid Settings & Hardware-Tier Advisor:** Split-sidebar Settings with a live Bento Overview, 5-tier Apple Silicon model recommendations (`Compact` through `Workstation`), non-blocking pausable/resumable Whisper and Ollama downloads, Personal vocabulary, shared CoreAudio microphone picker, local storage breakdown, macOS audio permission health, and Usage Explorer (`⌘⇧U`).

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘K` | Open Command Palette |
| `⌘N` | Create a new meeting note |
| `⌘⇧R` | Start or end recording |
| `⌘1` – `⌘5` | Switch between Summary, Email, Action items, Notes, and Transcript |
| `⌘J` | Open Ask Margin |
| `⌘⇧U` | Open Usage Explorer |
| `⌘,` | Open Settings |
| `⌘B` / `⌘I` | Bold / Italic in the note editor |

## Quick Start

### Prerequisites

- macOS 15.0+ on Apple Silicon (`arm64`)
- Xcode Command Line Tools (`xcode-select --install`)
- [Homebrew](https://brew.sh) + `whisper-cpp`
- [Ollama](https://ollama.com) running locally on `http://127.0.0.1:11434` (optional, for AI summaries and Ask Margin)

### Build & Run

```sh
# 1. Install whisper.cpp runtime
brew install whisper-cpp

# 2. Download Whisper weights (optional, can also download in Settings -> Speech or Setup Wizard)
mkdir -p build/models
curl -fL --retry 2 -o build/models/ggml-large-v3-turbo.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin

# 3. Pull a local Ollama model (optional, or pick a hardware-recommended model in the Setup Wizard)
ollama pull qwen3:8b

# 4. Build, sign, and launch Margin.app
make run
```

### Useful `Makefile` Commands

| Command | Description |
| :--- | :--- |
| `make run` | Build Dev `build/Margin.app` and launch it |
| `make build-prod` | Build optimized Release `build/Margin.app` |
| `make test` | Run standalone Swift 6 test suite (pass `TSAN=1` for Thread Sanitizer) |
| `make verify` | Run full release verification gate (build, `minos 15.0`, signing, 50 tests, TSan, leaks) |
| `make bundle` | Package a release `.dmg` (pass `BUNDLE_MODELS=1` for offline installs) |
| `make reset` | Reset macOS TCC permissions and replay launch intro & setup wizard |
| `make docs-serve` | Build and preview the Astro Starlight docs locally on port `4321` |

## Architecture

Margin is built in Swift 6 with zero external Swift packages, split into four clean layers so high-frequency audio capture never blocks or redraws the UI:

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/src/assets/hero-pipeline-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/src/assets/hero-pipeline-light.svg" />
  <img src="docs/src/assets/hero-pipeline-light.svg" alt="Margin real-time audio and local AI pipeline" width="840" />
</picture>

</div>

<br />

| Layer | Path | Responsibility |
| :--- | :--- | :--- |
| **App** | `Sources/App/` | Entry point (`MarginApp`), `⌘Q` graceful recording flush delegate, and menu bar extra |
| **Models** | `Sources/Models/` | `Sendable` & `Codable` schemas, Apple Silicon hardware profiler, and 5-tier model catalog |
| **Services** | `Sources/Services/` | CoreAudio HAL & Process Tap, lock-free SPSC ring buffer, POSIX `.caf` writer, `whisper.cpp`, streaming Ollama client, and Markdown exporter |
| **ViewModels** | `Sources/ViewModels/` | `@MainActor @Observable` stores (`NoteStore`, `RecordingSession`, `RuntimeViewModel`) and isolated 16 Hz `AudioMeterModel` leaf |
| **Views** | `Sources/Views/` | SwiftUI notebook workspace, block editor, Command Palette, hybrid Settings, and Setup Wizard |
| **Tests & Docs** | `Tests/`, `docs/`, `notebooks/` | Standalone Swift 6 CLI test suite (offline `AVAudioEngine` + TSan), Astro Starlight docs site, and executable DSP notebooks |

Explore the interactive codebase dependency graph, Audio Lab, and DSP notebooks in the [live documentation](https://anass-23.github.io/margin/).

## Privacy & Local Storage

All user data (projects, custom templates, meetings, audio tracks, transcripts, briefs, chat history, and attachments) stays on your Mac under:

```text
~/Library/Application Support/Margin/
```

No transcripts, audio recordings, notes, or images are ever sent to external servers.

## Contributing & License

See [CONTRIBUTING.md](CONTRIBUTING.md) for MVVM layer conventions and development guidelines.  
Released under the [MIT License](LICENSE).
