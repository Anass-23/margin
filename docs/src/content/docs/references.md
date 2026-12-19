---
title: References
description: Signal processing, real-time concurrency, speech recognition, and Apple CoreAudio references cited across Margin's documentation and notebooks.
---

1. **Shannon, C. E. (1949).** *Communication in the Presence of Noise.* Proceedings of the IRE, 37(1), 10–21. [doi:10.1109/JRPROC.1949.232969](https://doi.org/10.1109/JRPROC.1949.232969)
2. **Oppenheim, A. V., & Schafer, R. W. (2009).** *Discrete-Time Signal Processing* (3rd ed.). Prentice Hall. Chapters 4 and 5 cover uniform PCM quantization SQNR, multirate decimation, and polyphase FIR anti-aliasing filters.
3. **Bencina, R. (2011).** *Real-Time Audio Programming 101: Time Waits for Nothing.* [rossbencina.com](http://www.rossbencina.com/code/real-time-audio-programming-101-time-waits-for-nothing). Canonical guide to lock-free, allocation-free audio callbacks.
4. **Herlihy, M., & Shavit, N. (2012).** *The Art of Multiprocessor Programming* (Revised 1st ed.). Morgan Kaufmann. Wait-free SPSC queues, acquire/release memory ordering, and cache-line false sharing.
5. **Apple Inc.** *Core Audio Format Specification 1.0.* [Apple Developer Documentation](https://developer.apple.com/library/archive/documentation/MusicAudio/Reference/CAFSpec/CAF_overview/CAF_overview.html). Documents the 64-bit `caff`/`desc`/`data` chunk layout and the `mChunkSize = -1` streaming sentinel.
6. **Apple Inc.** *Capturing System Audio with Core Audio Taps (`CATapDescription`, macOS 15+).* [Apple Developer Documentation](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps). Native system and per-process audio taps used by `ProcessTapEngine.swift`.
7. **Radford, A., Kim, J. W., Xu, T., Brockman, G., McLeavey, C., & Sutskever, I. (2023).** *Robust Speech Recognition via Large-Scale Weak Supervision.* Proceedings of the 40th International Conference on Machine Learning (ICML 2023). [arXiv:2212.04356](https://arxiv.org/abs/2212.04356). Whisper's 30 s Log-Mel front-end, multilingual multitask tokens, and `no_speech` thresholding.
8. **Stevens, S. S., Volkmann, J., & Newman, E. B. (1937).** *A Scale for the Measurement of the Psychological Magnitude Pitch.* Journal of the Acoustical Society of America, 8(3), 185–190. [doi:10.1121/1.1915893](https://doi.org/10.1121/1.1915893). Origins of the perceptual Mel pitch scale.
9. **Slaney, M. (1998).** *Auditory Toolbox, Version 2.* Interval Research Corporation Technical Report #1998-010. Defines the Slaney Mel filterbank and area normalization used by `librosa` and Whisper.
10. **Rabiner, L. R., & Schafer, R. W. (2011).** *Theory and Applications of Digital Speech Processing.* Prentice Hall. Short-time Fourier analysis of speech formants, fricatives, and time-domain energy VAD.
11. **Dao, T., Fu, D. Y., Ermon, S., Rudra, A., & Ré, C. (2022).** *FlashAttention: Fast and Memory-Efficient Exact Attention with IO-Awareness.* Advances in Neural Information Processing Systems (NeurIPS 2022). [arXiv:2205.14135](https://arxiv.org/abs/2205.14135). Basis of `flash_attn = true` in `WhisperEngine.swift`.
12. **Gerganov, G., & contributors.** *whisper.cpp: Port of OpenAI's Whisper model in C/C++.* [github.com/ggml-org/whisper.cpp](https://github.com/ggml-org/whisper.cpp). GGML/Metal inference runtime linked into Margin.
13. **Qwen Team.** *Qwen3-TTS (`Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice`).* [Hugging Face Model Card](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice). Local multilingual neural speech synthesizer used to generate the English and Spanish test dialogues.
