@preconcurrency import AVFoundation
import Accelerate
import Foundation
import Observation
import OSLog
import Synchronization

/// Low-latency CoreAudio HAL microphone capture + 16 kHz mono Float32 resampler for Ask Margin dictation.
///
/// Safety (@unchecked Sendable):
/// - `micEngine` is confined exclusively to `controlQueue`.
/// - `ringBuffer` consumer reads, `converter`, `converterRate`, `scratch`, and `drainTimer` are confined
///   exclusively to `drainQueue`.
/// - `samples16k` and `currentSampleRate` are guarded by `Mutex`.
private final class DictationCaptureSession: @unchecked Sendable {
    static let maxSeconds = 90
    static let maxSamples16k = Int(LiveAudioFeed.sampleRate) * maxSeconds

    private let controlQueue = DispatchQueue(label: "Margin.dictation.control", qos: .userInitiated)
    private let drainQueue = DispatchQueue(label: "Margin.dictation.drain", qos: .userInitiated)
    private let ringBuffer = AudioRingBuffer(capacityPowerOfTwo: 1 << 17) // ~2.7s @ 48 kHz
    private let currentSampleRate = Mutex<Double>(48_000)
    private let samples16k = Mutex<[Float]>([])
    private let stopped = Atomic<Bool>(false)
    private let onLevel: @Sendable (Float) -> Void
    private let onCaptureError: @Sendable (String) -> Void

    private var micEngine: MicrophoneEngine?
    private var drainTimer: DispatchSourceTimer?
    private var converter: AVAudioConverter?
    private var converterRate: Double = 0
    private var scratch = [Float](repeating: 0, count: 16_384)

    init(
        onLevel: @escaping @Sendable (Float) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) {
        self.onLevel = onLevel
        self.onCaptureError = onError
    }

    func start(preferredDeviceUID: String?) throws {
        let engine = MicrophoneEngine(
            preferredDeviceUID: preferredDeviceUID,
            ringBuffer: ringBuffer,
            controlQueue: controlQueue,
            onBeforeFormatSwap: { [weak self] in
                self?.drainQueue.sync { [weak self] in
                    self?.drainOnceOnDrainQueue()
                }
            },
            onSampleRateChanged: { [weak self] rate in
                guard let self, rate > 0 else { return }
                self.currentSampleRate.withLock { $0 = rate }
            },
            onDeviceChanged: { _ in },
            onError: { [weak self] msg in
                self?.onCaptureError(msg)
            }
        )
        self.micEngine = engine
        try engine.start()
        currentSampleRate.withLock { $0 = engine.currentSampleRate > 0 ? engine.currentSampleRate : 48_000 }

        let timer = DispatchSource.makeTimerSource(queue: drainQueue)
        timer.schedule(deadline: .now() + .milliseconds(45), repeating: .milliseconds(50), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in
            self?.drainOnceOnDrainQueue()
        }
        self.drainTimer = timer
        timer.resume()
    }

    func snapshotSamples() -> [Float] {
        samples16k.withLock { $0 }
    }

    func stopAndDrain() -> [Float] {
        guard !stopped.exchange(true, ordering: .acquiringAndReleasing) else {
            return samples16k.withLock { $0 }
        }
        micEngine?.stopSync()
        micEngine = nil
        drainQueue.sync {
            drainTimer?.cancel()
            drainTimer = nil
            drainOnceOnDrainQueue()
            converter = nil
        }
        return samples16k.withLock { $0 }
    }

    private func drainOnceOnDrainQueue() {
        dispatchPrecondition(condition: .onQueue(drainQueue))
        let count = scratch.withUnsafeMutableBufferPointer { buf -> Int in
            guard let base = buf.baseAddress else { return 0 }
            return ringBuffer.read(into: base, maxCount: buf.count)
        }
        guard count > 0 else { return }

        // Perceptual dB level for smooth waveform bars
        var rms: Float = 0
        scratch.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            vDSP_rmsqv(base, 1, &rms, vDSP_Length(count))
        }
        let dB = 20.0 * log10f(max(rms, 1e-6))
        let normalized = max(0, min(1, (dB + 52.0) / 44.0))
        onLevel(normalized)

        // Resample to 16 kHz mono Float32 for WhisperEngine
        let rate = currentSampleRate.withLock { $0 }
        let resampled = resampleTo16kOnDrainQueue(count: count, inputRate: rate)
        guard !resampled.isEmpty else { return }

        samples16k.withLock { buffer in
            let remaining = Self.maxSamples16k - buffer.count
            guard remaining > 0 else { return }
            if resampled.count <= remaining {
                buffer.append(contentsOf: resampled)
            } else {
                buffer.append(contentsOf: resampled.prefix(remaining))
            }
        }
    }

    private func resampleTo16kOnDrainQueue(count: Int, inputRate: Double) -> [Float] {
        dispatchPrecondition(condition: .onQueue(drainQueue))
        let targetRate = LiveAudioFeed.sampleRate // 16,000 Hz
        if abs(inputRate - targetRate) < 1.0 {
            return Array(scratch.prefix(count))
        }

        guard let inFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputRate, channels: 1, interleaved: false),
              let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: targetRate, channels: 1, interleaved: false)
        else { return [] }

        if converter == nil || abs(converterRate - inputRate) >= 1.0 {
            converter = AVAudioConverter(from: inFmt, to: outFmt)
            converterRate = inputRate
        }
        guard let converter else { return [] }

        let frameCount = AVAudioFrameCount(count)
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: frameCount) else { return [] }
        inBuf.frameLength = frameCount
        if let dst = inBuf.floatChannelData?[0] {
            scratch.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    memcpy(dst, base, count * MemoryLayout<Float>.size)
                }
            }
        }

        let estimatedOut = AVAudioFrameCount(ceil(Double(count) * (targetRate / inputRate))) + 32
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: estimatedOut) else { return [] }

        let gate = OneShotAudioGate()
        var convError: NSError?
        converter.convert(to: outBuf, error: &convError) { _, outStatus in
            if gate.takeOnce() {
                outStatus.pointee = .haveData
                return inBuf
            } else {
                outStatus.pointee = .noDataNow
                return nil
            }
        }

        let outFrames = Int(outBuf.frameLength)
        guard convError == nil, outFrames > 0, let outPtr = outBuf.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: outPtr, count: outFrames))
    }
}

/// Real-time local Whisper voice dictation controller for the Ask Margin prompt composer.
/// Reuses `WhisperEngine.shared`'s already-loaded Metal context for near-instant partial + final transcripts.
@Observable
@MainActor
final class ComposerDictationController {
    enum State: Equatable {
        case idle
        case listening
        case finalizing
    }

    var state: State = .idle
    var elapsedSeconds: TimeInterval = 0
    var level: Float = 0
    var levelHistory: [Float] = Array(repeating: 0.08, count: 16)
    var errorMessage: String? = nil
    var needsWhisperSetup = false

    var isListening: Bool { state == .listening }
    var isFinalizing: Bool { state == .finalizing }
    var isActive: Bool { state != .idle }

    var formattedElapsed: String {
        let total = max(0, Int(elapsedSeconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private var session: DictationCaptureSession?
    private var modelURL: URL?
    private var originalText = ""
    private var baseText = ""
    private var hasEmittedLiveTranscript = false
    private var startedAt: Date?
    private var onTextUpdate: ((String) -> Void)?
    private var liveTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var finalizeTask: Task<Void, Never>?

    func toggle(currentText: String, onTextUpdate: @escaping (String) -> Void) {
        switch state {
        case .idle:
            start(currentText: currentText, onTextUpdate: onTextUpdate)
        case .listening:
            finish()
        case .finalizing:
            break
        }
    }

    func start(currentText: String, onTextUpdate: @escaping (String) -> Void) {
        guard state == .idle else { return }
        errorMessage = nil
        needsWhisperSetup = false

        let resolvedModel: URL
        do {
            resolvedModel = try Engines.whisperURL(Engines.whisper)
        } catch {
            needsWhisperSetup = true
            errorMessage = "Download a local Whisper model in Settings to use voice dictation."
            return
        }

        self.modelURL = resolvedModel
        self.originalText = currentText
        self.baseText = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.onTextUpdate = onTextUpdate

        Task {
            let authorized = await requestMicPermission()
            guard authorized else {
                self.errorMessage = "Microphone access is needed for dictation. Enable Margin in System Settings → Privacy & Security → Microphone."
                return
            }
            self.beginCapture(modelURL: resolvedModel)
        }
    }

    func finish() {
        guard state == .listening else { return }
        liveTask?.cancel()
        liveTask = nil
        timerTask?.cancel()
        timerTask = nil

        let activeSession = session
        session = nil

        // If live Whisper already streamed the transcript into the composer, finish instantly
        // without re-triggering a second transcription pass.
        if hasEmittedLiveTranscript {
            if let activeSession {
                Task.detached(priority: .utility) {
                    _ = activeSession.stopAndDrain()
                }
            }
            resetToIdle()
            return
        }

        // Only run a quick final pass when the user stopped before the first live tick completed.
        state = .finalizing
        let targetModel = modelURL
        let prefixBase = baseText
        let updateHandler = onTextUpdate

        finalizeTask = Task {
            let allSamples: [Float] = await Task.detached(priority: .userInitiated) {
                activeSession?.stopAndDrain() ?? []
            }.value

            guard !Task.isCancelled else { return }

            if let targetModel, !allSamples.isEmpty {
                do {
                    let finalTranscript = try await Self.decodeCompleteUtterance(
                        samples: allSamples,
                        modelURL: targetModel
                    )
                    if !Task.isCancelled, !finalTranscript.isEmpty {
                        updateHandler?(Self.combine(base: prefixBase, dictated: finalTranscript))
                    }
                } catch is CancellationError {
                    // Cancelled cleanly
                } catch {
                    AppLog.whisper.error("Composer dictation decode failed: \(error.localizedDescription, privacy: .public)")
                    self.errorMessage = error.localizedDescription
                }
            }

            if !Task.isCancelled {
                self.resetToIdle()
            }
        }
    }

    func cancel(restoreOriginal: Bool = true) {
        liveTask?.cancel()
        liveTask = nil
        timerTask?.cancel()
        timerTask = nil
        finalizeTask?.cancel()
        finalizeTask = nil

        let activeSession = session
        session = nil
        if let activeSession {
            Task.detached(priority: .utility) {
                _ = activeSession.stopAndDrain()
            }
        }

        if restoreOriginal, let update = onTextUpdate {
            update(originalText)
        }
        resetToIdle()
    }

    // MARK: - Private

    private func beginCapture(modelURL: URL) {
        let preferredUID = UserDefaults.standard.string(forKey: "preferredMicUID")
        let capture = DictationCaptureSession(
            onLevel: { [weak self] lvl in
                Task { @MainActor [weak self] in
                    guard let self, self.state == .listening else { return }
                    self.level = lvl
                    self.levelHistory.removeFirst()
                    self.levelHistory.append(max(0.08, lvl))
                }
            },
            onError: { [weak self] msg in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.errorMessage = msg
                }
            }
        )

        do {
            try capture.start(preferredDeviceUID: preferredUID)
        } catch {
            errorMessage = "Could not start microphone: \(error.localizedDescription)"
            return
        }

        session = capture
        hasEmittedLiveTranscript = false
        startedAt = Date()
        elapsedSeconds = 0
        level = 0
        levelHistory = Array(repeating: 0.08, count: 16)
        state = .listening

        // Elapsed timer (~5 Hz)
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.state == .listening, let started = self.startedAt else { break }
                self.elapsedSeconds = Date().timeIntervalSince(started)
                if self.elapsedSeconds >= Double(DictationCaptureSession.maxSeconds) {
                    self.finish()
                    break
                }
            }
        }

        // Streaming partial Whisper preview loop (~0.9s cadence, VAD-trimmed to avoid silence loops)
        let prefixBase = baseText
        liveTask = Task { [weak self] in
            // Ensure Metal Whisper context is warm (instant no-op if already loaded)
            try? await WhisperEngine.shared.warmUp(model: modelURL)

            var lastDecodedSampleCount = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled, let self, self.state == .listening, let active = self.session else { break }

                let samples = active.snapshotSamples()
                let minNewSamples = Int(LiveAudioFeed.sampleRate * 0.40)
                guard samples.count >= Int(LiveAudioFeed.sampleRate * 0.45),
                      samples.count >= lastDecodedSampleCount + minNewSamples
                else { continue }

                // Trim leading/trailing silence using VAD regions to prevent Whisper repetition loops
                let maxWindow = Int(LiveAudioFeed.sampleRate * 28.0)
                let window: [Float] = samples.count > maxWindow ? Array(samples.suffix(maxWindow)) : samples
                let regions = SpeechActivityDetector.speechRegions(in: window, trackName: "Microphone")
                guard let first = regions.first, let last = regions.last else { continue }
                let lo = max(0, min(window.count, first.startSample))
                let hi = max(lo, min(window.count, last.endSample))
                guard hi - lo >= Int(LiveAudioFeed.sampleRate * 0.25) else { continue }

                lastDecodedSampleCount = samples.count
                let speechSlice = Array(window[lo..<hi])

                do {
                    let raw = try await WhisperEngine.shared.decode(model: modelURL, samples: speechSlice)
                    guard !Task.isCancelled, self.state == .listening else { break }
                    let cleaned = Self.cleanSegments(raw, samples: speechSlice)
                    if !cleaned.isEmpty {
                        self.hasEmittedLiveTranscript = true
                        self.onTextUpdate?(Self.combine(base: prefixBase, dictated: cleaned))
                    }
                } catch is CancellationError {
                    break
                } catch {
                    AppLog.whisper.debug("Live dictation preview skipped: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    private func resetToIdle() {
        state = .idle
        hasEmittedLiveTranscript = false
        level = 0
        elapsedSeconds = 0
        levelHistory = Array(repeating: 0.08, count: 16)
        startedAt = nil
        onTextUpdate = nil
    }

    private func requestMicPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private static func decodeCompleteUtterance(samples: [Float], modelURL: URL) async throws -> String {
        guard samples.count >= Int(LiveAudioFeed.sampleRate * 0.2) else { return "" }

        let regions = SpeechActivityDetector.speechRegions(in: samples, trackName: "Microphone")
        if regions.isEmpty {
            // Fallback for very short crisp phrases that had speech energy
            guard SpeechActivityDetector.hasActiveSpeech(in: samples, trackName: "Microphone") else {
                return ""
            }
            let maxWindow = Int(LiveAudioFeed.sampleRate * 28.0)
            let slice = samples.count > maxWindow ? Array(samples.suffix(maxWindow)) : samples
            let raw = try await WhisperEngine.shared.decode(model: modelURL, samples: slice)
            return cleanSegments(raw, samples: slice)
        }

        var parts = [String]()
        for region in regions {
            try Task.checkCancellation()
            let lo = max(0, min(samples.count, region.startSample))
            let hi = max(lo, min(samples.count, region.endSample))
            guard hi - lo >= Int(LiveAudioFeed.sampleRate * 0.15) else { continue }
            let slice = Array(samples[lo..<hi])
            let raw = try await WhisperEngine.shared.decode(model: modelURL, samples: slice)
            let cleaned = cleanSegments(raw, samples: slice)
            if !cleaned.isEmpty {
                parts.append(cleaned)
            }
        }
        return parts.joined(separator: " ")
    }

    static func cleanSegments(_ raw: [WhisperEngine.RawSegment], samples: [Float]) -> String {
        let scored: [TranscriptQualityFilter.ScoredPassage] = raw.compactMap { seg -> TranscriptQualityFilter.ScoredPassage? in
            let stripped = stripNonSpeechMarkers(seg.text)
            guard !stripped.isEmpty else { return nil }
            let rms = SpeechActivityDetector.segmentRMS(in: samples, startSec: seg.startSec, endSec: seg.endSec)
            let passage = Passage(
                source: "Microphone",
                seconds: seg.startSec,
                endSeconds: seg.endSec,
                text: stripped,
                isVolatile: false
            )
            return TranscriptQualityFilter.ScoredPassage(passage: passage, rms: rms)
        }

        let filtered = TranscriptQualityFilter.filterSingleTrack(scored, trackName: "Microphone")
        return filtered
            .map { $0.passage.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func stripNonSpeechMarkers(_ text: String) -> String {
        // Remove common Whisper non-speech tags like [BLANK_AUDIO], (music), [inaudible]
        let withoutBrackets = text.replacingOccurrences(
            of: #"(\[[^\]]*\]|\([^)]*\))"#,
            with: " ",
            options: .regularExpression
        )
        return withoutBrackets
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func combine(base: String, dictated: String) -> String {
        let cleanBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDictated = dictated.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanBase.isEmpty { return cleanDictated }
        if cleanDictated.isEmpty { return cleanBase }
        return "\(cleanBase) \(cleanDictated)"
    }
}
