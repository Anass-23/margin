"""Prepare web-ready MP3 demos, notebook pages, and codebase graph for Astro Starlight docs builds.

Reads the canonical 48 kHz Float32 `.caf` samples in `notebooks/samples/` and uses
`ffmpeg` to encode lightweight MP3 files into `docs/public/audio/` so every browser
can play them inside the interactive A/B Audio Lab.
"""

from __future__ import annotations

import base64
import html
import json
import re
import shutil
import struct
import subprocess
import tempfile
from pathlib import Path

import nbformat
import numpy as np
from scipy.io import wavfile
from scipy.signal import butter, filtfilt, resample_poly

REPO_ROOT = Path(__file__).resolve().parents[1]
SAMPLES_DIR = REPO_ROOT / "notebooks" / "samples"
NOTEBOOKS_SRC = REPO_ROOT / "notebooks"


def read_caf(path: Path) -> tuple[int, np.ndarray]:
    raw = path.read_bytes()
    sr = int(struct.unpack(">d", raw[20:28])[0])
    pcm = np.frombuffer(raw, dtype="<f4", offset=68).copy()
    return sr, pcm


def encode_mp3(samples: np.ndarray, sr: int, dest: Path, bitrate: str = "128k") -> None:
    peak = float(np.max(np.abs(samples))) if samples.size else 0.0
    if peak > 0.99:
        samples = samples * (0.95 / peak)
    pcm16 = np.clip(samples * 32767.0, -32768, 32767).astype(np.int16)
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=True) as tmp:
        wavfile.write(tmp.name, sr, pcm16)
        subprocess.run(
            [
                "ffmpeg",
                "-y",
                "-loglevel",
                "error",
                "-i",
                tmp.name,
                "-c:a",
                "libmp3lame",
                "-b:a",
                bitrate,
                str(dest),
            ],
            check=True,
        )


def generate_audio_assets(audio_out: Path) -> None:
    audio_out.mkdir(parents=True, exist_ok=True)

    sr_en, en_mic = read_caf(SAMPLES_DIR / "en_meeting_mic.caf")
    _, en_call = read_caf(SAMPLES_DIR / "en_meeting_call.caf")
    sr_es, es_mic = read_caf(SAMPLES_DIR / "es_meeting_mic.caf")
    _, es_call = read_caf(SAMPLES_DIR / "es_meeting_call.caf")

    # 1. Bilingual dual-track mixes
    encode_mp3(en_mic + en_call, sr_en, audio_out / "en_meeting_mix.mp3")
    encode_mp3(es_mic + es_call, sr_es, audio_out / "es_meeting_mix.mp3")

    # Downsample Spanish tracks to 16 kHz for bleed & VAD demos (matching Notebook 02)
    es_mic_16k = resample_poly(es_mic, 1, 3).astype(np.float32)
    es_call_16k = resample_poly(es_call, 1, 3).astype(np.float32)

    # 2. Dry mic vs. simulated laptop speaker bleed (28 ms delay, 3.4 kHz LPF, gain 0.22)
    encode_mp3(es_mic_16k, 16_000, audio_out / "es_mic_dry.mp3")
    b, a = butter(3, 3400.0 / 8000.0, btype="low")
    colored = filtfilt(b, a, es_call_16k.astype(np.float64)).astype(np.float32)
    delay = int(16_000 * 0.028)
    bleed = np.zeros_like(colored)
    bleed[delay:] = colored[:-delay] * 0.22
    encode_mp3(es_mic_16k + bleed, 16_000, audio_out / "es_mic_bleed.mp3")

    # 3. Bluetooth HFP 16 kHz -> 48 kHz clean resample vs. 3x rate-mismatch chipmunk bug
    hfp_clip_16k = resample_poly(es_mic[int(0.8 * sr_es) : int(5.0 * sr_es)], 1, 3).astype(np.float32)
    encode_mp3(resample_poly(hfp_clip_16k, 3, 1).astype(np.float32), 48_000, audio_out / "hfp_clean_48k.mp3")
    encode_mp3(hfp_clip_16k, 48_000, audio_out / "hfp_bug_3x.mp3")

    # 4. Adaptive VAD: -47 dBFS laptop fan hum vs. extracted speech region #1
    rng = np.random.default_rng(42)
    white = rng.normal(0.0, 1.0, size=len(es_mic_16k))
    bf, af = butter(2, 600.0 / 8000.0, btype="low")
    fan = filtfilt(bf, af, white).astype(np.float32)
    fan = fan / (float(np.sqrt(np.mean(fan ** 2))) + 1e-12) * 0.0045
    es_noisy = es_mic_16k + fan
    encode_mp3(es_noisy, 16_000, audio_out / "es_mic_noisy.mp3")

    # Region #1 (0.55 s to 7.80 s) matching SpeechActivityDetector.speechRegions
    encode_mp3(es_noisy[int(0.55 * 16_000) : int(7.80 * 16_000)], 16_000, audio_out / "es_vad_region1.mp3")
    print(f"Generated 8 web MP3 clips in {audio_out}")


def export_notebooks_for_starlight(docs_dir: Path) -> None:
    """Convert executed Jupyter notebooks into clean Starlight Markdown pages with PNG plots & MP3 audio."""
    nb_md_dir = docs_dir / "src" / "content" / "docs" / "notebooks"
    assets_dir = docs_dir / "public" / "notebooks-assets"
    nb_md_dir.mkdir(parents=True, exist_ok=True)
    assets_dir.mkdir(parents=True, exist_ok=True)

    specs = [
        (
            "01_audio_capture_dsp_and_formats.ipynb",
            "01-audio-capture-dsp-and-formats.md",
            "01 · Audio Capture, DSP & Formats",
            "PCM quantization, Float32 headroom, wait-free SPSC rings, aliasing, 68-byte CAF headers, and dBFS metering.",
            "nb01",
        ),
        (
            "02_spectrograms_vad_and_whisper.ipynb",
            "02-spectrograms-vad-and-whisper.md",
            "02 · Spectrograms, VAD & Whisper",
            "STFT and 128-bin Slaney Log-Mel spectrograms, adaptive energy VAD, local Whisper inference, and bleed deduplication.",
            "nb02",
        ),
    ]

    for src_name, dst_name, title, desc, prefix in specs:
        src_path = NOTEBOOKS_SRC / src_name
        if not src_path.exists():
            continue
        nb = nbformat.read(src_path, as_version=4)
        parts = [
            "---",
            f'title: "{title}"',
            f'description: "{desc}"',
            "---\n",
        ]
        img_counter = 0
        aud_counter = 0

        for cell in nb.cells:
            if cell.cell_type == "markdown":
                text = cell.source.strip()
                # Strip duplicate top-level H1 since Starlight renders frontmatter title as H1
                lines = text.splitlines()
                if lines and lines[0].startswith("# "):
                    lines = lines[1:]
                # Ensure remark-math treats single-line $$...$$ (including inside lists) as display blocks
                normalized_lines: list[str] = []
                for ln in lines:
                    m_math = re.match(r"^(\s*)\$\$(.+?)\$\$\s*$", ln)
                    if m_math:
                        indent, expr = m_math.group(1), m_math.group(2).strip()
                        if normalized_lines and normalized_lines[-1].strip() != "":
                            normalized_lines.append("")
                        normalized_lines.extend([f"{indent}$$", f"{indent}{expr}", f"{indent}$$", ""])
                    else:
                        normalized_lines.append(ln)
                text = "\n".join(normalized_lines).strip()
                if text:
                    parts.append(text + "\n")
            elif cell.cell_type == "code":
                code_src = cell.source.strip()
                if code_src:
                    parts.append(f"```python\n{code_src}\n```\n")

                pending_label: str | None = None
                for out in cell.get("outputs", []):
                    otype = out.get("output_type")
                    if otype == "stream":
                        stream_txt = out.get("text", "").rstrip()
                        if stream_txt:
                            parts.append(f'<pre class="nb-stdout">{html.escape(stream_txt)}</pre>\n')
                    elif otype in ("display_data", "execute_result"):
                        data = out.get("data", {})
                        if "image/png" in data:
                            img_counter += 1
                            img_name = f"{prefix}_fig{img_counter}.png"
                            (assets_dir / img_name).write_bytes(base64.b64decode(data["image/png"]))
                            parts.append(
                                f'<img class="nb-plot" src="/margin/notebooks-assets/{img_name}" alt="{title} figure {img_counter}" loading="lazy" />\n'
                            )
                        elif "text/html" in data:
                            raw_html = data["text/html"]
                            m_aud = re.search(r'src="data:audio/wav;base64,([^"]+)"', raw_html)
                            if m_aud:
                                aud_counter += 1
                                mp3_name = f"{prefix}_audio{aud_counter}.mp3"
                                wav_bytes = base64.b64decode(m_aud.group(1))
                                with tempfile.NamedTemporaryFile(suffix=".wav", delete=True) as tmp:
                                    tmp.write(wav_bytes)
                                    tmp.flush()
                                    subprocess.run(
                                        [
                                            "ffmpeg",
                                            "-y",
                                            "-loglevel",
                                            "error",
                                            "-i",
                                            tmp.name,
                                            "-c:a",
                                            "libmp3lame",
                                            "-b:a",
                                            "128k",
                                            str(assets_dir / mp3_name),
                                        ],
                                        check=True,
                                    )
                                label_html = (
                                    f'<div class="nb-audio-label">{pending_label}</div>'
                                    if pending_label
                                    else ""
                                )
                                pending_label = None
                                parts.append(
                                    f'<div class="nb-audio-card not-content">{label_html}'
                                    f'<audio controls preload="metadata" src="/margin/notebooks-assets/{mp3_name}"></audio></div>\n'
                                )
                            else:
                                clean_lbl = re.sub(r"<[^>]+>", "", raw_html).strip()
                                if clean_lbl:
                                    pending_label = html.escape(clean_lbl)

        (nb_md_dir / dst_name).write_text("\n".join(parts), encoding="utf-8")
    print(f"Exported Starlight notebook pages to {nb_md_dir}")


def generate_codebase_graph(docs_dir: Path) -> None:
    """Scan Sources/**/*.swift and emit a real file-level dependency graph for CodebaseGraph.astro."""
    sources_dir = REPO_ROOT / "Sources"
    swift_files = sorted(sources_dir.rglob("*.swift"))

    layer_meta = {
        "App": {"label": "App", "order": 0},
        "Views": {"label": "Views", "order": 1},
        "ViewModels": {"label": "ViewModels", "order": 2},
        "Audio": {"label": "Services · Audio", "order": 3},
        "AI": {"label": "Services · AI", "order": 4},
        "Support": {"label": "Editor & System", "order": 5},
        "Models": {"label": "Models", "order": 6},
    }

    type_re = re.compile(
        r"^\s*(?:public\s+|internal\s+|final\s+|indirect\s+)*"
        r"(?:class|struct|actor|enum|protocol)\s+([A-Z][A-Za-z0-9_]+)\b",
        re.MULTILINE,
    )

    nodes = []
    file_texts: dict[str, str] = {}
    type_to_file: dict[str, str] = {}

    for sf in swift_files:
        rel = sf.relative_to(REPO_ROOT).as_posix()
        parts = sf.relative_to(sources_dir).parts
        top = parts[0]
        if top == "Services" and len(parts) >= 2:
            sub = parts[1]
            layer = sub if sub in ("Audio", "AI") else "Support"
        elif top in layer_meta:
            layer = top
        else:
            layer = "Support"

        text = sf.read_text(encoding="utf-8", errors="ignore")
        lines = text.count("\n") + 1
        file_texts[rel] = text

        # Extract top-level meaningful Swift type names (ignore tiny generic names)
        declared = []
        seen = set()
        for m in type_re.finditer(text):
            tname = m.group(1)
            if len(tname) >= 4 and tname not in seen and tname not in ("CodingKeys", "Details", "State", "Phase", "Region", "Action"):
                seen.add(tname)
                declared.append(tname)
                type_to_file.setdefault(tname, rel)

        nodes.append(
            {
                "id": rel,
                "name": sf.stem,
                "path": rel,
                "layer": layer,
                "layerLabel": layer_meta[layer]["label"],
                "lines": lines,
                "types": declared[:6],
            }
        )

    # Build directed edges A -> B when file A mentions a declared type from file B
    edges_set: set[tuple[str, str]] = set()
    type_patterns = {t: re.compile(rf"\b{re.escape(t)}\b") for t in type_to_file}

    for node in nodes:
        src_id = node["id"]
        src_text = file_texts[src_id]
        for tname, target_id in type_to_file.items():
            if target_id == src_id:
                continue
            if type_patterns[tname].search(src_text):
                edges_set.add((src_id, target_id))

    edges = [{"source": s, "target": t} for s, t in sorted(edges_set)]

    out_path = docs_dir / "src" / "data" / "codebase-graph.json"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(
        json.dumps({"layers": layer_meta, "nodes": nodes, "edges": edges}, indent=2) + "\n",
        encoding="utf-8",
    )
    print(f"Generated codebase graph: {len(nodes)} Swift files, {len(edges)} dependency edges -> {out_path}")


def main() -> None:
    if shutil.which("ffmpeg") is None:
        raise SystemExit("ffmpeg is required to transcode web audio assets (brew install ffmpeg).")

    docs_dir = REPO_ROOT / "docs"
    generate_audio_assets(docs_dir / "public" / "audio")
    export_notebooks_for_starlight(docs_dir)
    generate_codebase_graph(docs_dir)


if __name__ == "__main__":
    main()
