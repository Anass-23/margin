import Dispatch
import Foundation
import OSLog
import Synchronization

typealias WhisperContextPool = WhisperEngine

private final class ShutdownFlag: Sendable {
    let value = Atomic<Bool>(false)
}

/// Per-decode cancellation flag polled by `whisper.cpp`'s `ggml_abort_callback` between compute nodes.
private final class AbortFlag: Sendable {
    let cancelled = Atomic<Bool>(false)
    let engineShuttingDown: ShutdownFlag

    init(engineShuttingDown: ShutdownFlag) {
        self.engineShuttingDown = engineShuttingDown
    }

    var shouldAbort: Bool {
        cancelled.load(ordering: .relaxed) || engineShuttingDown.value.load(ordering: .relaxed)
    }
}

/// Shared Metal `whisper.cpp` inference engine confined to a dedicated serial `DispatchQueue`.
///
/// Runs all blocking C `whisper_init_from_file_with_params`, `whisper_full`, and `whisper_free` work
/// completely off Swift's cooperative thread pool, enables `flash_attn`, aborts mid-decode in `< 5 ms`
/// on task cancellation, and evicts GPU memory on macOS memory pressure or constrained-RAM Macs.
// Safety proof: all mutable state (`context`, `loadedModelPath`) is mutated and read exclusively on
// the serial `queue` (`dispatchPrecondition(.onQueue(queue))`) and in `deinit` after `self` is unique.
final class WhisperEngine: @unchecked Sendable {
    static let shared = WhisperEngine()

    static let constrainedMemoryLimitBytes: UInt64 = 20 * 1_073_741_824

    struct RawSegment: Sendable, Equatable {
        let text: String
        let startSec: Double
        let endSec: Double
        let language: String?

        init(text: String, startSec: Double, endSec: Double, language: String? = nil) {
            self.text = text
            self.startSec = startSec
            self.endSec = endSec
            self.language = language
        }
    }

    private static let loadBackends: Void = {
        let candidates = [
            Bundle.main.privateFrameworksPath,
            "/opt/homebrew/opt/ggml/libexec",
            "/opt/homebrew/opt/whisper-cpp/libexec",
            "/usr/local/opt/ggml/libexec",
        ].compactMap { $0 }

        for path in candidates where FileManager.default.fileExists(atPath: path) {
            ggml_backend_load_all_from_path(path)
            if ggml_backend_reg_count() > 0 { break }
        }
        if ggml_backend_reg_count() == 0 {
            ggml_backend_load_all()
        }
    }()

    private let queue = DispatchQueue(label: "Margin.whisper.inference", qos: .userInitiated)
    private let memoryPressureSource: DispatchSourceMemoryPressure
    private let shuttingDown = ShutdownFlag()
    private var loadedModelPath: String?
    private var context: OpaquePointer?

    init() {
        let pressureSource = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: queue
        )
        self.memoryPressureSource = pressureSource
        pressureSource.setEventHandler { [weak self] in
            guard let self else { return }
            if self.evictOnQueue() {
                AppLog.whisper.notice("Evicted Whisper Metal context due to system memory pressure")
            }
        }
        pressureSource.activate()
    }

    deinit {
        memoryPressureSource.cancel()
        if let context {
            whisper_free(context)
        }
    }

    func warmUp(model: URL) async throws {
        try Task.checkCancellation()
        guard !shuttingDown.value.load(ordering: .relaxed) else { throw CancellationError() }
        let abortFlag = AbortFlag(engineShuttingDown: shuttingDown)
        try await withTaskCancellationHandler {
            if Task.isCancelled {
                abortFlag.cancelled.store(true, ordering: .relaxed)
            }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                queue.async { [self] in
                    if abortFlag.shouldAbort {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    do {
                        _ = try self.ensureContextOnQueue(for: model)
                        if abortFlag.shouldAbort {
                            continuation.resume(throwing: CancellationError())
                        } else {
                            continuation.resume()
                        }
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            abortFlag.cancelled.store(true, ordering: .relaxed)
        }
    }

    func evict() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if self.evictOnQueue() {
                    AppLog.whisper.info("Evicted cached Whisper Metal context")
                }
                continuation.resume()
            }
        }
    }

    /// Synchronously aborts any active decode and frees the cached `whisper_context` before process `exit()`.
    /// Prevents `libggml-metal`'s static C++ destructor (`ggml_metal_rsets_free`) from asserting on leaked
    /// Metal residency sets during `⌘Q` termination.
    func shutdownSync() {
        shuttingDown.value.store(true, ordering: .relaxed)
        memoryPressureSource.cancel()
        queue.sync {
            if self.evictOnQueue() {
                AppLog.whisper.info("Released Whisper Metal context for clean app termination")
            }
        }
    }

    /// Releases the cached Whisper Metal context on 8 GB / 16 GB / 18 GB Macs (`<= 20 GB` unified memory)
    /// so Ollama can load downstream synthesis models without unified-memory swap pressure.
    func evictIfConstrainedMemory(maxPhysicalMemoryBytes: UInt64 = WhisperEngine.constrainedMemoryLimitBytes) async {
        let physicalBytes = ProcessInfo.processInfo.physicalMemory
        guard physicalBytes <= maxPhysicalMemoryBytes else { return }
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if self.evictOnQueue() {
                    let physicalGB = physicalBytes / 1_073_741_824
                    AppLog.whisper.notice(
                        "Evicted Whisper Metal context on constrained-memory Mac (\(physicalGB, privacy: .public) GB) before synthesis"
                    )
                }
                continuation.resume()
            }
        }
    }

    func decode(
        model: URL,
        samples: [Float],
        prompt: String = ""
    ) async throws -> [RawSegment] {
        try Task.checkCancellation()
        guard !shuttingDown.value.load(ordering: .relaxed) else { throw CancellationError() }
        guard !samples.isEmpty else { return [] }

        let abortFlag = AbortFlag(engineShuttingDown: shuttingDown)
        return try await withTaskCancellationHandler {
            if Task.isCancelled {
                abortFlag.cancelled.store(true, ordering: .relaxed)
            }
            return try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    let result = Result {
                        try self.decodeOnQueue(
                            model: model,
                            samples: samples,
                            prompt: prompt,
                            abortFlag: abortFlag
                        )
                    }
                    continuation.resume(with: result)
                }
            }
        } onCancel: {
            abortFlag.cancelled.store(true, ordering: .relaxed)
        }
    }

    // MARK: - Queue-Confined Inference

    @discardableResult
    private func evictOnQueue() -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let existing = context else { return false }
        whisper_free(existing)
        context = nil
        loadedModelPath = nil
        return true
    }

    private func ensureContextOnQueue(for model: URL) throws -> OpaquePointer {
        dispatchPrecondition(condition: .onQueue(queue))
        if let existing = context, loadedModelPath == model.path {
            return existing
        }
        guard FileManager.default.fileExists(atPath: model.path) else {
            throw WhisperError.modelMissing(model.lastPathComponent)
        }

        _ = evictOnQueue()
        _ = Self.loadBackends

        var cparams = whisper_context_default_params()
        cparams.use_gpu = true
        cparams.flash_attn = true

        let clock = ContinuousClock()
        let started = clock.now
        guard let created = whisper_init_from_file_with_params(model.path, cparams) else {
            AppLog.whisper.error("Failed to load Whisper model \(model.lastPathComponent, privacy: .public)")
            throw WhisperError.modelLoadFailed(model.lastPathComponent)
        }
        let elapsedMs = Self.milliseconds(from: started, to: clock.now)
        self.context = created
        self.loadedModelPath = model.path
        AppLog.whisper.info(
            "Loaded Whisper Metal context (\(model.lastPathComponent, privacy: .public), flash_attn=true) in \(elapsedMs, format: .fixed(precision: 1), privacy: .public) ms"
        )
        return created
    }

    private func decodeOnQueue(
        model: URL,
        samples: [Float],
        prompt: String,
        abortFlag: AbortFlag
    ) throws -> [RawSegment] {
        dispatchPrecondition(condition: .onQueue(queue))
        if abortFlag.shouldAbort {
            throw CancellationError()
        }

        let ctx = try ensureContextOnQueue(for: model)
        if abortFlag.shouldAbort {
            throw CancellationError()
        }

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = Int32(min(8, max(2, ProcessInfo.processInfo.activeProcessorCount)))
        // CRITICAL: Always `true` on a shared context! Clears stale `ctx->state->prompt_past` from
        // prior live/other-track decodes and prevents whisper-large-v3-turbo repetition loops while
        // still honoring an explicit `initial_prompt` when provided.
        params.no_context = true
        params.greedy.best_of = 1
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.suppress_blank = true
        params.suppress_nst = true
        params.no_speech_thold = 0.65
        params.abort_callback = { userData in
            guard let userData else { return false }
            return Unmanaged<AbortFlag>.fromOpaque(userData)
                .takeUnretainedValue()
                .shouldAbort
        }
        params.abort_callback_user_data = Unmanaged.passUnretained(abortFlag).toOpaque()

        let clock = ContinuousClock()
        let started = clock.now
        let status: Int32 = withExtendedLifetime(abortFlag) {
            samples.withUnsafeBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return -1 }
                return "auto".withCString { langPtr in
                    params.language = langPtr
                    if prompt.isEmpty {
                        params.initial_prompt = nil
                        return whisper_full(ctx, params, ptr, Int32(buf.count))
                    } else {
                        return prompt.withCString { promptPtr in
                            params.initial_prompt = promptPtr
                            return whisper_full(ctx, params, ptr, Int32(buf.count))
                        }
                    }
                }
            }
        }
        let elapsedMs = Self.milliseconds(from: started, to: clock.now)

        if abortFlag.shouldAbort {
            AppLog.whisper.info(
                "Cancelled Whisper decode after \(elapsedMs, format: .fixed(precision: 1), privacy: .public) ms"
            )
            throw CancellationError()
        }

        guard status == 0 else {
            AppLog.whisper.error(
                "Whisper decode failed with status \(status, privacy: .public) after \(elapsedMs, format: .fixed(precision: 1), privacy: .public) ms"
            )
            throw WhisperError.decodeFailed(status: status)
        }

        let langID = whisper_full_lang_id(ctx)
        let detectedLang: String? = (langID >= 0) ? whisper_lang_str(langID).map { String(cString: $0) } : nil

        let maxAudioSec = Double(samples.count) / LiveAudioFeed.sampleRate
        var segments = [RawSegment]()
        let count = whisper_full_n_segments(ctx)
        segments.reserveCapacity(Int(max(0, count)))
        for i in 0..<count {
            guard let raw = whisper_full_get_segment_text(ctx, i) else { continue }
            let text = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty,
                  text != "[BLANK_AUDIO]",
                  text != "(silence)",
                  text != "[Silence]",
                  text != "[MUSIC]",
                  text != "(music)" else { continue }
            let t0 = max(0, min(maxAudioSec, Double(whisper_full_get_segment_t0(ctx, i)) / 100.0))
            let t1 = max(t0, min(maxAudioSec, Double(whisper_full_get_segment_t1(ctx, i)) / 100.0))
            segments.append(RawSegment(text: text, startSec: t0, endSec: t1, language: detectedLang))
        }

        AppLog.whisper.debug(
            "Decoded \(maxAudioSec, format: .fixed(precision: 2), privacy: .public)s audio into \(segments.count, privacy: .public) segment(s) in \(elapsedMs, format: .fixed(precision: 1), privacy: .public) ms"
        )
        return segments
    }

    private static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: end)
        return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) * 1e-15
    }
}
