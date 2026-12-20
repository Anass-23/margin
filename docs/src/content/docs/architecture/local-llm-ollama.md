---
title: Local LLM & Ollama
description: Unified Codable NDJSON streaming, consistent num_ctx = 8192 KV-cache co-residency, grounded multimodal Q&A, and polite telemetry.
---

Every AI workflow in Margin runs against a local Ollama server (`http://127.0.0.1:11434` by default, configurable in Settings). No transcripts, user notes, or attached images ever leave the machine.

## Unified streaming `OllamaClient`

`Sources/Services/AI/OllamaClient.swift` funnels every Ollama endpoint through one `Sendable`, `Codable` HTTP layer built on `URLSession.bytes(for:).lines`:

- **Discovery and lifecycle:** `listTags` (`/api/tags`), `listRunning` (`/api/ps`), `showCapabilities` (`/api/show`, detecting vision capability via `capabilities` or `clip`/`mllama`/`vision` families), `pull` (`/api/pull` with incremental `PullProgress`), `unload` (`keep_alive: 0`), and `delete` (`/api/delete`).
- **Cold-load resilience:** `timeoutIntervalForRequest = 300` seconds matches Ollama's default 5-minute `OLLAMA_LOAD_TIMEOUT` so loading a 14B model from SSD never aborts prematurely.
- **Structured error mapping:** Mid-stream `{"error": ...}` NDJSON frames are decoded and thrown immediately, and HTTP 404 or `"not found"` responses map to `OllamaError.modelMissing` with an actionable `ollama pull <model>` hint.
- **Testability:** `OllamaClient` accepts an injected `URLSession` and `baseURLProvider`, enabling deterministic `URLProtocol` tests in `OllamaClientTests.swift` without requiring a running Ollama daemon.

## Consistent `num_ctx = 8192` co-residency

A subtle performance trap with local Ollama is varying `num_ctx` between endpoints (for example, `8192` for brief synthesis and `4096` for Q&A). Changing `num_ctx` forces Ollama to evict the Metal GGUF runner and reallocate its KV cache from scratch on every switch.

`MeetingAIService.swift` standardizes `num_ctx = 8192` across all workflows (`generateReport`, `generateFollowUpEmail`, `ask`, and `suggestProjectName`) so consecutive requests reuse the warm Metal runner instantly. On constrained Macs (`<= 20 GB` unified memory), `WhisperEngine.evictIfConstrainedMemory()` releases Whisper's Metal weights right after transcription so Ollama can claim GPU memory cleanly.

## Structured synthesis and live streaming Ask Margin

`MeetingAIService` uses a typed `JSONSchema` enum (`OllamaClient.swift`) passed in Ollama's `format` field to guarantee schema-valid JSON responses for both meeting briefs and grounded Q&A.

```mermaid
sequenceDiagram
    participant User as User<br/>Chat UI
    participant Store as NoteStore<br/>@MainActor
    participant AI as MeetingAI<br/>Service
    participant Client as OllamaClient
    participant Ollama as Local Ollama<br/>/api/generate

    User->>Store: Submit question (+ images)
    Store->>AI: ask(question, passages, notes)
    AI->>Client: streamGenerate(QASchema, 8192)
    Client->>Ollama: POST /api/generate (stream)
    loop Every NDJSON chunk
        Ollama-->>Client: {"response": "..."}
        Client-->>AI: Append to JSON buffer
        AI->>AI: extractPartialJSONAnswer()
        AI-->>Store: Stream "answer" text live
    end
    Ollama-->>Client: {"done": true}
    AI->>AI: Decode JSON + validate citations
    AI-->>Store: Finalize ChatTurn with chips
```

Two details make Ask Margin feel immediate while remaining grounded:

1. **Incremental `"answer"` extraction:** Even though Ollama returns a structured JSON object (`{"answer": "...", "citations": [3, 7]}`), `extractPartialJSONAnswer` incrementally unescapes the `"answer"` string as NDJSON tokens arrive, streaming live prose into the active `ChatTurn` instead of waiting for the entire JSON object to close.
2. **Validated passage citations:** On completion, cited indices are bounds-checked against the meeting's `[Passage]` array and rendered as clickable timestamp chips that play the exact backing audio slice via `AudioPlayerController`.
3. **Plain human prose rules:** System prompts across brief synthesis, follow-up emails, and Ask Margin instruct local models to write direct prose without em dashes, double hyphens, semicolons, or decorative dividers.
4. **Project context and exact-spelling glossary:** When a meeting belongs to a project with a description or vocabulary list (or when Personal vocabulary or `` `backticked` `` note terms are present), `NoteStore` passes `activeProjectContext` and `activeVocabulary` into `generateReport`, `generateFollowUpEmail`, and `ask` so Ollama understands project background and preserves exact spellings even if Whisper slightly misheard a rare term.

## Hardware-tier model advisor & resumable downloads

`ModelCatalog` (`Sources/Models/ModelCatalog.swift`) profiles each Mac's unified memory and Metal GPU headroom into five tiers (`Compact` 8–12 GB, `Standard` 16–20 GB, `Pro` 24–32 GB, `Pro / Max` 36–56 GB, and `Workstation` 64+ GB) so both Settings and the Setup Wizard (`OnboardingSheet.swift`) explain **why** a Whisper + Ollama pair fits the host machine:

- **Right-sized fit badges (`ModelFit`):** Classifies each model as `Recommended`, `Fits well`, `Lightweight` (avoiding undersized 3B/tiny recommendations on 32–64+ GB Macs), `Tight`, or `Too large`, with per-model and combined-pair unified-memory headroom explanations.
- **Resumable Pause / Resume & Stop (`RuntimeViewModel`):**
  - **Whisper downloads:** Pause via `URLSessionDownloadTask.cancel(byProducingResumeData:)` and resume seamlessly via `session.downloadTask(withResumeData:)` without losing downloaded bytes.
  - **Ollama pulls:** Pause cleanly cancels the active `/api/pull` stream and resumes from Ollama's on-disk partial blob cache on Resume, while Stop cancels without surfacing false error toasts. During onboarding, Setup Wizard downloads remain non-blocking so users can stop them or continue in the background while using the app.

## Visibility-aware system telemetry

`RuntimeViewModel` (`Sources/ViewModels/RuntimeViewModel.swift`) keeps background overhead near zero when Margin sits idle in the background:

| Signal | Cadence | Active When |
| :--- | :--- | :--- |
| `OllamaInstallation.detect()` | Event-driven | App launch, window activation, Settings open |
| Ollama `/api/tags` + `/api/ps` | `15 s` | App visible (paused while inactive) |
| CPU / RAM / disk metrics | `15 s` | App visible (paused while inactive) |
| `IOAccelerator` Metal GPU chart | `2 s` | Only while Settings (`Overview` / `Hardware & Storage`) is open |
