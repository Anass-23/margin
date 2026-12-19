# Margin

A native, 100% local macOS meeting notebook for Apple Silicon (`macOS 15+`). Record your microphone and call audio simultaneously, transcribe offline with `whisper.cpp` (Metal), take rich block-based notes, and generate structured Meeting Briefs with clickable audio citations using local Ollama models, all without sending data to the cloud.

## Highlights

- **Crash-Safe Dual-Track Local Recording**: Captures your physical microphone (CoreAudio HAL `AudioDeviceIOProc`) and system or per-app call audio (macOS 15+ CoreAudio Process Tap) into separate synchronized 48 kHz Float32 `.caf` tracks (`Microphone.caf` & `Call.caf`) with live call detection, sleep/wake recovery, and automatic crash repair.
- **Real-Time & Post-Meeting Whisper**: Live draft transcription via in-process `whisper.cpp` on Metal (`flash_attn`) during recording, followed by a bounded 10-minute chunked high-accuracy pass with SIMD adaptive VAD, cross-track acoustic bleed deduplication, and exact passage timestamps.
- **Focused Meeting Views & Full-Meeting Playback**: Switch seamlessly across **Summary**, **Email follow up**, **Action items**, **Notes**, and **Transcript** (`⌘1–⌘5`) with built-in (`General`, `Engineering`, `1:1`, `Brainstorm`) and custom AI templates, plus synchronized dual-track playback with interactive waveform scrubbing and variable speed (`0.75x–2x`).
- **Fast Block-Based Note Editor**: Live Markdown styling, smart lists, inline editable tables, auto-detected syntax-highlighted code blocks (with language icons), drag-and-drop images & PDFs with live drop indicators, `⌘V` image paste, in-app Quick Preview, clean **Copy as Markdown** (excluding raw transcripts), and full **Export as Markdown…**.
- **Full-Canvas Local Ask Margin + Voice Dictation**: Query the current meeting with local Ollama text or vision models, attach images, dictate prompts hands-free via local Whisper (`ComposerDictationController`), and jump directly to cited audio timestamps.
- **Hybrid Settings, Hardware-Tier Advisor & Resumable Downloads**: Split-sidebar Settings with a live Bento Overview, 5-tier Apple Silicon model recommendations (`Compact` through `Workstation` with per-model and combined memory explanations), pausable/resumable Whisper and Ollama downloads, local storage breakdown, macOS audio permission health, Usage Explorer (`⌘⇧U`), and custom colored/icon projects.
- **Keyboard-First UX**: `⌘K` Command Palette, `⌘N` New note, `⌘⇧R` Start/End recording, `⌘1–⌘5` View modes, `⌘J` Ask Margin, `⌘⇧U` Usage Explorer, `⌘,` Settings, `⌘B`/`⌘I` formatting, native macOS Liquid Glass toolbar, and Light & Dark Mode support.

## Architecture (MVVM + Services)

```text
Margin/
├── Assets/
│   ├── AppIcon/            # Dev & Prod macOS app icons
│   ├── Brand/              # Bundled Margin, Ollama, Whisper, AI model provider & GitHub logos
│   ├── LangIcons/          # Bundled language icons for code blocks
│   └── MenuBar/            # Menu bar template icons
├── Sources/
│   ├── App/                # @main MarginApp, ⌘Q graceful flush delegate & menu bar extra
│   ├── Bridging/           # C bridging header for whisper.cpp & ggml-backend
│   ├── Models/             # Pure Sendable & Codable domain models, preferences, catalogs, typed errors
│   ├── Services/           # Hardware, persistence, and local AI infrastructure
│   │   ├── AI/             # Streaming Codable OllamaClient, MeetingAIService & engine config
│   │   ├── Audio/          # CoreAudio HAL & ProcessTap engines, SPSC AudioRingBuffer,
│   │   │                   # POSIX AudioTrackWriter, Recorder, CallMonitor, WhisperEngine & LiveWhisper
│   │   ├── Editor/         # NoteExporter (Markdown), SyntaxHighlighter & AttachmentPreviewCache
│   │   └── System/         # AppLog (os.Logger), SystemMetrics & UsageMetricsService
│   ├── ViewModels/         # @MainActor @Observable stores (NoteStore, RecordingSession,
│   │                       # AudioMeterModel, AudioPlayerController, ComposerDictationController,
│   │                       # RuntimeViewModel, NoteEditorController)
│   └── Views/              # Declarative SwiftUI views & AppKit bridges
│       ├── Animations/     # Flowing radial wave micro-pill launch intro & MarginMarkView
│       ├── CommandPalette/ # ⌘K Command Palette
│       ├── DesignSystem/   # Theme tokens, shared UI components, Markdown renderer, provider/brand icons
│       ├── Editor/         # Rich text editor, code blocks, tables, attachments & preview overlay
│       ├── Notebook/       # Main window, sidebar, editor, brief, transcript, chat, playback bar,
│       │                   # Usage Explorer, project editor & view switcher
│       ├── Onboarding/     # First-run Apple Silicon tier analysis, model advisor & setup wizard
│       └── Settings/       # Split-sidebar Settings modal (Overview, General, Audio & Privacy,
│                           # Speech, Intelligence, Hardware & Storage, About)
├── Tests/                  # Standalone Swift 6 CLI test suite (offline AVAudioEngine + TSan)
├── docs/                   # Astro Starlight technical documentation site
├── Info.plist
├── Makefile
├── build.sh
├── CONTRIBUTING.md
└── LICENSE
```

All user data (projects, custom templates, meetings, audio tracks, transcripts, briefs, chat history, and attachments) is stored locally under `~/Library/Application Support/Margin/`.

## Quick Start (Build from Source)

### Prerequisites
- macOS 15+ on Apple Silicon (`arm64`)
- Xcode Command Line Tools (`xcode-select --install`)
- [Homebrew](https://brew.sh) + `whisper-cpp`
- [Ollama](https://ollama.com) running locally on `http://127.0.0.1:11434`

### Build & Run

```sh
# 1. Install whisper.cpp runtime
brew install whisper-cpp

# 2. Download Whisper weights (optional, can also download inside Settings -> Speech or Setup Wizard)
mkdir -p build/models
curl -fL --retry 2 -o build/models/ggml-large-v3-turbo.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin

# 3. Pull a local Ollama model (optional, or pick a hardware-recommended model in the Setup Wizard)
ollama pull qwen3:8b

# 4. Build, sign, and launch Margin.app
make run

# Reset macOS TCC permissions + replay launch intro & setup wizard
make reset

# Run tests or full release verification gate
make test
make verify
```

## Contributing & License

See [CONTRIBUTING.md](CONTRIBUTING.md) for MVVM layer conventions and development guidelines. Released under the [MIT License](LICENSE).
