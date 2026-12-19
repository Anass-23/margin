"""Synthesize bilingual (English + Spanish) two-speaker meeting samples for the Margin notebooks.

Uses the locally cached Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice model on Apple Silicon (MPS)
when `qwen_tts` is available, with a macOS `say` fallback (`--backend say`).

Outputs under `notebooks/samples/`:
  - en_meeting_{mic,call}.wav   (24 kHz mono Float32)
  - es_meeting_{mic,call}.wav   (24 kHz mono Float32)
  - en_meeting_{mic,call}.caf   (48 kHz mono Float32, exact 68-byte Margin CAF layout)
  - es_meeting_{mic,call}.caf   (48 kHz mono Float32, exact 68-byte Margin CAF layout)
  - metadata.json               (ground-truth turns and timestamps)
"""

from __future__ import annotations

import argparse
import json
import os
import struct
import subprocess
import tempfile
import time
from pathlib import Path
from typing import Literal

import numpy as np
from scipy.io import wavfile
from scipy.signal import resample_poly

SAMPLES_DIR = Path(__file__).resolve().parent / "samples"
MODEL_ID = "Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice"

MEETINGS: dict[str, dict] = {
    "en_meeting": {
        "language": "English",
        "instruct": "Natural, clear conversational voice in a small engineering sync.",
        "say_voices": {"Microphone": "Daniel", "Call": "Samantha"},
        "turns": [
            (
                "Call",
                "Alice",
                "Vivian",
                "Hey Anass! Quick question before we merge the refactor. Why keep the core architecture flat instead of adding another abstraction layer?",
            ),
            (
                "Microphone",
                "Anass",
                "Ryan",
                "Hey Alice. Strong software design starts with simplicity and clear ownership. Premature abstractions usually hide state and make real bugs harder to trace.",
            ),
            (
                "Call",
                "Alice",
                "Vivian",
                "Makes sense, Anass. So we only extract an interface once we have two real implementations, and guard invariants with automated tests?",
            ),
            (
                "Microphone",
                "Anass",
                "Ryan",
                "Exactly. Make illegal states unrepresentable, push side effects to the edges, and let deterministic tests prove the system holds under load.",
            ),
        ],
    },
    "es_meeting": {
        "language": "Spanish",
        "instruct": "Voz conversacional clara y natural en una reunión técnica breve.",
        "say_voices": {"Microphone": "Mónica", "Call": "Paulina"},
        "turns": [
            (
                "Microphone",
                "Bob",
                "Ryan",
                "Hola Alice, ¿cómo salió la prueba de grabación con el micrófono y el audio de la llamada?",
            ),
            (
                "Call",
                "Alice",
                "Serena",
                "Muy bien, Bob. Grabamos a cuarenta y ocho kilohercios en punto flotante y el búfer circular no perdió ni un cuadro.",
            ),
            (
                "Microphone",
                "Bob",
                "Ryan",
                "Genial. ¿Y el detector de actividad vocal evitó que Whisper alucinara en los silencios?",
            ),
            (
                "Call",
                "Alice",
                "Serena",
                "Sí, recortó todos los tramos vacíos y el filtro eliminó el eco entre pistas automáticamente.",
            ),
        ],
    },
}


def write_margin_caf(path: Path, samples_48k: np.ndarray, sample_rate: float = 48_000.0) -> None:
    """Write a 48 kHz mono Float32 CAF file matching AudioTrackWriter.swift byte-for-byte."""
    pcm = np.ascontiguousarray(samples_48k, dtype="<f4")
    pcm_bytes = pcm.tobytes()
    data_chunk_size = 4 + len(pcm_bytes)  # mEditCount (4B) + PCM payload

    header = bytearray()
    header += b"caff"
    header += struct.pack(">HH", 1, 0)  # version=1, flags=0
    header += b"desc"
    header += struct.pack(">Q", 32)  # desc chunk size
    header += struct.pack(">d", sample_rate)  # mSampleRate (float64 BE)
    header += b"lpcm"
    header += struct.pack(
        ">IIIII",
        3,  # kCAFLinearPCMFormatFlagIsFloat (1) | IsLittleEndian (2)
        4,  # mBytesPerPacket
        1,  # mFramesPerPacket
        1,  # mChannelsPerFrame (mono)
        32,  # mBitsPerChannel
    )
    header += b"data"
    header += struct.pack(">q", data_chunk_size)  # offset 56: int64 BE
    header += struct.pack(">I", 0)  # mEditCount -> PCM starts at byte 68
    assert len(header) == 68

    path.write_bytes(bytes(header) + pcm_bytes)


def _normalize(arr: np.ndarray, target_peak: float = 0.85) -> np.ndarray:
    arr = np.asarray(arr, dtype=np.float32).squeeze()
    peak = float(np.max(np.abs(arr))) if arr.size else 0.0
    if peak > 0:
        arr = arr * (target_peak / peak)
    return arr


def _synthesize_qwen(meetings: dict[str, dict]) -> tuple[dict[str, list[np.ndarray]], int]:
    import torch
    from qwen_tts import Qwen3TTSModel

    if torch.backends.mps.is_available():
        device, dtype = "mps", torch.float16
    else:
        device, dtype = "cpu", torch.float32

    print(f"Loading {MODEL_ID} on {device} ({dtype})...", flush=True)
    t0 = time.perf_counter()
    try:
        model = Qwen3TTSModel.from_pretrained(
            MODEL_ID,
            device_map=device,
            dtype=dtype,
            local_files_only=True,
        )
    except Exception:
        model = Qwen3TTSModel.from_pretrained(MODEL_ID, device_map=device, dtype=dtype)
    print(f"Loaded in {time.perf_counter() - t0:.1f}s", flush=True)

    clips_by_meeting: dict[str, list[np.ndarray]] = {}
    sample_rate = 24_000

    for slug, spec in meetings.items():
        turns = spec["turns"]
        texts = [t[3] for t in turns]
        speakers = [t[2] for t in turns]
        languages = [spec["language"]] * len(turns)
        instructs = [spec["instruct"]] * len(turns)

        t1 = time.perf_counter()
        print(f"Synthesizing {slug} ({spec['language']}, {len(turns)} turns)...", flush=True)
        wavs, sr = model.generate_custom_voice(
            text=texts,
            language=languages,
            speaker=speakers,
            instruct=instructs,
        )
        sample_rate = int(sr)
        clips_by_meeting[slug] = [_normalize(w) for w in wavs]
        print(f"  Done in {time.perf_counter() - t1:.1f}s (sr={sample_rate} Hz)", flush=True)

    return clips_by_meeting, sample_rate


def _synthesize_say(meetings: dict[str, dict]) -> tuple[dict[str, list[np.ndarray]], int]:
    """Zero-dependency macOS `say` fallback producing 24 kHz mono Float32 clips."""
    sample_rate = 24_000
    clips_by_meeting: dict[str, list[np.ndarray]] = {}

    with tempfile.TemporaryDirectory() as tmp:
        tmp_dir = Path(tmp)
        for slug, spec in meetings.items():
            clips = []
            for idx, (track, _name, _voice, text) in enumerate(spec["turns"]):
                voice = spec["say_voices"][track]
                out_wav = tmp_dir / f"{slug}_{idx}.wav"
                subprocess.run(
                    [
                        "say",
                        "-v",
                        voice,
                        "-o",
                        str(out_wav),
                        "--data-format=LEF32@24000",
                        "--channels=1",
                        text,
                    ],
                    check=True,
                )
                sr, data = wavfile.read(out_wav)
                assert sr == sample_rate
                clips.append(_normalize(data))
            clips_by_meeting[slug] = clips

    return clips_by_meeting, sample_rate


def assemble_and_save(
    slug: str,
    spec: dict,
    clips: list[np.ndarray],
    sr: int,
    out_dir: Path,
) -> dict:
    # Realistic pacing: lead-in silence + natural conversational pauses between turns
    lead_in = int(0.8 * sr)
    inter_turn_pause = int(1.4 * sr)  # > 1.1s so Margin's VAD splits each turn cleanly
    tail_pad = int(0.8 * sr)

    mic_parts = [np.zeros(lead_in, dtype=np.float32)]
    call_parts = [np.zeros(lead_in, dtype=np.float32)]
    timeline = []
    cursor = lead_in

    for (track, speaker, voice, text), clip in zip(spec["turns"], clips):
        silence = np.zeros(len(clip), dtype=np.float32)
        timeline.append(
            {
                "source": track,
                "speaker": speaker,
                "voice": voice,
                "start_sec": round(cursor / sr, 3),
                "end_sec": round((cursor + len(clip)) / sr, 3),
                "text": text,
            }
        )
        if track == "Microphone":
            mic_parts.append(clip)
            call_parts.append(silence)
        else:
            mic_parts.append(silence)
            call_parts.append(clip)

        pause = np.zeros(inter_turn_pause, dtype=np.float32)
        mic_parts.append(pause)
        call_parts.append(pause)
        cursor += len(clip) + inter_turn_pause

    mic_parts.append(np.zeros(tail_pad, dtype=np.float32))
    call_parts.append(np.zeros(tail_pad, dtype=np.float32))

    mic_24k = np.concatenate(mic_parts)
    call_24k = np.concatenate(call_parts)

    # Save 24 kHz Float32 WAVs (native Qwen3-TTS output rate)
    wavfile.write(out_dir / f"{slug}_mic.wav", sr, mic_24k)
    wavfile.write(out_dir / f"{slug}_call.wav", sr, call_24k)

    # Resample 24 kHz -> 48 kHz and write exact Margin 68-byte .caf tracks
    up = 48_000 // np.gcd(48_000, sr)
    down = sr // np.gcd(48_000, sr)
    mic_48k = resample_poly(mic_24k, up, down).astype(np.float32)
    call_48k = resample_poly(call_24k, up, down).astype(np.float32)
    write_margin_caf(out_dir / f"{slug}_mic.caf", mic_48k, 48_000.0)
    write_margin_caf(out_dir / f"{slug}_call.caf", call_48k, 48_000.0)

    duration = len(mic_24k) / sr
    print(f"Saved {slug}: {duration:.2f}s (24 kHz WAV + 48 kHz Margin CAF)", flush=True)
    return {
        "language": spec["language"],
        "wav_sample_rate": sr,
        "caf_sample_rate": 48_000,
        "duration_sec": round(duration, 3),
        "turns": timeline,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--backend",
        choices=("auto", "qwen", "say"),
        default="auto",
        help="TTS backend to use (default: auto = Qwen3-TTS if installed, else macOS say).",
    )
    args = parser.parse_args()

    SAMPLES_DIR.mkdir(parents=True, exist_ok=True)
    backend: Literal["qwen", "say"]
    if args.backend == "auto":
        try:
            import qwen_tts  # noqa: F401

            backend = "qwen"
        except ImportError:
            backend = "say"
    else:
        backend = args.backend

    if backend == "qwen":
        clips_by_meeting, sr = _synthesize_qwen(MEETINGS)
    else:
        clips_by_meeting, sr = _synthesize_say(MEETINGS)

    metadata = {"backend": backend, "model": MODEL_ID if backend == "qwen" else "macos-say", "meetings": {}}
    for slug, spec in MEETINGS.items():
        metadata["meetings"][slug] = assemble_and_save(
            slug, spec, clips_by_meeting[slug], sr, SAMPLES_DIR
        )

    (SAMPLES_DIR / "metadata.json").write_text(json.dumps(metadata, indent=2, ensure_ascii=False) + "\n")
    print(f"Wrote metadata to {SAMPLES_DIR / 'metadata.json'}")


if __name__ == "__main__":
    main()
