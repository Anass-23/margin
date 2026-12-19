@preconcurrency import AVFoundation
import Foundation
import Synchronization

enum WhisperPipelineTests {
    static func run() async -> SuiteSummary {
        await runSuite("WhisperPipelineTests") { suite in
            suite.test("SpeechActivityDetector rejects digital silence and quiet noise floor") {
                let sampleRate = 16_000
                let silence = [Float](repeating: 0, count: sampleRate * 10)
                expect(!SpeechActivityDetector.hasActiveSpeech(in: silence, trackName: "Microphone"))
                expectEqual(SpeechActivityDetector.speechRegions(in: silence, trackName: "Microphone").count, 0)

                // Low-level thermal noise (~0.0004) plus a single 40 ms transient click (< 100 ms gate)
                var quietRoom = [Float](repeating: 0, count: sampleRate * 8)
                for i in 0..<quietRoom.count {
                    quietRoom[i] = (i.isMultiple(of: 2) ? 0.0004 : -0.0004)
                }
                let clickStart = sampleRate * 3
                for i in clickStart..<(clickStart + 600) { // 37.5 ms single-frame click
                    quietRoom[i] = 0.08
                }
                expect(
                    !SpeechActivityDetector.hasActiveSpeech(in: quietRoom, trackName: "Microphone"),
                    "Single sub-100ms click over quiet room floor must not trigger VAD"
                )
                expectEqual(SpeechActivityDetector.speechRegions(in: quietRoom, trackName: "Microphone").count, 0)
            }

            suite.test("SpeechActivityDetector merges <1.1s pauses and separates longer pauses") {
                let sr = 16_000
                var samples = [Float](repeating: 0.0002, count: sr * 12)

                func fillSine(from startSec: Double, to endSec: Double, amp: Float) {
                    let lo = Int(startSec * Double(sr))
                    let hi = min(samples.count, Int(endSec * Double(sr)))
                    for i in lo..<hi {
                        let phase = 2.0 * Double.pi * 220.0 * Double(i) / Double(sr)
                        samples[i] = amp * Float(sin(phase))
                    }
                }

                // Two speech phrases separated by a 0.65s pause (< 1.1s -> merged into 1 region),
                // followed by a 2.4s silence gap (> 1.1s) and a third phrase (-> 2nd region).
                fillSine(from: 1.0, to: 2.4, amp: 0.12)
                fillSine(from: 3.05, to: 4.5, amp: 0.12)
                fillSine(from: 6.9, to: 8.6, amp: 0.12)

                expect(SpeechActivityDetector.hasActiveSpeech(in: samples, trackName: "Microphone"))
                let regions = SpeechActivityDetector.speechRegions(in: samples, trackName: "Microphone")
                expectEqual(regions.count, 2, "Expected short conversational pause to merge and long pause to split")
                if regions.count == 2 {
                    expect(regions[0].startSeconds <= 1.0 && regions[0].startSeconds >= 0.6)
                    expect(regions[0].endSeconds >= 4.5 && regions[0].endSeconds <= 5.0)
                    expect(regions[1].startSeconds <= 6.9 && regions[1].startSeconds >= 6.5)
                    expect(regions[1].endSeconds >= 8.6 && regions[1].endSeconds <= 9.1)
                }
            }

            suite.test("SpeechActivityDetector splits >28s continuous monologue at local RMS minimum") {
                let sr = 16_000
                // 40 seconds of continuous speech with a quiet breath dip at 23.0s..23.15s (inside 18s..28s search window)
                var monologue = [Float](repeating: 0, count: sr * 40)
                for i in 0..<monologue.count {
                    let sec = Double(i) / Double(sr)
                    let amp: Float = (sec >= 23.0 && sec < 23.15) ? 0.008 : 0.14
                    let phase = 2.0 * Double.pi * 190.0 * sec
                    monologue[i] = amp * Float(sin(phase))
                }

                let regions = SpeechActivityDetector.speechRegions(in: monologue, trackName: "Microphone")
                expectEqual(regions.count, 2, "40s continuous monologue must split into 2 <=28s regions")
                for region in regions {
                    let dur = region.endSeconds - region.startSeconds
                    expect(dur <= 28.05, "Region duration \(dur)s must fit inside 28s Whisper window budget")
                }
                if regions.count == 2 {
                    expectClose(
                        regions[0].endSeconds,
                        23.05,
                        accuracy: 0.20,
                        "First region should split at the 23.0s local RMS dip"
                    )
                    // 100 ms gentle overlap across forced monologue split
                    let overlapSec = regions[0].endSeconds - regions[1].startSeconds
                    expectClose(overlapSec, 0.10, accuracy: 0.06, "Expected ~100ms overlap at forced split")
                }
            }

            suite.test("TranscriptQualityFilter drops silence hallucinations, internal loops, and consecutive duplicates") {
                let input: [TranscriptQualityFilter.ScoredPassage] = [
                    // 1. Weak-RMS silence hallucination -> dropped
                    .init(
                        passage: Passage(source: "Microphone", seconds: 1.0, endSeconds: 2.5, text: "Thank you for watching."),
                        rms: 0.0025
                    ),
                    // 2. Pure sub-floor RMS -> dropped
                    .init(
                        passage: Passage(source: "Microphone", seconds: 3.0, endSeconds: 4.0, text: "Real words on dead silence"),
                        rms: 0.0004
                    ),
                    // 3. Internal 3-gram repetition loop -> dropped
                    .init(
                        passage: Passage(
                            source: "Microphone",
                            seconds: 5.0,
                            endSeconds: 9.0,
                            text: "we should deploy now we should deploy now we should deploy now"
                        ),
                        rms: 0.05
                    ),
                    // 4. Genuine thank-you with strong speech RMS -> kept
                    .init(
                        passage: Passage(source: "Microphone", seconds: 10.0, endSeconds: 11.2, text: "Thank you!"),
                        rms: 0.045
                    ),
                    // 5. Consecutive duplicate loop: second occurrence has >1.25x RMS -> replaces weaker first
                    .init(
                        passage: Passage(source: "Microphone", seconds: 14.0, endSeconds: 16.0, text: "Let us ship version two on Tuesday."),
                        rms: 0.020
                    ),
                    .init(
                        passage: Passage(source: "Microphone", seconds: 16.5, endSeconds: 18.5, text: "Let us ship version two on Tuesday!"),
                        rms: 0.040
                    ),
                    .init(
                        passage: Passage(source: "Microphone", seconds: 19.0, endSeconds: 21.0, text: "Let us ship version two on Tuesday."),
                        rms: 0.018
                    ),
                ]

                let kept = TranscriptQualityFilter.filterSingleTrack(input, trackName: "Microphone")
                expectEqual(kept.count, 2)
                if kept.count == 2 {
                    expectEqual(kept[0].passage.text, "Thank you!")
                    expectEqual(kept[1].passage.text, "Let us ship version two on Tuesday!")
                    expectClose(Double(kept[1].rms), 0.040, accuracy: 1e-5)
                }
            }

            suite.test("TranscriptQualityFilter deduplicates Call vs Microphone acoustic bleed") {
                let callTrack: [TranscriptQualityFilter.ScoredPassage] = [
                    // Remote speaker on Call (strong digital signal)
                    .init(
                        passage: Passage(source: "Call", seconds: 10.0, endSeconds: 12.2, text: "Can everyone see the latency dashboard?"),
                        rms: 0.060
                    ),
                    // Acoustic echo / Crosstalk where local user spoke into Mic much louder than Call bleed
                    .init(
                        passage: Passage(source: "Call", seconds: 20.4, endSeconds: 22.4, text: "Yes, P99 dropped under four milliseconds."),
                        rms: 0.010
                    ),
                ]
                let micTrack: [TranscriptQualityFilter.ScoredPassage] = [
                    // Laptop speaker bleeding remote voice into Microphone 180ms later at lower RMS -> dropped
                    .init(
                        passage: Passage(source: "Microphone", seconds: 10.18, endSeconds: 12.3, text: "Can everyone see the latency dashboard"),
                        rms: 0.022
                    ),
                    // Local user speaking directly into Microphone -> wins over weak Call echo
                    .init(
                        passage: Passage(source: "Microphone", seconds: 20.1, endSeconds: 22.2, text: "Yes, P99 dropped under four milliseconds."),
                        rms: 0.085
                    ),
                    // Distinct follow-up remark
                    .init(
                        passage: Passage(source: "Microphone", seconds: 25.0, endSeconds: 27.0, text: "Memory stayed flat across all three hours."),
                        rms: 0.055
                    ),
                ]

                let merged = TranscriptQualityFilter.mergeAndDeduplicateCrossTrack(mic: micTrack, call: callTrack)
                expectEqual(merged.count, 3)
                if merged.count == 3 {
                    expectEqual(merged[0].source, "Call")
                    expectEqual(merged[0].text, "Can everyone see the latency dashboard?")
                    expectEqual(merged[1].source, "Microphone")
                    expectEqual(merged[1].text, "Yes, P99 dropped under four milliseconds.")
                    expectEqual(merged[2].source, "Microphone")
                }
            }

            suite.test("Chunked 16 kHz CAF streamer resamples synthetic 48 kHz and 44.1 kHz files seamlessly across windows") {
                let tempDir = FileManager.default.temporaryDirectory
                    .appending(path: "MarginWhisperPipelineTests-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tempDir) }

                let caf48 = tempDir.appending(path: "Mic48k.caf")
                let caf441 = tempDir.appending(path: "Call44k1.caf")

                // Write 5.0s 48 kHz mono CAF (with a deliberate quiet dip around 1.75s inside first overlap band)
                try Self.writeSyntheticCAF(
                    to: caf48,
                    sampleRate: 48_000,
                    channels: 1,
                    durationSeconds: 5.0,
                    quietDipRange: 1.70..<1.85
                )
                // Write 5.0s 44.1 kHz stereo CAF
                try Self.writeSyntheticCAF(
                    to: caf441,
                    sampleRate: 44_100,
                    channels: 2,
                    durationSeconds: 5.0,
                    quietDipRange: nil
                )

                for (label, url) in [("48kHz", caf48), ("44.1kHz", caf441)] {
                    let collected = Mutex<[WhisperTranscriptionService.StreamedWindow16k]>([])
                    let totalSamples = try await WhisperTranscriptionService.streamMono16kWindows(
                        from: url,
                        windowSamples: 32_000, // 2.0s bounded window
                        overlapSamples: 8_000  // 0.5s overlap
                    ) { window in
                        collected.withLock { $0.append(window) }
                    }

                    let windows = collected.withLock { $0 }
                    expect(windows.count >= 3, "\(label): expected multi-window streaming (>= 3 windows), got \(windows.count)")
                    expectClose(
                        Double(totalSamples),
                        80_000.0,
                        accuracy: 256.0,
                        "\(label): expected ~80,000 resampled 16 kHz frames for 5.0s file"
                    )

                    var reconstructed = [Float]()
                    for (idx, w) in windows.enumerated() {
                        expect(w.samples.count <= 32_000, "\(label) window \(idx) exceeded bounded window capacity")
                        expect(!w.samples.contains(where: { $0.isNaN || $0.isInfinite }), "\(label) contained NaN/Inf")
                        if idx == 0 {
                            expectEqual(w.startSample, 0)
                            expectEqual(w.overlapSamples, 0)
                        } else {
                            let prev = windows[idx - 1]
                            expectEqual(w.overlapSamples, 8_000)
                            expectEqual(w.startSample, prev.endSample - Int64(w.overlapSamples))
                            let prevTail = Array(prev.samples.suffix(w.overlapSamples))
                            let curHead = Array(w.samples.prefix(w.overlapSamples))
                            expectEqual(curHead, prevTail, "\(label) overlap samples must match bit-for-bit across window \(idx)")
                        }
                        if idx < windows.count - 1 {
                            expect(!w.isFinal)
                        } else {
                            expect(w.isFinal)
                        }
                        reconstructed.append(contentsOf: w.nonOverlappingSamples)
                    }

                    expectEqual(Int64(reconstructed.count), totalSamples)

                    // For the 44.1 kHz continuous 440 Hz tone, verify phase continuity across window seam (sample 32,000)
                    if label == "44.1kHz", reconstructed.count > 32_010 {
                        let stepBefore = abs(reconstructed[31_999] - reconstructed[31_998])
                        let stepAcrossSeam = abs(reconstructed[32_000] - reconstructed[31_999])
                        expect(
                            stepAcrossSeam < 0.25 && abs(stepAcrossSeam - stepBefore) < 0.15,
                            "Persistent AVAudioConverter must have zero phase jump across window seam (step=\(stepAcrossSeam))"
                        )
                    }

                    // For the 48 kHz track with silence dip at 1.70..1.85s (inside 1.50..2.00s overlap of window 0),
                    // verify findQuietDip picks the silence dip cleanly.
                    if label == "48kHz", let first = windows.first, first.samples.count == 32_000 {
                        let overlapSlice = first.samples[24_000..<32_000] // 1.50s ..< 2.00s
                        let (dipOffset, dipRMS) = WhisperTranscriptionService.findQuietDip(in: overlapSlice)
                        let dipSec = 1.50 + Double(dipOffset) / 16_000.0
                        expect(dipRMS < 0.002, "Quiet dip RMS should be near zero inside silence gap, got \(dipRMS)")
                        expect(dipSec >= 1.68 && dipSec <= 1.88, "Quiet dip should land inside 1.70..1.85s gap, got \(dipSec)s")
                    }
                }
            }

            suite.test("WhisperEngine reports typed errors and honors pre-cancelled Task immediately") {
                let missingURL = FileManager.default.temporaryDirectory
                    .appending(path: "nonexistent-\(UUID().uuidString).bin")
                await expectThrows(of: WhisperError.modelMissing(missingURL.lastPathComponent)) {
                    try await WhisperEngine.shared.warmUp(model: missingURL)
                }

                // Pre-cancelled Task must throw CancellationError without touching disk or blocking
                let cancelTask = Task<[WhisperEngine.RawSegment], any Error> {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return try await WhisperEngine.shared.decode(
                        model: missingURL,
                        samples: [Float](repeating: 0.1, count: 16_000)
                    )
                }
                let err = await expectThrows {
                    try await cancelTask.value
                }
                expect(err is CancellationError, "Cancelled decode task must throw CancellationError")
            }
        }
    }

    private static func writeSyntheticCAF(
        to url: URL,
        sampleRate: Double,
        channels: AVAudioChannelCount,
        durationSeconds: Double,
        quietDipRange: Range<Double>?
    ) throws {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: channels,
            interleaved: false
        ) else {
            throw WhisperError.unsupportedAudioFormat("Failed to create synthetic test format")
        }
        let totalFrames = AVAudioFrameCount(sampleRate * durationSeconds)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: totalFrames),
              let channelData = buffer.floatChannelData else {
            throw WhisperError.unsupportedAudioFormat("Failed to allocate synthetic PCM buffer")
        }
        buffer.frameLength = totalFrames

        for frame in 0..<Int(totalFrames) {
            let t = Double(frame) / sampleRate
            let amp: Float
            if let quietDipRange, quietDipRange.contains(t) {
                amp = 0.0
            } else {
                amp = 0.25
            }
            let sample = amp * Float(sin(2.0 * Double.pi * 440.0 * t))
            for ch in 0..<Int(channels) {
                channelData[ch][frame] = sample
            }
        }

        var fileSettings = format.settings
        fileSettings[AVLinearPCMIsNonInterleaved] = false
        let audioFile = try AVAudioFile(
            forWriting: url,
            settings: fileSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        try audioFile.write(from: buffer)
    }
}
