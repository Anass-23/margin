import AppKit
import AVFoundation
import Accelerate
import CoreAudio
import Foundation
import OSLog
import Synchronization

enum CaptureError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

/// Live health state of the microphone input stream.
enum MicHealth: Equatable, Sendable {
    case healthy
    case muted
    case permissionDenied
    case silentHardware(String)
    case rebuilding
    case suspendedForSleep
}

/// Real-time dual-track metering & health snapshot emitted by `Recorder` to the UI (~16 Hz).
struct AudioTelemetry: Equatable, Sendable {
    var micLevel: Float = 0         // 0...1 normalized dB meter
    var callLevel: Float = 0        // 0...1 normalized dB meter
    var micReceiving: Bool = false
    var callReceiving: Bool = false
    var capturesCallTrack: Bool = false
    var tapHealth: TapHealth = .inactive
    var activeMicName: String = ""
    var micHealth: MicHealth = .healthy
    var isSuspendedForSleep: Bool = false
    var lowDiskWarning: String? = nil
    var droppedFrames: Int = 0
}

/// Deterministic state machine tracking microphone health across startup grace, exact `0.0f` digital
/// silence, ADC thermal noise floor (`~1e-5`), stalled HAL callbacks, mute, TCC denial, and sleep.
struct MicHealthMonitor: Sendable {
    static let startupGraceSeconds: Double = 0.5
    static let stalledCallbackThresholdSeconds: Double = 1.5
    static let exactZeroSilenceThresholdSeconds: Double = 3.0

    private(set) var startUptime: Double = 0
    private(set) var graceUntilUptime: Double = 0
    private(set) var lastBufferUptime: Double = 0
    private(set) var consecutiveZeroSinceUptime: Double? = nil
    var isSuspendedForSleep: Bool = false
    var isRebuilding: Bool = false

    mutating func start(at uptime: Double) {
        startUptime = uptime
        graceUntilUptime = uptime + Self.startupGraceSeconds
        lastBufferUptime = 0
        consecutiveZeroSinceUptime = nil
        isSuspendedForSleep = false
        isRebuilding = false
    }

    mutating func resetGraceAfterRouteOrWake(at uptime: Double) {
        startUptime = uptime
        graceUntilUptime = uptime + Self.startupGraceSeconds
        lastBufferUptime = 0
        consecutiveZeroSinceUptime = nil
    }

    mutating func noteSamples(peak: Float, frameCount: Int, sampleRate: Double, at chunkEndUptime: Double) {
        if chunkEndUptime > lastBufferUptime {
            lastBufferUptime = chunkEndUptime
        }
        if peak == 0.0 {
            if consecutiveZeroSinceUptime == nil {
                let chunkDuration = sampleRate > 0 ? (Double(frameCount) / sampleRate) : 0
                consecutiveZeroSinceUptime = max(startUptime, chunkEndUptime - chunkDuration)
            }
        } else {
            consecutiveZeroSinceUptime = nil
        }
    }

    func evaluate(
        now: Double,
        deviceName: String,
        isPermissionDenied: Bool,
        isInputMuted: Bool
    ) -> MicHealth {
        if isSuspendedForSleep {
            return .suspendedForSleep
        }
        if isPermissionDenied {
            return .permissionDenied
        }
        if isRebuilding {
            return .rebuilding
        }
        if isInputMuted {
            return .muted
        }
        guard now >= graceUntilUptime else {
            return .healthy
        }

        let resolvedName = deviceName.isEmpty ? "Microphone" : deviceName
        let lastActivity = lastBufferUptime > 0 ? lastBufferUptime : startUptime
        if (now - lastActivity) >= Self.stalledCallbackThresholdSeconds {
            return .silentHardware(resolvedName)
        }
        if let zeroSince = consecutiveZeroSinceUptime,
           (now - zeroSince) >= Self.exactZeroSilenceThresholdSeconds {
            return .silentHardware(resolvedName)
        }
        return .healthy
    }
}

/// Lightweight off-RT-thread guard that detects silent Bluetooth HFP / HAL sample-rate shifts
/// (for example, macOS delivering 16,000 frames/sec while `kAudioDevicePropertyNominalSampleRate`
/// still reports 44,100 Hz) so captured audio never speeds up or stutters.
struct SampleRateSanityGuard: Sendable {
    static let standardRates: [Double] = [8_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000, 88_200, 96_000]
    static let windowDurationSeconds: Double = 0.75
    static let maxAllowedRelativeDrift: Double = 0.15
    static let requiredConsecutiveMismatches: Int = 2

    private var windowStartUptime: Double = 0
    private var lastUptime: Double = 0
    private var windowFrames: Int = 0
    private var consecutiveMismatches: Int = 0
    private var lastCandidateRate: Double = 0

    mutating func reset() {
        windowStartUptime = 0
        lastUptime = 0
        windowFrames = 0
        consecutiveMismatches = 0
        lastCandidateRate = 0
    }

    /// Observes a drained batch of `frameCount` frames ending at `uptime` when the nominal rate is `nominalRate`.
    /// Returns a corrected standard sample rate only after two consecutive consistent windows diverge >15%.
    mutating func observe(frameCount: Int, uptime: Double, nominalRate: Double) -> Double? {
        guard frameCount > 0, uptime > 0, nominalRate >= 4_000 else { return nil }

        // If callbacks paused (e.g., sleep or route rebuild), start a fresh measurement window.
        if windowStartUptime == 0 || uptime <= lastUptime || (uptime - lastUptime) > 0.35 {
            windowStartUptime = uptime
            lastUptime = uptime
            windowFrames = 0
            consecutiveMismatches = 0
            lastCandidateRate = 0
            return nil
        }

        windowFrames += frameCount
        lastUptime = uptime

        let elapsed = uptime - windowStartUptime
        guard elapsed >= Self.windowDurationSeconds else { return nil }

        let measuredFPS = Double(windowFrames) / elapsed
        windowStartUptime = uptime
        windowFrames = 0

        let relDiff = abs(measuredFPS - nominalRate) / nominalRate
        guard relDiff > Self.maxAllowedRelativeDrift else {
            consecutiveMismatches = 0
            lastCandidateRate = 0
            return nil
        }

        guard let snapped = Self.nearestStandardRate(to: measuredFPS),
              abs(snapped - nominalRate) >= 1.0 else {
            consecutiveMismatches = 0
            lastCandidateRate = 0
            return nil
        }

        if abs(snapped - lastCandidateRate) < 1.0 {
            consecutiveMismatches += 1
        } else {
            lastCandidateRate = snapped
            consecutiveMismatches = 1
        }

        if consecutiveMismatches >= Self.requiredConsecutiveMismatches {
            consecutiveMismatches = 0
            lastCandidateRate = 0
            return snapped
        }
        return nil
    }

    static func nearestStandardRate(to measured: Double) -> Double? {
        var bestRate: Double?
        var bestRel = Double.greatestFiniteMagnitude
        for rate in standardRates {
            let rel = abs(measured - rate) / rate
            if rel < bestRel {
                bestRel = rel
                bestRate = rate
            }
        }
        guard let bestRate, bestRel <= 0.08 else { return nil }
        return bestRate
    }
}

/// High-performance, crash-safe, sleep-resilient dual-track macOS meeting recorder.
///
/// Safety (@unchecked Sendable): Engine & sleep/wake lifecycle (`micEngine`, `tapEngine`, `wakeResumeWorkItem`)
/// is confined to `controlQueue`; all writer, ring-drain, disk-check, and telemetry fields are confined
/// exclusively to `writerQueue` (`dispatchPrecondition`); observer tokens and `onTelemetry` use `Mutex`.
final class Recorder: @unchecked Sendable {
    private struct ObserverTokens: @unchecked Sendable {
        var workspaceTokens: [any NSObjectProtocol] = []
        var defaultCenterTokens: [any NSObjectProtocol] = []
    }

    private let directory: URL
    private let controlQueue = DispatchQueue(label: "Margin.audio.control", qos: .userInitiated)
    private let controlQueueKey = DispatchSpecificKey<UInt8>()
    private let writerQueue = DispatchQueue(label: "Margin.audio.writer", qos: .userInitiated)

    let liveFeed = LiveAudioFeed()

    private let micRing = AudioRingBuffer()
    private let callRing = AudioRingBuffer()
    private let micWriter: AudioTrackWriter
    private let callWriter: AudioTrackWriter

    // Control-queue state
    private var micEngine: MicrophoneEngine?
    private var tapEngine: ProcessTapEngine?
    private var isSessionActiveOnControlQueue = false
    private var isSleepSuspendedOnControlQueue = false
    private var isManuallyPausedOnControlQueue = false
    private var sleepSuspendUptime: Double = 0
    private var manualPauseStartUptime: Double = 0
    private var wakeResumeWorkItem: DispatchWorkItem?

    // Writer-queue state (accessed exclusively on `writerQueue`)
    private var drainTimer: DispatchSourceTimer?
    private var capturesCallTrack = false
    private var accepting = false
    private var recordingStartUptime: Double = 0
    private var micSampleRate: Double = 48000
    private var callSampleRate: Double = 48000
    private var callRateGuard = SampleRateSanityGuard()
    private var drainScratch = [Float](repeating: 0, count: 8192)
    private var lastMicRMS: Float = 0
    private var lastCallRMS: Float = 0
    private var lastMicBufferUptime: Double = 0
    private var lastCallBufferUptime: Double = 0
    private var currentTapHealth: TapHealth = .inactive
    private var currentMicName: String = ""
    private var currentLowDiskWarning: String? = nil
    private var micHealthMonitor = MicHealthMonitor()
    private var lastLoggedMicDrops: Int = 0
    private var lastLoggedCallDrops: Int = 0
    private var lastTelemetryEmitUptime: Double = 0
    private var lastMuteAuthCheckUptime: Double = 0
    private var cachedPermissionDenied = false
    private var cachedInputMuted = false
    private var lastLoggedMicHealth: MicHealth = .healthy

    /// Concrete struct wrapper around the telemetry callback so `Synchronization.Mutex` never
    /// stores a raw function type directly as its generic `Value` (working around a Swift 6
    /// compiler bug where `withLock`'s `inout` write-back wraps a generic-level closure in a new
    /// pair of reabstraction thunks on every read, overflowing the 512 KB GCD stack after ~1,650 ticks).
    private struct TelemetryHandlerBox: Sendable {
        var handler: (@Sendable (AudioTelemetry) -> Void)?
    }

    private let observers = Mutex(ObserverTokens())
    private let _onTelemetry = Mutex(TelemetryHandlerBox(handler: nil))

    var onTelemetry: (@Sendable (AudioTelemetry) -> Void)? {
        get { _onTelemetry.withLock { $0.handler } }
        set { _onTelemetry.withLock { $0.handler = newValue } }
    }
    let onError: @Sendable (String) -> Void

    init(directory: URL, onError: @escaping @Sendable (String) -> Void) throws {
        self.directory = directory
        self.controlQueue.setSpecific(key: controlQueueKey, value: 1)
        self.micWriter = AudioTrackWriter(
            trackName: "Microphone",
            url: directory.appendingPathComponent("Microphone.caf"),
            liveFeed: liveFeed
        )
        self.callWriter = AudioTrackWriter(
            trackName: "Call",
            url: directory.appendingPathComponent("Call.caf"),
            liveFeed: liveFeed
        )
        self.onError = onError

        let lowDiskHandler: @Sendable (String?) -> Void = { [weak self] warning in
            self?.writerQueue.async { [weak self] in
                guard let self, self.currentLowDiskWarning != warning else { return }
                self.currentLowDiskWarning = warning
                if let warning {
                    AppLog.audio.warning("\(warning, privacy: .public)")
                }
                self.emitTelemetry(force: true)
            }
        }
        self.micWriter.onLowDiskWarning = lowDiskHandler
        self.callWriter.onLowDiskWarning = lowDiskHandler
    }

    deinit {
        removeSystemObservers()
    }

    @discardableResult
    static func recoverInterruptedRecordings(in meetingsLibrary: URL) -> [URL] {
        AudioTrackWriter.recoverInterruptedRecordings(in: meetingsLibrary)
    }

    // MARK: - Async Start, Pause & Resume APIs (off MainActor)

    @discardableResult
    func startMicrophone(_ deviceUID: String?, append: Bool = false) async throws -> Double {
        try await startCapture(micUID: deviceUID, tapTarget: nil, append: append)
    }

    @discardableResult
    func startSystemAudio(microphone deviceUID: String?, append: Bool = false) async throws -> Double {
        try await startCapture(micUID: deviceUID, tapTarget: .globalSystem, append: append)
    }

    @discardableResult
    func startAppAudio(pid: pid_t, bundleID: String, microphone deviceUID: String?, append: Bool = false) async throws -> Double {
        try await startCapture(micUID: deviceUID, tapTarget: .specificApp(pid: pid, bundleID: bundleID), append: append)
    }

    /// Manually pauses capture (e.g. for a coffee break): stops HAL IOProcs, drains buffers,
    /// and `fsync`s the open CAF files so zero CPU/mic/disk is used while paused.
    func pause() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                self.pauseSync()
                continuation.resume()
            }
        }
    }

    /// Resumes a manually paused session cleanly into the same open CAF files without inserting
    /// dead silence for the break duration.
    func resume() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                self.resumeSync()
                continuation.resume()
            }
        }
    }

    private func startCapture(micUID: String?, tapTarget: TapTarget?, append: Bool) async throws -> Double {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Double, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let existingDuration = try self.startSync(micUID: micUID, tapTarget: tapTarget, append: append)
                    continuation.resume(returning: existingDuration)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func startSync(micUID: String?, tapTarget: TapTarget?, append: Bool) throws -> Double {
        let startUptime = CoreAudioHAL.monotonicUptime()
        let hasCallTrack = (tapTarget != nil)

        // If continuing an interrupted recording, repair any unfinalized CAF header first
        if append, FileManager.default.fileExists(atPath: RecordingJournal.url(in: directory).path) {
            _ = AudioTrackWriter.recoverUnfinalizedRecording(in: directory)
        }

        let existingMicFrames = append ? AudioTrackWriter.existingFrameCount(at: micWriter.url) : 0
        let existingCallFrames = (append && hasCallTrack) ? AudioTrackWriter.existingFrameCount(at: callWriter.url) : 0
        let baseFrames = append ? max(existingMicFrames, existingCallFrames) : 0
        let existingDuration = Double(baseFrames) / AudioTrackWriter.diskSampleRate
        let effectiveStartUptime = max(0.001, startUptime - existingDuration)

        // 1. Write crash-recovery SessionJournal.json before opening CAF tracks
        try RecordingJournal(state: "recording", startedAt: Date()).write(to: directory)

        // 2. Open CAF tracks synchronously on writerQueue so both share exact t = 0 (or exact resume frame)
        do {
            try writerQueue.sync {
                self.recordingStartUptime = effectiveStartUptime
                self.capturesCallTrack = hasCallTrack
                self.accepting = true
                self.lastMicRMS = 0
                self.lastCallRMS = 0
                self.lastMicBufferUptime = 0
                self.lastCallBufferUptime = 0
                self.currentTapHealth = hasCallTrack ? .waitingForAudio : .inactive
                self.currentLowDiskWarning = nil
                self.lastLoggedMicDrops = 0
                self.lastLoggedCallDrops = 0
                self.lastTelemetryEmitUptime = 0
                self.lastMuteAuthCheckUptime = 0
                self.lastLoggedMicHealth = .healthy
                self.callRateGuard.reset()
                self.micHealthMonitor.start(at: startUptime)
                self.refreshMuteAndPermissionState(now: startUptime, force: true)

                if append && baseFrames > 0 {
                    try self.micWriter.openForAppend(recordingStartUptime: effectiveStartUptime, alignToFrames: baseFrames)
                    if hasCallTrack {
                        try self.callWriter.openForAppend(recordingStartUptime: effectiveStartUptime, alignToFrames: baseFrames)
                    }
                } else {
                    try self.micWriter.open(recordingStartUptime: startUptime)
                    if hasCallTrack {
                        try self.callWriter.open(recordingStartUptime: startUptime)
                    }
                }
                self.startDrainTimerOnWriterQueue()
            }
        } catch {
            RecordingJournal.remove(from: directory)
            cleanupOnStartFailure()
            throw error
        }

        // 3. Start resilient CoreAudio HAL Microphone engine
        let mic = MicrophoneEngine(
            preferredDeviceUID: micUID,
            ringBuffer: micRing,
            controlQueue: controlQueue,
            onBeforeFormatSwap: { [weak self] in
                guard let self else { return }
                self.writerQueue.sync { self.drainMicRing() }
            },
            onSampleRateChanged: { [weak self] rate in
                guard let self else { return }
                self.writerQueue.sync { self.micSampleRate = rate }
            },
            onDeviceChanged: { [weak self] name in
                guard let self else { return }
                self.writerQueue.async { [weak self] in
                    guard let self else { return }
                    let changed = (self.currentMicName != name)
                    self.currentMicName = name
                    if changed {
                        self.micHealthMonitor.resetGraceAfterRouteOrWake(at: CoreAudioHAL.monotonicUptime())
                    }
                    self.emitTelemetry(force: true)
                }
            },
            onRebuildingChanged: { [weak self] rebuilding in
                guard let self else { return }
                self.writerQueue.async { [weak self] in
                    guard let self, self.micHealthMonitor.isRebuilding != rebuilding else { return }
                    self.micHealthMonitor.isRebuilding = rebuilding
                    if !rebuilding {
                        self.micHealthMonitor.resetGraceAfterRouteOrWake(at: CoreAudioHAL.monotonicUptime())
                    }
                    self.emitTelemetry(force: true)
                }
            },
            onError: { [weak self] msg in
                self?.handleFatalError(msg)
            }
        )
        do {
            try mic.start()
            runSyncOnControlQueue {
                self.micEngine = mic
                self.isSessionActiveOnControlQueue = true
                self.isSleepSuspendedOnControlQueue = false
                self.isManuallyPausedOnControlQueue = false
                self.manualPauseStartUptime = 0
            }
        } catch {
            cleanupOnStartFailure()
            throw error
        }

        // 4. Start CoreAudio Process Tap engine if capturing system/app call audio
        if let tapTarget {
            let tap = ProcessTapEngine(
                target: tapTarget,
                ringBuffer: callRing,
                controlQueue: controlQueue,
                onBeforeFormatSwap: { [weak self] in
                    guard let self else { return }
                    self.writerQueue.sync { self.drainCallRing() }
                },
                onSampleRateChanged: { [weak self] rate in
                    guard let self else { return }
                    self.writerQueue.sync {
                        self.callSampleRate = rate
                        self.callRateGuard.reset()
                    }
                },
                onHealthChanged: { [weak self] health in
                    guard let self else { return }
                    self.writerQueue.async { [weak self] in
                        self?.currentTapHealth = health
                        self?.emitTelemetry(force: true)
                    }
                },
                onError: { [weak self] msg in
                    self?.handleFatalError(msg)
                }
            )
            do {
                try tap.start()
                runSyncOnControlQueue {
                    self.tapEngine = tap
                }
            } catch {
                cleanupOnStartFailure()
                throw error
            }
        }

        // 5. Register sleep/wake and input-mute observers
        installSystemObservers()

        writerQueue.async { [weak self] in
            self?.emitTelemetry(force: true)
        }
        return existingDuration
    }

    private func pauseSync() {
        runSyncOnControlQueue {
            guard isSessionActiveOnControlQueue, !isManuallyPausedOnControlQueue else { return }
            isManuallyPausedOnControlQueue = true
            wakeResumeWorkItem?.cancel()
            wakeResumeWorkItem = nil
            manualPauseStartUptime = CoreAudioHAL.monotonicUptime()

            AppLog.audio.notice("Recording manually paused; suspending HAL IOProcs and syncing CAF tracks")
            if !isSleepSuspendedOnControlQueue {
                tapEngine?.suspendForSleepOnControlQueue()
                micEngine?.suspendForSleepOnControlQueue()
            }

            writerQueue.sync {
                guard accepting else { return }
                drainMicRing()
                if capturesCallTrack {
                    drainCallRing()
                }
                micWriter.syncToDisk()
                if capturesCallTrack {
                    callWriter.syncToDisk()
                }
                micHealthMonitor.isSuspendedForSleep = true
                emitTelemetry(force: true)
            }
        }
    }

    private func resumeSync() {
        runSyncOnControlQueue {
            guard isSessionActiveOnControlQueue, isManuallyPausedOnControlQueue else { return }
            isManuallyPausedOnControlQueue = false
            let resumeUptime = CoreAudioHAL.monotonicUptime()
            let pausedDuration = manualPauseStartUptime > 0 ? max(0, resumeUptime - manualPauseStartUptime) : 0
            manualPauseStartUptime = 0
            isSleepSuspendedOnControlQueue = false
            sleepSuspendUptime = 0

            writerQueue.sync {
                guard accepting else { return }
                recordingStartUptime += pausedDuration
                micWriter.adjustForSuspendedDuration(pausedDuration)
                if capturesCallTrack {
                    callWriter.adjustForSuspendedDuration(pausedDuration)
                }
                callRateGuard.reset()
                micHealthMonitor.isSuspendedForSleep = false
                micHealthMonitor.resetGraceAfterRouteOrWake(at: resumeUptime)
                refreshMuteAndPermissionState(now: resumeUptime, force: true)
                emitTelemetry(force: true)
            }

            AppLog.audio.notice("Resuming manually paused recording after \(pausedDuration, format: .fixed(precision: 1), privacy: .public)s break")
            micEngine?.resumeAfterWakeOnControlQueue()
            tapEngine?.resumeAfterWakeOnControlQueue()
        }
    }

    private func cleanupOnStartFailure() {
        removeSystemObservers()
        runSyncOnControlQueue {
            isSessionActiveOnControlQueue = false
            isSleepSuspendedOnControlQueue = false
            isManuallyPausedOnControlQueue = false
            manualPauseStartUptime = 0
            wakeResumeWorkItem?.cancel()
            wakeResumeWorkItem = nil
            tapEngine?.stopOnControlQueue()
            tapEngine = nil
            micEngine?.stopOnControlQueue()
            micEngine = nil
        }
        writerQueue.sync {
            accepting = false
            stopDrainTimerOnWriterQueue()
            try? micWriter.finish(allowEmpty: true, removeIfEmpty: true)
            if capturesCallTrack {
                try? callWriter.finish(allowEmpty: true, removeIfEmpty: true)
            }
        }
        RecordingJournal.remove(from: directory)
    }

    // MARK: - Stop (off MainActor)

    func stop() async -> [String] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let issues = self.stopSync()
                continuation.resume(returning: issues)
            }
        }
    }

    private func stopSync() -> [String] {
        var issues = [String]()
        removeSystemObservers()

        // 1. Stop both HAL producers cleanly on controlQueue (guarantees no further ring buffer writes)
        runSyncOnControlQueue {
            isSessionActiveOnControlQueue = false
            isSleepSuspendedOnControlQueue = false
            isManuallyPausedOnControlQueue = false
            manualPauseStartUptime = 0
            wakeResumeWorkItem?.cancel()
            wakeResumeWorkItem = nil
            tapEngine?.stopOnControlQueue()
            tapEngine = nil
            micEngine?.stopOnControlQueue()
            micEngine = nil
        }

        // 2. Drain any final buffered frames, cancel timer, finalize CAF headers, and clear SessionJournal.json
        writerQueue.sync {
            stopDrainTimerOnWriterQueue()
            if accepting {
                drainMicRing()
                if capturesCallTrack {
                    drainCallRing()
                }
                logDroppedFrameDeltasIfNeeded()
            }
            accepting = false

            do {
                try micWriter.finish(allowEmpty: false, removeIfEmpty: false)
            } catch {
                issues.append("Microphone: \(error.localizedDescription)")
            }

            if capturesCallTrack {
                do {
                    try callWriter.finish(allowEmpty: true, removeIfEmpty: true)
                } catch {
                    issues.append("Call: \(error.localizedDescription)")
                }
            }
        }

        RecordingJournal.remove(from: directory)
        return issues
    }

    private func runSyncOnControlQueue<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: controlQueueKey) != nil {
            return try body()
        }
        return try controlQueue.sync(execute: body)
    }

    // MARK: - Sleep / Wake Auto-Suspend & Auto-Resume + Mute Notifications

    private func installSystemObservers() {
        removeSystemObservers()
        let wsCenter = NSWorkspace.shared.notificationCenter
        let willSleepToken = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleSystemWillSleep()
        }
        let didWakeToken = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleSystemDidWake()
        }
        let muteToken = NotificationCenter.default.addObserver(
            forName: AVAudioApplication.inputMuteStateChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.writerQueue.async { [weak self] in
                guard let self, self.accepting else { return }
                self.refreshMuteAndPermissionState(now: CoreAudioHAL.monotonicUptime(), force: true)
                self.emitTelemetry(force: true)
            }
        }

        observers.withLock { tokens in
            tokens.workspaceTokens = [willSleepToken, didWakeToken]
            tokens.defaultCenterTokens = [muteToken]
        }
    }

    private func removeSystemObservers() {
        let current = observers.withLock { state -> ObserverTokens in
            let copy = state
            state = ObserverTokens()
            return copy
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        for tok in current.workspaceTokens {
            wsCenter.removeObserver(tok)
        }
        for tok in current.defaultCenterTokens {
            NotificationCenter.default.removeObserver(tok)
        }
    }

    private func handleSystemWillSleep() {
        runSyncOnControlQueue {
            guard isSessionActiveOnControlQueue, !isSleepSuspendedOnControlQueue, !isManuallyPausedOnControlQueue else { return }
            isSleepSuspendedOnControlQueue = true
            wakeResumeWorkItem?.cancel()
            wakeResumeWorkItem = nil
            sleepSuspendUptime = CoreAudioHAL.monotonicUptime()

            AppLog.audio.notice("System entering sleep; suspending HAL IOProcs and syncing CAF tracks")
            tapEngine?.suspendForSleepOnControlQueue()
            micEngine?.suspendForSleepOnControlQueue()

            writerQueue.sync {
                guard accepting else { return }
                drainMicRing()
                if capturesCallTrack {
                    drainCallRing()
                }
                micWriter.syncToDisk()
                if capturesCallTrack {
                    callWriter.syncToDisk()
                }
                micHealthMonitor.isSuspendedForSleep = true
                emitTelemetry(force: true)
            }
        }
    }

    private func handleSystemDidWake() {
        controlQueue.async { [weak self] in
            guard let self, self.isSessionActiveOnControlQueue, self.isSleepSuspendedOnControlQueue else { return }
            self.wakeResumeWorkItem?.cancel()
            AppLog.audio.notice("System woke from sleep; waiting 1.0s for USB/Bluetooth audio re-enumeration")

            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isSessionActiveOnControlQueue, self.isSleepSuspendedOnControlQueue, !self.isManuallyPausedOnControlQueue else { return }
                self.isSleepSuspendedOnControlQueue = false
                let resumeUptime = CoreAudioHAL.monotonicUptime()
                let suspendedDuration = self.sleepSuspendUptime > 0 ? max(0, resumeUptime - self.sleepSuspendUptime) : 0
                self.sleepSuspendUptime = 0

                self.writerQueue.sync {
                    guard self.accepting else { return }
                    self.recordingStartUptime += suspendedDuration
                    self.micWriter.adjustForSuspendedDuration(suspendedDuration)
                    if self.capturesCallTrack {
                        self.callWriter.adjustForSuspendedDuration(suspendedDuration)
                    }
                    self.micHealthMonitor.isSuspendedForSleep = false
                    self.micHealthMonitor.resetGraceAfterRouteOrWake(at: resumeUptime)
                    self.refreshMuteAndPermissionState(now: resumeUptime, force: true)
                    self.emitTelemetry(force: true)
                }

                AppLog.audio.notice("Resuming audio capture into open CAF session after sleep")
                self.micEngine?.resumeAfterWakeOnControlQueue()
                self.tapEngine?.resumeAfterWakeOnControlQueue()
            }
            self.wakeResumeWorkItem = work
            self.controlQueue.asyncAfter(deadline: .now() + .milliseconds(1000), execute: work)
        }
    }

    // MARK: - 15 ms Zero-Syscall Timer Drain & Telemetry (writerQueue)

    private func startDrainTimerOnWriterQueue() {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        stopDrainTimerOnWriterQueue()
        let timer = DispatchSource.makeTimerSource(queue: writerQueue)
        timer.schedule(
            deadline: .now() + .milliseconds(15),
            repeating: .milliseconds(15),
            leeway: .milliseconds(2)
        )
        timer.setEventHandler { [weak self] in
            self?.writerTimerTick()
        }
        drainTimer = timer
        timer.resume()
    }

    private func stopDrainTimerOnWriterQueue() {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        drainTimer?.cancel()
        drainTimer = nil
    }

    private func writerTimerTick() {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        guard accepting else { return }

        if !micHealthMonitor.isSuspendedForSleep {
            drainMicRing()
            guard accepting else { return }
            if capturesCallTrack {
                drainCallRing()
                guard accepting else { return }
            }
        }

        logDroppedFrameDeltasIfNeeded()
        emitTelemetry(force: false)
    }

    private func drainMicRing() {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        guard accepting else { return }
        var remainingInSnapshot = micRing.availableToRead
        guard remainingInSnapshot > 0 else { return }
        let snapshotEndUptime = micRing.lastCallbackUptime
        let sr = micSampleRate
        var latestRMS: Float = 0
        var gotFrames = false

        while remainingInSnapshot > 0 {
            let toRead = min(drainScratch.count, remainingInSnapshot)
            let count = drainScratch.withUnsafeMutableBufferPointer { buf -> Int in
                guard let base = buf.baseAddress else { return 0 }
                return micRing.read(into: base, maxCount: toRead)
            }
            guard count > 0 else { break }
            remainingInSnapshot = max(0, remainingInSnapshot - count)
            gotFrames = true

            let chunkEndUptime: Double
            if snapshotEndUptime > 0 && sr > 0 {
                chunkEndUptime = max(recordingStartUptime, snapshotEndUptime - (Double(remainingInSnapshot) / sr))
            } else {
                chunkEndUptime = CoreAudioHAL.monotonicUptime()
            }

            do {
                let rms = try drainScratch.withUnsafeBufferPointer { buf -> Float in
                    guard let base = buf.baseAddress else { return 0 }
                    return try micWriter.appendMono(base, frameCount: count, sampleRate: sr, uptime: chunkEndUptime)
                }
                latestRMS = max(latestRMS, rms)
                lastMicBufferUptime = max(lastMicBufferUptime, chunkEndUptime)
                micHealthMonitor.noteSamples(
                    peak: micWriter.lastChunkPeak,
                    frameCount: count,
                    sampleRate: sr,
                    at: chunkEndUptime
                )
            } catch {
                handleWriterErrorOnWriterQueue(error)
                return
            }
        }

        if gotFrames {
            lastMicRMS = latestRMS
        }
    }

    private func drainCallRing() {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        guard accepting else { return }
        var remainingInSnapshot = callRing.availableToRead
        guard remainingInSnapshot > 0 else { return }
        let snapshotEndUptime = callRing.lastCallbackUptime
        if let correctedRate = callRateGuard.observe(
            frameCount: remainingInSnapshot,
            uptime: snapshotEndUptime,
            nominalRate: callSampleRate
        ) {
            AppLog.audio.warning(
                "Call track delivery rate mismatch detected (nominal \(Int(self.callSampleRate), privacy: .public) Hz, measured ~\(Int(correctedRate), privacy: .public) Hz); snapping writer rate"
            )
            callSampleRate = correctedRate
        }
        let sr = callSampleRate
        var latestRMS: Float = 0
        var gotFrames = false
        var hadNonSilent = false

        while remainingInSnapshot > 0 {
            let toRead = min(drainScratch.count, remainingInSnapshot)
            let count = drainScratch.withUnsafeMutableBufferPointer { buf -> Int in
                guard let base = buf.baseAddress else { return 0 }
                return callRing.read(into: base, maxCount: toRead)
            }
            guard count > 0 else { break }
            remainingInSnapshot = max(0, remainingInSnapshot - count)
            gotFrames = true

            let chunkEndUptime: Double
            if snapshotEndUptime > 0 && sr > 0 {
                chunkEndUptime = max(recordingStartUptime, snapshotEndUptime - (Double(remainingInSnapshot) / sr))
            } else {
                chunkEndUptime = CoreAudioHAL.monotonicUptime()
            }

            do {
                let rms = try drainScratch.withUnsafeBufferPointer { buf -> Float in
                    guard let base = buf.baseAddress else { return 0 }
                    return try callWriter.appendMono(base, frameCount: count, sampleRate: sr, uptime: chunkEndUptime)
                }
                latestRMS = max(latestRMS, rms)
                lastCallBufferUptime = max(lastCallBufferUptime, chunkEndUptime)
                if rms > 1e-5 { hadNonSilent = true }
            } catch {
                handleWriterErrorOnWriterQueue(error)
                return
            }
        }

        if hadNonSilent {
            tapEngine?.noteSignalDetected()
        }
        if gotFrames {
            lastCallRMS = latestRMS
        }
    }

    private func logDroppedFrameDeltasIfNeeded() {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        let micDrops = micRing.droppedFrames
        if micDrops > lastLoggedMicDrops {
            let delta = micDrops - lastLoggedMicDrops
            lastLoggedMicDrops = micDrops
            AppLog.audio.error("Microphone ring buffer overflow: dropped \(delta, privacy: .public) frames (total \(micDrops, privacy: .public))")
        }

        let callDrops = callRing.droppedFrames
        if callDrops > lastLoggedCallDrops {
            let delta = callDrops - lastLoggedCallDrops
            lastLoggedCallDrops = callDrops
            AppLog.audio.error("Call ring buffer overflow: dropped \(delta, privacy: .public) frames (total \(callDrops, privacy: .public))")
        }
    }

    private func refreshMuteAndPermissionState(now: Double, force: Bool) {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        guard force || (now - lastMuteAuthCheckUptime) >= 0.5 else { return }
        lastMuteAuthCheckUptime = now
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        cachedPermissionDenied = (status == .denied || status == .restricted)
        cachedInputMuted = AVAudioApplication.shared.isInputMuted
    }

    private func emitTelemetry(force: Bool) {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        let now = CoreAudioHAL.monotonicUptime()
        guard force || (now - lastTelemetryEmitUptime) >= 0.06 else { return }
        lastTelemetryEmitUptime = now

        refreshMuteAndPermissionState(now: now, force: false)

        let isSuspended = micHealthMonitor.isSuspendedForSleep
        let micRecent = !isSuspended && (now - lastMicBufferUptime) < 1.0 && lastMicBufferUptime > 0
        let callRecent = !isSuspended && (now - lastCallBufferUptime) < 1.0 && lastCallBufferUptime > 0
        let micLive = !isSuspended && (now - lastMicBufferUptime) < 0.25 && lastMicBufferUptime > 0
        let callLive = !isSuspended && (now - lastCallBufferUptime) < 0.25 && lastCallBufferUptime > 0

        let micDB = 20 * log10(max(micLive ? lastMicRMS : 0, 1e-6))
        let callDB = 20 * log10(max(callLive ? lastCallRMS : 0, 1e-6))

        let evaluatedMicHealth = micHealthMonitor.evaluate(
            now: now,
            deviceName: currentMicName,
            isPermissionDenied: cachedPermissionDenied,
            isInputMuted: cachedInputMuted
        )
        if evaluatedMicHealth != lastLoggedMicHealth {
            lastLoggedMicHealth = evaluatedMicHealth
            switch evaluatedMicHealth {
            case .healthy:
                AppLog.audio.info("Microphone health normal")
            case .muted:
                AppLog.audio.warning("Microphone input is muted via system/hardware mute")
            case .permissionDenied:
                AppLog.audio.error("Microphone TCC permission denied or restricted")
            case .silentHardware(let dev):
                AppLog.audio.warning("Microphone '\(dev, privacy: .public)' delivering digital silence or stalled buffers")
            case .rebuilding:
                AppLog.audio.info("Microphone pipeline rebuilding")
            case .suspendedForSleep:
                AppLog.audio.info("Microphone suspended for system sleep")
            }
        }

        let totalDrops = micRing.droppedFrames + callRing.droppedFrames
        let telemetry = AudioTelemetry(
            micLevel: micLive ? min(1, max(0, (micDB + 60) / 54)) : 0,
            callLevel: callLive ? min(1, max(0, (callDB + 64) / 58)) : 0,
            micReceiving: micRecent,
            callReceiving: callRecent,
            capturesCallTrack: capturesCallTrack,
            tapHealth: currentTapHealth,
            activeMicName: currentMicName,
            micHealth: evaluatedMicHealth,
            isSuspendedForSleep: isSuspended,
            lowDiskWarning: currentLowDiskWarning,
            droppedFrames: totalDrops
        )
        onTelemetry?(telemetry)
    }

    private func handleWriterErrorOnWriterQueue(_ error: Error) {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        guard accepting else { return }
        accepting = false
        stopDrainTimerOnWriterQueue()
        if let audioErr = error as? AudioCaptureError, audioErr == .diskFull {
            // Ensure the companion track is also finalized immediately so 100% of audio is preserved
            try? micWriter.finish(allowEmpty: true, removeIfEmpty: false)
            if capturesCallTrack {
                try? callWriter.finish(allowEmpty: true, removeIfEmpty: true)
            }
            RecordingJournal.remove(from: directory)
        }
        AppLog.audio.error("Audio writer stopped with error: \(error.localizedDescription, privacy: .public)")
        onError(error.localizedDescription)
    }

    private func handleFatalError(_ message: String) {
        writerQueue.async { [weak self] in
            guard let self, self.accepting else { return }
            self.accepting = false
            self.stopDrainTimerOnWriterQueue()
            self.onError(message)
        }
    }
}
