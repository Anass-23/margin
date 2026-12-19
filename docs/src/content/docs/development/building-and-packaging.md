---
title: Building, Signing & Packaging
description: Direct Swift 6 compilation via build.sh, transitive Homebrew dylib bundling, Hardened Runtime signing, and DMG distribution.
---

Margin compiles directly through `build.sh` using Apple's `swiftc` toolchain with zero SwiftPM dependencies, targeting `arm64-apple-macos15.0` in Swift 6 language mode (`-swift-version 6`).

## Build pipeline overview

```mermaid
flowchart TD
    subgraph Compile["1 · Compile Swift 6"]
        direction TB
        Src["Sources/**/*.swift + WhisperBridge.h"] --> Swiftc["swiftc -swift-version 6<br/>arm64-apple-macos15.0"]
    end

    subgraph Dylibs["2 · Bundle Native Libraries"]
        direction TB
        Whisper["WHISPER_PREFIX / Homebrew<br/>libwhisper · libggml · libomp"] --> Copy["Copy into Contents/Frameworks/"]
    end

    Swiftc --> Fix["3 · Fixed-Point install_name_tool<br/>Rewrite all transitive deps to @rpath/"]
    Copy --> Fix
    Fix --> Sign["4 · codesign --options runtime<br/>Margin.entitlements + PrivacyInfo.xcprivacy"]
    Sign --> App["Signed build/Margin.app"]
```

### Portable Whisper discovery and transitive dylib bundling

`build.sh` locates `whisper.cpp` headers and libraries in priority order (`WHISPER_PREFIX`, `pkg-config whisper`, `/opt/homebrew/opt/whisper-cpp`, `/usr/local/opt/whisper-cpp`) and runs a **fixed-point `otool -L` / `install_name_tool` loop** over `Contents/Frameworks/` and the main binary.

Every transitive non-system dependency (including `libwhisper`, `libggml`, Metal/BLAS backend plugins, and `libomp.dylib`) is copied into `Contents/Frameworks/`, assigned an `@rpath/` install name, and re-signed with the same signing identity. That guarantees macOS Hardened Runtime Library Validation never rejects a third-party Homebrew Team ID at launch.

### Entitlements and privacy manifest

- `Margin.entitlements`: declares `com.apple.security.device.audio-input` (microphone access) and Hardened Runtime compatibility.
- `PrivacyInfo.xcprivacy`: declares Apple's required-reason API usage (`NSPrivacyAccessedAPICategoryUserDefaults`, `NSPrivacyAccessedAPICategoryFileTimestamp`, `NSPrivacyAccessedAPICategoryDiskSpace`).

## `Makefile` command reference

| Command | What it does |
| :--- | :--- |
| `make build` | Clean build outputs (keeping `build/models/`) and compile dev `build/Margin.app` (blue dev icon, auto-clones `build/models/ggml-*.bin` via APFS copy-on-write if present). |
| `make build-prod` | Clean build outputs and compile optimized release `build/Margin.app` (`-O`, white prod icon). |
| `make run` | Build dev bundle and launch `build/Margin.app`. |
| `make test` | Run all standalone Swift 6 test suites (pass `TSAN=1` for Thread Sanitizer). |
| `make verify` | Full release gate: build, `minos 15.0` check, signing audit, tests, TSan, and `leaks --atExit`. |
| `make bundle` | Package release `.dmg` (pass `BUNDLE_MODELS=1` to bundle Whisper weights for offline installs). |
| `make docs` | Transcode web audio assets, sync notebooks, and build this Astro Starlight + Lucode site into `build/docs/`. |
| `make docs-serve` | Build and serve the Starlight + Lucode docs locally on port 4321. |
| `make reset` | Stop Margin cleanly, register `build/Margin.app` with LaunchServices, reset TCC permissions (`All`, `AudioCapture`, `ScreenCapture`, `Microphone`), clear intro & setup wizard flags (`hasSeenIntro`, `hasCompletedSetup`, `playIntroOnLaunch`), and relaunch `build/Margin.app`. |
| `make clean` | Stop Margin cleanly, reset TCC permissions & onboarding flags **before** removing build/docs outputs (keeps `build/models/`). |
| `make distclean` | Full clean including `build/models/`. |

## Prerequisites

- macOS 15.0+ on Apple Silicon (`arm64`)
- Xcode Command Line Tools (`swiftc`, `codesign`, `install_name_tool`)
- `whisper-cpp` (`brew install whisper-cpp`)
- Optional for AI synthesis: [Ollama](https://ollama.com) running locally
- Optional for documentation builds: Node.js + npm (`docs/package.json`), Python 3 (`docs/requirements.txt`, auto-bootstrapped into `.venv/` by `make docs`), and `ffmpeg` (`brew install ffmpeg`)
