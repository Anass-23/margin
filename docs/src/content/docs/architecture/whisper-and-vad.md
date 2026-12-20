---
title: Whisper, Spectrograms & VAD
description: Log-Mel front-end math, SIMD adaptive energy VAD, Metal inference isolation, cross-track bleed deduplication, and live vs. post-meeting passes.
---

Margin links `libwhisper` and `libggml` directly in-process over Apple Metal (`Sources/Services/Audio/WhisperEngine.swift`), defaulting to `ggml-large-v3-turbo.bin` with automatic language detection (`-l auto`).

## Spectrogram analysis: what runs in Swift vs. inside Whisper

A common question about Margin's audio pipeline is whether it performs spectrogram analysis. The answer splits cleanly across the boundary between Swift and `whisper.cpp`:

- **Margin's Swift code stays in the time domain:** `AudioRingBuffer`, `AudioTrackWriter`, and `SpeechActivityDetector` operate purely on PCM waveforms and SIMD short-time RMS energy.
- **Whisper immediately transforms every speech region into a 128-bin Log-Mel spectrogram** inside the C/Metal encoder before any transformer layer executes (Radford et al., 2023).

Specifically, given 16 kHz mono audio, `whisper.cpp` computes a Short-Time Fourier Transform (STFT) with a 25 ms Hann window ($N = 400$ samples) and 10 ms hop ($H = 160$ samples) (Rabiner & Schafer, 2011):

$$
X[m, k] = \sum_{n=0}^{N-1} w[n]\, x[mH + n]\, e^{-j\frac{2\pi k n}{N}}, \qquad w[n] = \frac{1}{2}\!\left(1 - \cos\!\left(\frac{2\pi n}{N}\right)\right)
$$

Because human pitch perception is roughly logarithmic (Stevens, Volkmann & Newman, 1937), the 201 linear power bins $|X[m, k]|^2$ are projected through a Slaney area-normalized triangular Mel filterbank $\mathbf{F} \in \mathbb{R}^{128 \times 201}$ (Slaney, 1998) and log-compressed:

$$
S_{\text{mel}}[m, b] = \sum_{k=0}^{200} F[b, k]\, |X[m, k]|^2
$$

$$
\tilde{S}[m, b] = \frac{\max\!\left(\log_{10}\!\left(\max(S_{\text{mel}}[m, b], 10^{-10})\right),\, \log_{10} S_{\max} - 8.0\right) + 4.0}{4.0}
$$

(`whisper-base` uses 80 Mel bins, while `large-v3-turbo` uses 128 Mel bins alongside a 4-layer pruned decoder for ~6–8x faster greedy Metal inference.)

## Adaptive time-domain energy VAD

Feeding silence into Whisper is the primary trigger for autoregressive hallucination loops (`"Thank you for watching"`, `"Subtitles by the Amara.org community"`, or repeated phrases). `SpeechActivityDetector.speechRegions` (`Sources/Services/Audio/LiveWhisper.swift`) strips silence in pure Accelerate SIMD before Whisper ever runs:

1. Compute 50 ms frame RMS ($L = 800$ samples at 16 kHz) via `vDSP_rmsqv`:

   $$
   r_i = \sqrt{\frac{1}{L} \sum_{n=0}^{L-1} x[iL + n]^2}
   $$

2. Estimate the ambient room noise floor from the 15th percentile $Q_{0.15}$ of non-zero frame energies:

   $$
   \tau = \max\!\big(\tau_{\min},\, \min(0.015,\, 2.5 \cdot Q_{0.15}(\{r_i : r_i > 10^{-6}\}))\big)
   $$

   with $\tau_{\min} = 0.0028$ for `Microphone` and $0.0012$ for `Call`. The `0.015` cap ensures continuous loud speech never raises the threshold above itself.
3. Require at least 2 consecutive active frames (`100 ms`) to reject keystrokes and desk clicks.
4. Merge natural pauses shorter than `1.1 s`, pad `300 ms` before onset and `350 ms` after tail so consonants are never clipped, and split monologues longer than `28.0 s` at the quietest local dip so every chunk fits cleanly inside Whisper's native 30-second window.

## Metal inference isolation (`WhisperEngine`)

`WhisperEngine` confines all blocking C calls (`whisper_init_from_file_with_params`, `whisper_full`, `whisper_free`) to a dedicated serial queue (`Margin.whisper.inference`) so Swift's cooperative thread pool is never starved:

- **`flash_attn = true`:** Uses tiled FlashAttention (Dao et al., 2022) in Metal SRAM to speed up decoding and cut temporary memory usage.
- **`no_context = true`:** Clears `ctx->state->prompt_past` between calls so a hallucination in one speech turn cannot poison subsequent windows.
- **`< 5 ms` cancellation:** Installs a `ggml_abort_callback` backed by a `Synchronization.Atomic<Bool>` flipped inside `withTaskCancellationHandler`, aborting active GPU decodes almost instantly when the user clicks End.
- **Unified memory co-residency:** Subscribes to `DispatchSourceMemoryPressure` (`.warning`, `.critical`) and automatically calls `evictIfConstrainedMemory()` on Macs with `<= 20 GB` unified memory right after post-meeting transcription so Ollama can load an 8B–14B synthesis model without swapping.

## Domain vocabulary and `initial_prompt` biasing

General-purpose speech models frequently misspell internal product names, engineering acronyms, and teammate names. `VocabularyPromptBuilder` (`Sources/Models/Vocabulary.swift`) composes a compact, case-insensitively deduplicated `initial_prompt` before every decode by merging four sources in priority order:

1. **Project vocabulary:** Terms configured per project in **Edit Project** (`Projects.json`).
2. **Personal vocabulary:** Cross-project terms configured in **Settings → Speech** (`globalVocabularyText`).
3. **Inline note terms:** Short `` `backticked` `` identifiers (2 to 36 characters, up to 3 words, skipping fenced code blocks) extracted automatically from the meeting's notes.
4. **Meeting title:** Included when non-empty and not a default placeholder.

The composed prompt is capped at **640 characters** (~160 tokens) without splitting mid-term so it stays safely inside Whisper's 224-token prompt window. Both `WhisperTranscriptionService` (post-meeting decode) and `LiveWhisper` (combined with each track's rolling `contextTail` via `combineLivePrompt`) pass this prompt into `WhisperEngine.decode`.

## Hallucination filtering and acoustic bleed deduplication

`TranscriptQualityFilter` (`Sources/Services/Audio/LiveWhisper.swift`) runs two cleanup stages:

1. **Single-track filter (`filterSingleTrack`):** Drops segments whose underlying audio RMS falls below the silence floor (`0.0014` Mic, `0.0007` Call), strips weak-energy known silence hallucinations, rejects internal runaway n-gram loops (`isInternalRepetitionLoop`), and collapses consecutive duplicate lines within `10 s` (`tokenSimilarity >= 0.85`).
2. **Cross-track acoustic bleed deduplication (`mergeAndDeduplicateCrossTrack`):** When someone joins a call on laptop speakers without headphones, remote audio leaks into the local microphone:

   $$
   x_{\text{mic}}[n] = s_{\text{local}}[n] + \big(h_{\text{room}} * s_{\text{call}}\big)[n - \Delta_{\text{delay}}] + \eta[n]
   $$

   Margin compares `Microphone` and `Call` passages using pre-hashed sorted 64-bit FNV-1a token sets $(A, B)$ with zero heap allocations:

   $$
   J(A, B) = \frac{|A \cap B|}{|A \cup B|} \ge 0.72 \quad \land \quad |t_m - t_c| \le 1.8\text{ s}
   $$

   When both conditions hold, Margin drops the weaker echo:

   $$
   \text{drop Mic if } 1.35 \cdot \text{RMS}_{\text{call}} \ge \text{RMS}_{\text{mic}}, \quad \text{otherwise drop Call}
   $$

## Live streaming vs. post-meeting transcription

Margin intentionally runs two Whisper pipelines over each recording:

```mermaid
flowchart TB
    subgraph Live["During Call · LiveWhisper Actor"]
        direction TB
        LF["LiveAudioFeed<br/>60 s in-memory 16 kHz ring"] --> LW["Rolling <= 20 s window<br/>tailRMS pause commit"]
        LW --> ITW["IncrementalTranscriptWindow<br/>O(1) 6 s freeze + isVolatile drafts"]
        ITW --> Preview["Live UI Preview<br/>in-memory only"]
    end

    subgraph Post["After Stop · WhisperTranscriptionService"]
        direction TB
        Disk["Microphone.caf / Call.caf<br/>Full 48 kHz tracks on disk"] --> Chunk["Mono16kWindowReader<br/>10-min chunks + 1 s quiet dip"]
        Chunk --> VAD["SpeechActivityDetector<br/>Full-track <= 28 s regions"]
        VAD --> Filter["TranscriptQualityFilter<br/>Full-meeting bleed dedup"]
        Filter --> Saved["Whisper-transcript.json<br/>Cached canonical transcript"]
    end
```

| Dimension | Live Preview (`LiveWhisper`) | Post-Meeting Pass (`WhisperTranscriptionService`) |
| :--- | :--- | :--- |
| **Input** | In-memory 60 s `LiveAudioFeed` | Finalized `.caf` tracks streamed in 10-minute windows (`38.4 MB` ceiling) |
| **Boundary quality** | Rolling up to `20 s`, committing on trailing silence or at `18 s` | Full VAD turn boundaries with `1.0 s` quiet-dip handoff between 10-min chunks |
| **Lag recovery** | Skips ahead from `> 24 s` behind to `total - 12 s` to stay live | Never drops audio, recovering any live-skipped span from disk |
| **Persistence** | Memory only (`isVolatile` italicized drafts) | Atomically written to `Whisper-transcript.json` and reused by Ask Margin / Enhance Notes |

See [Notebook 02](/notebooks/02-spectrograms-vad-and-whisper/) to inspect real 128-bin Log-Mel spectrograms, live Whisper outputs on English and Spanish calls, and simulated bleed deduplication, or try the interactive players in the [Audio Lab](/audio-lab/).
