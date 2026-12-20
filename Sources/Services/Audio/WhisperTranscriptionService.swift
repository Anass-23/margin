@preconcurrency import AVFoundation
import Accelerate
import Foundation
import OSLog
import Synchronization

/// Single-shot atomic gate for `AVAudioConverterInputBlock` during streaming chunk conversion.
private final class SingleBufferGate: Sendable {
    private let supplied = Atomic<Bool>(false)

    func takeOnce() -> Bool {
        !supplied.exchange(true, ordering: .relaxed)
    }
}

/// Actor-isolated streaming reader that converts any `.caf` / `.m4a` file into bounded 16 kHz mono
/// Float32 windows using a single persistent `AVAudioConverter` across the entire file.
private actor Mono16kWindowReader {
    private let file: AVAudioFile
    private let converter: AVAudioConverter
    private let readBuf: AVAudioPCMBuffer
    private let outBuf: AVAudioPCMBuffer
    private let totalSrcFrames: AVAudioFramePosition
    private let windowSamples: Int
    private let overlapSamples: Int

    private var rollingSamples: [Float] = []
    private var rollingStartSample: Int64 = 0
    private var previousOverlap: Int = 0
    private var reachedEOF = false
    private var emittedFinal = false

    init(url: URL, windowSamples: Int, overlapSamples: Int) throws {
        let safeWindow = max(4_096, windowSamples)
        let safeOverlap = max(0, min(overlapSamples, safeWindow / 2))
        self.windowSamples = safeWindow
        self.overlapSamples = safeOverlap

        let openedFile: AVAudioFile
        do {
            openedFile = try AVAudioFile(forReading: url)
        } catch {
            throw WhisperError.unsupportedAudioFormat("\(url.lastPathComponent): \(error.localizedDescription)")
        }

        let srcFormat = openedFile.processingFormat
        let totalFrames = openedFile.length
        guard srcFormat.sampleRate > 0, srcFormat.channelCount > 0 else {
            throw WhisperError.unsupportedAudioFormat(url.lastPathComponent)
        }
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: LiveAudioFeed.sampleRate,
            channels: 1,
            interleaved: false
        ), let conv = AVAudioConverter(from: srcFormat, to: targetFormat) else {
            throw WhisperError.unsupportedAudioFormat(
                "\(url.lastPathComponent) (\(Int(srcFormat.sampleRate)) Hz, \(srcFormat.channelCount) ch)"
            )
        }

        let readChunkFrames: AVAudioFrameCount = 65_536
        let outCap = AVAudioFrameCount(
            ceil(Double(readChunkFrames) * (LiveAudioFeed.sampleRate / srcFormat.sampleRate))
        ) + 256
        guard let inPCM = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: readChunkFrames),
              let outPCM = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) else {
            throw WhisperError.unsupportedAudioFormat("Could not allocate audio conversion buffers")
        }

        self.file = openedFile
        self.converter = conv
        self.readBuf = inPCM
        self.outBuf = outPCM
        self.totalSrcFrames = totalFrames

        if totalFrames <= 0 {
            self.reachedEOF = true
            self.emittedFinal = true
        } else {
            let expectedTotal = Int(ceil(Double(totalFrames) * (LiveAudioFeed.sampleRate / srcFormat.sampleRate))) + 256
            self.rollingSamples.reserveCapacity(min(safeWindow + Int(outCap), max(0, expectedTotal)))
        }
    }

    func nextWindow() throws -> WhisperTranscriptionService.StreamedWindow16k? {
        guard !emittedFinal else { return nil }

        let readChunkFrames = readBuf.frameCapacity
        let localReadBuf = readBuf
        let localOutBuf = outBuf

        while !reachedEOF && rollingSamples.count < windowSamples {
            try Task.checkCancellation()
            if file.framePosition < totalSrcFrames {
                localReadBuf.frameLength = 0
                do {
                    try file.read(into: localReadBuf, frameCount: readChunkFrames)
                } catch {
                    throw WhisperError.unsupportedAudioFormat(error.localizedDescription)
                }

                if localReadBuf.frameLength == 0 {
                    flushConverterTail()
                    reachedEOF = true
                    break
                }

                let gate = SingleBufferGate()
                var convError: NSError?
                localOutBuf.frameLength = 0
                converter.convert(to: localOutBuf, error: &convError) { _, status in
                    guard gate.takeOnce() else {
                        status.pointee = .noDataNow
                        return nil
                    }
                    status.pointee = .haveData
                    return localReadBuf
                }
                if let convError {
                    throw WhisperError.unsupportedAudioFormat(convError.localizedDescription)
                }
                if localOutBuf.frameLength > 0, let ch = localOutBuf.floatChannelData?[0] {
                    rollingSamples.append(
                        contentsOf: UnsafeBufferPointer(start: ch, count: Int(localOutBuf.frameLength))
                    )
                }

                if file.framePosition >= totalSrcFrames {
                    flushConverterTail()
                    reachedEOF = true
                }
            } else {
                flushConverterTail()
                reachedEOF = true
            }
        }

        guard !rollingSamples.isEmpty else {
            emittedFinal = true
            return nil
        }

        if reachedEOF && rollingSamples.count <= windowSamples {
            let finalSamples = rollingSamples
            let start = rollingStartSample
            let overlap = previousOverlap
            rollingSamples = []
            emittedFinal = true
            return WhisperTranscriptionService.StreamedWindow16k(
                startSample: start,
                overlapSamples: overlap,
                samples: finalSamples,
                isFinal: true
            )
        }

        let emitCount = min(windowSamples, rollingSamples.count)
        let emitted = Array(rollingSamples.prefix(emitCount))
        let start = rollingStartSample
        let overlap = previousOverlap

        let keepOverlap = min(overlapSamples, emitCount)
        let dropCount = max(1, emitCount - keepOverlap)
        rollingSamples.removeFirst(dropCount)
        rollingStartSample += Int64(dropCount)
        previousOverlap = keepOverlap

        return WhisperTranscriptionService.StreamedWindow16k(
            startSample: start,
            overlapSamples: overlap,
            samples: emitted,
            isFinal: false
        )
    }

    private func flushConverterTail() {
        let localOutBuf = outBuf
        while true {
            var tailError: NSError?
            localOutBuf.frameLength = 0
            let status = converter.convert(to: localOutBuf, error: &tailError) { _, inputStatus in
                inputStatus.pointee = .endOfStream
                return nil
            }
            if tailError != nil {
                break
            }
            if localOutBuf.frameLength > 0, let ch = localOutBuf.floatChannelData?[0] {
                rollingSamples.append(
                    contentsOf: UnsafeBufferPointer(start: ch, count: Int(localOutBuf.frameLength))
                )
            }
            if status == .endOfStream || status == .error || localOutBuf.frameLength == 0 {
                break
            }
        }
    }
}

/// Runs full-accuracy Whisper transcription on recorded meeting tracks (`Microphone` & `Call`)
/// using bounded 10-minute chunked `.caf` streaming, adaptive speech-region VAD segmentation,
/// isolated Metal decoding (`no_context = true`), hallucination-loop suppression, and cross-track
/// acoustic bleed deduplication.
struct WhisperTranscriptionService: Sendable {
    static let shared = WhisperTranscriptionService()

    /// 10 minutes at 16 kHz mono Float32 (`9,600,000` samples = `38.4 MB` ceiling).
    static let defaultWindowSamples: Int = 10 * 60 * 16_000
    /// 1.0-second boundary overlap (`16,000` samples) for quiet-dip handoff between windows.
    static let defaultOverlapSamples: Int = 16_000

    struct StreamedWindow16k: Sendable, Equatable {
        let startSample: Int64
        let overlapSamples: Int
        let samples: [Float]
        let isFinal: Bool

        var startSeconds: Double { Double(startSample) / LiveAudioFeed.sampleRate }
        var endSample: Int64 { startSample + Int64(samples.count) }
        var endSeconds: Double { Double(endSample) / LiveAudioFeed.sampleRate }
        var nonOverlappingSamples: ArraySlice<Float> { samples[overlapSamples...] }
    }

    func audioURL(in folder: URL, track name: String) -> URL? {
        ["caf", "m4a"]
            .map { folder.appending(path: "\(name).\($0)") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    struct TranscriptionProgress: Sendable, Equatable {
        let fraction: Double
        let track: String?
        let stage: String
        let detectedLanguage: String?

        var languageDisplayName: String? {
            guard let code = detectedLanguage, !code.isEmpty else { return nil }
            if let localized = Locale.current.localizedString(forLanguageCode: code), !localized.isEmpty {
                return localized.prefix(1).uppercased() + localized.dropFirst()
            }
            return code.uppercased()
        }
    }

    func transcribe(
        folder: URL,
        force: Bool = false,
        initialPrompt: String = "",
        onProgress: (@Sendable (TranscriptionProgress) -> Void)? = nil
    ) async throws -> [Passage] {
        let saved = Engines.transcriptFile(folder)
        if !force, FileManager.default.fileExists(atPath: saved.path) {
            return try JSONDecoder().decode([Passage].self, from: Data(contentsOf: saved))
        }

        let model = try Engines.whisperURL(Engines.whisper)
        onProgress?(TranscriptionProgress(
            fraction: 0.02,
            track: nil,
            stage: "Preparing Whisper \(Engines.name(Engines.whisper))…",
            detectedLanguage: nil
        ))
        do {
            let result = try await transcribeWithModel(
                folder: folder,
                model: model,
                saved: saved,
                initialPrompt: initialPrompt,
                onProgress: onProgress
            )
            await WhisperEngine.shared.evictIfConstrainedMemory()
            return result
        } catch {
            await WhisperEngine.shared.evictIfConstrainedMemory()
            throw error
        }
    }

    // MARK: - Chunked 16 kHz Audio Streaming

    /// Streams any `.caf` or `.m4a` file in bounded 16 kHz mono Float32 windows (`defaultWindowSamples`
    /// = 10 minutes / 38.4 MB max) using one persistent `AVAudioConverter` across the entire file.
    @discardableResult
    static func streamMono16kWindows(
        from url: URL,
        windowSamples: Int = WhisperTranscriptionService.defaultWindowSamples,
        overlapSamples: Int = WhisperTranscriptionService.defaultOverlapSamples,
        onWindow: @Sendable (StreamedWindow16k) async throws -> Void
    ) async throws -> Int64 {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw WhisperError.unsupportedAudioFormat("Audio file missing: \(url.lastPathComponent)")
        }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard fileSize > 128 else { return 0 }

        let reader = try Mono16kWindowReader(
            url: url,
            windowSamples: windowSamples,
            overlapSamples: overlapSamples
        )
        var totalSamples: Int64 = 0
        while let window = try await reader.nextWindow() {
            try Task.checkCancellation()
            totalSamples = window.endSample
            try await onWindow(window)
        }
        return totalSamples
    }

    /// Finds the sample offset and RMS of the quietest 50 ms frame inside an overlap slice so
    /// 10-minute window boundaries hand off cleanly inside a natural pause or breath dip.
    static func findQuietDip(in overlapSlice: ArraySlice<Float>) -> (offset: Int, rms: Float) {
        let count = overlapSlice.count
        let frameSamples = 800 // 50 ms at 16 kHz
        guard count >= frameSamples else {
            return (count / 2, 0)
        }

        let frameCount = count / frameSamples
        var bestFrame = frameCount / 2
        var bestRMS = Float.greatestFiniteMagnitude

        overlapSlice.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for i in 0..<frameCount {
                var r: Float = 0
                vDSP_rmsqv(base.advanced(by: i * frameSamples), 1, &r, vDSP_Length(frameSamples))
                if r < bestRMS {
                    bestRMS = r
                    bestFrame = i
                }
            }
        }
        let midpointOffset = min(count, bestFrame * frameSamples + frameSamples / 2)
        return (midpointOffset, bestRMS.isFinite ? bestRMS : 0)
    }

    // MARK: - VAD-Segmented Multi-Window Track Decode

    private func transcribeWithModel(
        folder: URL,
        model: URL,
        saved: URL,
        initialPrompt: String,
        onProgress: (@Sendable (TranscriptionProgress) -> Void)?
    ) async throws -> [Passage] {
        var scoredByTrack: [String: [TranscriptQualityFilter.ScoredPassage]] = [:]
        var trackErrors = [any Error]()

        let trackEntries: [(name: String, url: URL, durationSec: Double)] = ["Microphone", "Call"].compactMap { name in
            guard let url = audioURL(in: folder, track: name) else { return nil }
            let duration = Self.estimatedDurationSeconds(of: url)
            return (name, url, duration)
        }
        let totalDuration = max(1.0, trackEntries.reduce(0.0) { $0 + $1.durationSec })
        var completedDuration = 0.0
        var lastLanguage: String? = nil

        for entry in trackEntries {
            try Task.checkCancellation()
            let baseOffset = completedDuration
            do {
                let (scored, trackLang) = try await transcribeTrack(
                    url: entry.url,
                    name: entry.name,
                    model: model,
                    trackDurationSec: max(1.0, entry.durationSec),
                    initialLanguage: lastLanguage,
                    initialPrompt: initialPrompt
                ) { trackFraction, detectedLang in
                    if let detectedLang { lastLanguage = detectedLang }
                    let overall = min(0.96, max(0.03, (baseOffset + entry.durationSec * trackFraction) / totalDuration))
                    onProgress?(TranscriptionProgress(
                        fraction: overall,
                        track: entry.name,
                        stage: "Transcribing",
                        detectedLanguage: detectedLang ?? lastLanguage
                    ))
                }
                if let trackLang { lastLanguage = trackLang }
                scoredByTrack[entry.name] = scored
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Isolate per-track failures so an empty/corrupt Call.caf NEVER discards Microphone.caf!
                AppLog.whisper.error(
                    "Track \(entry.name, privacy: .public) transcription error: \(error.localizedDescription, privacy: .public)"
                )
                trackErrors.append(error)
            }
            completedDuration += entry.durationSec
        }

        onProgress?(TranscriptionProgress(
            fraction: 0.98,
            track: nil,
            stage: "Finalizing transcript…",
            detectedLanguage: lastLanguage
        ))

        let result = TranscriptQualityFilter.mergeAndDeduplicateCrossTrack(
            mic: scoredByTrack["Microphone"] ?? [],
            call: scoredByTrack["Call"] ?? []
        )

        guard !result.isEmpty else {
            if let firstError = trackErrors.first {
                throw firstError
            }
            throw WhisperError.noSpeechRecognized
        }

        try JSONEncoder().encode(result).write(to: saved, options: .atomic)
        onProgress?(TranscriptionProgress(
            fraction: 1.0,
            track: nil,
            stage: "Done",
            detectedLanguage: lastLanguage
        ))
        return result
    }

    private static func estimatedDurationSeconds(of url: URL) -> Double {
        guard let file = try? AVAudioFile(forReading: url),
              file.fileFormat.sampleRate > 0 else {
            return 1.0
        }
        return max(1.0, Double(file.length) / file.fileFormat.sampleRate)
    }

    private func transcribeTrack(
        url: URL,
        name: String,
        model: URL,
        trackDurationSec: Double,
        initialLanguage: String?,
        initialPrompt: String,
        onTrackProgress: (Double, String?) -> Void
    ) async throws -> ([TranscriptQualityFilter.ScoredPassage], String?) {
        let reader = try await openReaderIfNonEmpty(url: url)
        guard let reader else { return ([], initialLanguage) }

        var rawScored = [TranscriptQualityFilter.ScoredPassage]()
        var nextStartInOverlap = 0
        var totalSamples16k: Int64 = 0
        var windowCount = 0
        var totalRegions = 0
        var detectedLanguage = initialLanguage

        onTrackProgress(0.0, detectedLanguage)

        while let window = try await reader.nextWindow() {
            try Task.checkCancellation()
            windowCount += 1
            totalSamples16k = window.endSample

            let sliceStart = window.overlapSamples > 0
                ? min(window.samples.count, nextStartInOverlap)
                : 0

            let sliceEnd: Int
            if window.isFinal || window.samples.count <= Self.defaultOverlapSamples {
                sliceEnd = window.samples.count
                nextStartInOverlap = 0
            } else {
                let trailOverlap = min(Self.defaultOverlapSamples, window.samples.count / 2)
                let overlapStart = window.samples.count - trailOverlap
                let (dipOffset, dipRMS) = Self.findQuietDip(in: window.samples[overlapStart..<window.samples.count])
                if dipRMS < 0.002 {
                    sliceEnd = overlapStart + dipOffset
                    nextStartInOverlap = dipOffset
                } else {
                    let gentleMargin = 1_600 // 100 ms gentle overlap across continuous speech dip
                    sliceEnd = min(window.samples.count, overlapStart + dipOffset + gentleMargin)
                    nextStartInOverlap = max(0, dipOffset - gentleMargin)
                }
            }

            guard sliceEnd - sliceStart >= 4_000 else { continue }
            let activeSamples: [Float]
            if sliceStart == 0 && sliceEnd == window.samples.count {
                activeSamples = window.samples
            } else {
                activeSamples = Array(window.samples[sliceStart..<sliceEnd])
            }
            let activeStartSec = Double(window.startSample + Int64(sliceStart)) / LiveAudioFeed.sampleRate

            // Segment into real speech regions (<= 28s each) so Whisper NEVER hallucinates over silence!
            let regions = SpeechActivityDetector.speechRegions(in: activeSamples, trackName: name)
            totalRegions += regions.count
            guard !regions.isEmpty else {
                let windowEndSec = Double(window.endSample) / LiveAudioFeed.sampleRate
                onTrackProgress(min(1.0, windowEndSec / trackDurationSec), detectedLanguage)
                continue
            }

            for region in regions {
                try Task.checkCancellation()
                let slice = Array(activeSamples[region.startSample..<region.endSample])
                guard slice.count >= 3_200 else { continue }

                // Decode each speech turn cleanly (`no_context = true` inside WhisperEngine)
                let segments = try await WhisperEngine.shared.decode(
                    model: model,
                    samples: slice,
                    prompt: initialPrompt
                )

                if let lang = segments.first?.language, !lang.isEmpty {
                    detectedLanguage = lang
                }

                for seg in segments {
                    let localStart = region.startSeconds + seg.startSec
                    let localEnd = region.startSeconds + max(seg.endSec, seg.startSec + 0.15)
                    let rms = SpeechActivityDetector.segmentRMS(
                        in: activeSamples,
                        startSec: localStart,
                        endSec: localEnd
                    )
                    let absStart = activeStartSec + localStart
                    let absEnd = activeStartSec + localEnd
                    rawScored.append(TranscriptQualityFilter.ScoredPassage(
                        passage: Passage(
                            source: name,
                            seconds: absStart,
                            endSeconds: absEnd,
                            text: seg.text,
                            isVolatile: false
                        ),
                        rms: rms
                    ))
                }

                let progressedSec = activeStartSec + region.endSeconds
                onTrackProgress(min(1.0, progressedSec / trackDurationSec), detectedLanguage)
            }
        }

        let filtered = TranscriptQualityFilter.filterSingleTrack(rawScored, trackName: name)
        let durationSec = Double(totalSamples16k) / LiveAudioFeed.sampleRate
        AppLog.whisper.info(
            "Transcribed track \(name, privacy: .public): duration=\(durationSec, format: .fixed(precision: 2), privacy: .public)s, windows=\(windowCount, privacy: .public), speechRegions=\(totalRegions, privacy: .public), passages=\(filtered.count, privacy: .public)"
        )
        return (filtered, detectedLanguage)
    }

    private func openReaderIfNonEmpty(url: URL) async throws -> Mono16kWindowReader? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard fileSize > 128 else { return nil }
        return try Mono16kWindowReader(
            url: url,
            windowSamples: Self.defaultWindowSamples,
            overlapSamples: Self.defaultOverlapSamples
        )
    }
}
