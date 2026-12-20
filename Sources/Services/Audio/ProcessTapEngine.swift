import CoreAudio
import Foundation
import OSLog

/// Specifies which system/application audio streams `ProcessTapEngine` intercepts.
enum TapTarget: Equatable, Sendable {
    /// Captures all macOS system audio (Teams, Zoom, Meet, WhatsApp, FaceTime, Phone, Discord, browsers)
    /// while excluding Margin itself.
    case globalSystem
    /// Isolates audio from one specific user app, including all child helpers (Chrome/Electron/WebKit/Teams ModuleHost)
    /// and Apple telephony daemons (`avconferenced`, `callservicesd` / `com.apple.TelephonyUtilities`).
    case specificApp(pid: pid_t, bundleID: String)
}

/// Live health state of the CoreAudio Process Tap so the UI can distinguish
/// normal silence from Bluetooth route transitions or macOS TCC permission blocks.
enum TapHealth: Equatable, Sendable {
    case inactive
    case waitingForAudio
    case capturing
    case rebuilding
    case permissionSuspected(String)
}

/// Resilient macOS 15+ CoreAudio Process Tap capture engine.
///
/// Architectural guarantees:
/// - Real-time `cAudioIOProc` writes directly into a wait-free SPSC `AudioRingBuffer` (ZERO heap allocations,
///   ZERO Swift ARC retain/release calls, ZERO Objective-C calls, ZERO locks, and ZERO syscalls on the HAL IO thread).
/// - Sets `kAudioAggregateDeviceTapAutoStartKey = 0` so the IOProc starts immediately without stalls.
/// - Reads the **actual** Aggregate Device input stream format (`kAudioStreamPropertyVirtualFormat` /
///   `kAudioDevicePropertyNominalSampleRate`) so Bluetooth HFP 16 kHz calls never suffer 3× pitch distortion.
/// - Subscribes to CoreAudio HAL route/sample-rate/liveness/process-list/`ServiceRestarted` changes and atomically
///   hot-rebuilds mid-call with multi-step backoff (`[150, 400, 1000, 2500] ms`).
///
/// Safety (@unchecked Sendable): All mutable state (`isRunning`, `isSuspendedForSleep`, `tapID`, `aggregateDeviceID`,
/// `clockedOutputDeviceID`, `ioProcID`, `ioProcContext`, `activeMatchedProcessObjects`, `subscriptions`, watchdog state)
/// is confined exclusively to the serial `controlQueue`, verified with `dispatchPrecondition`.
final class ProcessTapEngine: @unchecked Sendable {
    static let rebuildBackoffDelaysMs = [150, 400, 1000, 2500]
    static let wakeBackoffDelaysMs = [250, 750, 1500, 3000]

    private let target: TapTarget
    private let ringBuffer: AudioRingBuffer
    private let controlQueue: DispatchQueue
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let onBeforeFormatSwap: @Sendable () -> Void
    private let onSampleRateChanged: @Sendable (Double) -> Void
    private let onHealthChanged: @Sendable (TapHealth) -> Void
    private let onError: @Sendable (String) -> Void

    private var isRunning = false
    private var isSuspendedForSleep = false
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var activeTapUUID: UUID?
    private var aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
    private var clockedOutputDeviceID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var ioProcContext: IOProcContext?
    private var activeMatchedProcessObjects: Set<AudioObjectID> = []
    private(set) var currentSampleRate: Double = 48000

    private var subscriptions: [AudioPropertySubscription] = []
    private var pendingRebuildWork: DispatchWorkItem?
    private var pendingProcessSyncWork: DispatchWorkItem?

    // Silent-tap / TCC watchdog state (accessed only on controlQueue)
    private var watchdogTimer: DispatchSourceTimer?
    private var silentExternalAudioSince: Double?
    private var hasAttemptedZeroStreamRebuild = false
    private var observedNonZeroSignal = false
    private var lastHealth: TapHealth = .inactive

    init(
        target: TapTarget,
        ringBuffer: AudioRingBuffer,
        controlQueue: DispatchQueue,
        onBeforeFormatSwap: @escaping @Sendable () -> Void,
        onSampleRateChanged: @escaping @Sendable (Double) -> Void,
        onHealthChanged: @escaping @Sendable (TapHealth) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) {
        self.target = target
        self.ringBuffer = ringBuffer
        self.controlQueue = controlQueue
        self.controlQueue.setSpecific(key: queueKey, value: 1)
        self.onBeforeFormatSwap = onBeforeFormatSwap
        self.onSampleRateChanged = onSampleRateChanged
        self.onHealthChanged = onHealthChanged
        self.onError = onError
    }

    deinit {
        stopSync()
    }

    func start() throws {
        try runSyncOnControlQueue {
            guard !isRunning else { return }
            isRunning = true
            isSuspendedForSleep = false
            observedNonZeroSignal = false
            hasAttemptedZeroStreamRebuild = false
            silentExternalAudioSince = nil
            do {
                try buildAndStartPipeline()
                emitHealth(.waitingForAudio)
                startWatchdog()
            } catch {
                isRunning = false
                teardownPipeline()
                throw error
            }
        }
    }

    /// Called by the writer queue whenever real non-silent audio arrives on the Call track.
    func noteSignalDetected() {
        controlQueue.async { [weak self] in
            guard let self, self.isRunning, !self.isSuspendedForSleep else { return }
            self.observedNonZeroSignal = true
            self.silentExternalAudioSince = nil
            self.emitHealth(.capturing)
        }
    }

    func stopSync() {
        runSyncOnControlQueue {
            stopOnControlQueue()
        }
    }

    func stopOnControlQueue() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard isRunning
            || isSuspendedForSleep
            || tapID != AudioObjectID(kAudioObjectUnknown)
            || aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) else {
            return
        }
        isRunning = false
        isSuspendedForSleep = false
        pendingRebuildWork?.cancel()
        pendingRebuildWork = nil
        pendingProcessSyncWork?.cancel()
        pendingProcessSyncWork = nil
        watchdogTimer?.cancel()
        watchdogTimer = nil
        teardownPipeline()
        emitHealth(.inactive)
    }

    func suspendForSleepOnControlQueue() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard isRunning, !isSuspendedForSleep else { return }
        isSuspendedForSleep = true
        pendingRebuildWork?.cancel()
        pendingRebuildWork = nil
        pendingProcessSyncWork?.cancel()
        pendingProcessSyncWork = nil
        watchdogTimer?.cancel()
        watchdogTimer = nil
        if let proc = ioProcID, aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) {
            AudioDeviceStop(aggregateDeviceID, proc)
        }
        onBeforeFormatSwap()
        teardownPipeline()
    }

    func resumeAfterWakeOnControlQueue() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard isRunning, isSuspendedForSleep else { return }
        isSuspendedForSleep = false
        silentExternalAudioSince = nil
        emitHealth(.rebuilding)
        attemptStartWithBackoff(delaysMs: Self.wakeBackoffDelaysMs, retryIndex: 0, contextLabel: "after wake", restartWatchdog: true)
    }

    private func runSyncOnControlQueue<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return try body()
        }
        return try controlQueue.sync(execute: body)
    }

    // MARK: - CoreAudio Tap & Aggregate Device Construction (controlQueue)

    private func buildAndStartPipeline() throws {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        let tapDesc = makeTapDescription()

        var createdTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDesc, &createdTapID)
        if tapStatus != noErr || createdTapID == AudioObjectID(kAudioObjectUnknown) {
            // In One-app mode, if the target app hasn't opened any CoreAudio stream yet (e.g. before
            // the user answers the call), arm the process-object listener and wait cleanly instead of failing!
            if case .specificApp = target, activeMatchedProcessObjects.isEmpty {
                installPropertyListeners()
                return
            }
            throw AudioCaptureError.systemAudioPermissionRequired(status: tapStatus)
        }
        self.tapID = createdTapID
        self.activeTapUUID = tapDesc.uuid

        // Authoritative tap UID (query CoreAudio directly, fallback to tapDesc.uuid)
        let tapUID = CoreAudioHAL.getString(createdTapID, selector: kAudioTapPropertyUID)
            ?? tapDesc.uuid.uuidString
        let tapASBD = CoreAudioHAL.getASBD(createdTapID, selector: kAudioTapPropertyFormat)

        // Create private Aggregate Device clocked to the current default output device (with tap-only fallback).
        let outputDeviceID = CoreAudioHAL.defaultOutputDeviceID()
        let outputUID = outputDeviceID.flatMap { CoreAudioHAL.deviceUID(for: $0) }
        let subDeviceInputBufferCount = outputDeviceID.map {
            CoreAudioHAL.streamBufferChannelCounts(deviceID: $0, scope: kAudioDevicePropertyScopeInput).count
        } ?? 0

        let createdAggID = try createAggregateDevice(tapUID: tapUID, outputUID: outputUID)
        self.aggregateDeviceID = createdAggID
        self.clockedOutputDeviceID = outputDeviceID ?? AudioObjectID(kAudioObjectUnknown)

        // Resolve the TRUE format & AudioBuffer index delivered in `inInputData` on this Aggregate Device.
        let ioConfig = try resolveIOFormatConfig(
            aggregateDeviceID: createdAggID,
            tapASBD: tapASBD,
            subDeviceInputBufferCount: subDeviceInputBufferCount
        )
        self.currentSampleRate = ioConfig.sampleRate
        onSampleRateChanged(ioConfig.sampleRate)

        let context = IOProcContext(ringBuffer: ringBuffer, format: ioConfig)
        self.ioProcContext = context
        let clientData = Unmanaged.passUnretained(context).toOpaque()

        var createdProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcID(createdAggID, cAudioIOProc, clientData, &createdProcID)
        guard procStatus == noErr, let createdProcID else {
            teardownPipeline()
            throw AudioCaptureError.ioProcAttachFailed(deviceName: "Margin Audio Tap", status: procStatus)
        }
        self.ioProcID = createdProcID

        let startStatus = AudioDeviceStart(createdAggID, createdProcID)
        guard startStatus == noErr else {
            teardownPipeline()
            throw AudioCaptureError.deviceStartFailed(deviceName: "Margin Audio Tap", status: startStatus)
        }

        AppLog.audio.info(
            "Process tap IOProc active at \(Int(ioConfig.sampleRate), privacy: .public) Hz (\(ioConfig.bitsPerChannel, privacy: .public)-bit, startBuf=\(ioConfig.startBufferIndex, privacy: .public), tapRate=\(Int(tapASBD?.mSampleRate ?? 0), privacy: .public))"
        )
        installPropertyListeners()
    }

    private func makeTapDescription(preservingUUID existingUUID: UUID? = nil) -> CATapDescription {
        let myPID = getpid()
        let myBundleID = Bundle.main.bundleIdentifier ?? "local.margin.notebook"
        let processes = CoreAudioHAL.allAudioProcesses()

        let tapDesc: CATapDescription
        switch target {
        case .globalSystem:
            let myObjects = CoreAudioHAL.audioProcessObjects(matchingPID: myPID, bundleID: myBundleID, in: processes)
            tapDesc = CATapDescription(stereoGlobalTapButExcludeProcesses: myObjects)
            activeMatchedProcessObjects = []

        case .specificApp(let pid, let bundleID):
            let matched = CoreAudioHAL.audioProcessObjects(matchingPID: pid, bundleID: bundleID, in: processes)
            tapDesc = CATapDescription(stereoMixdownOfProcesses: matched)
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                let bundles = CoreAudioHAL.relatedBundleIDs(for: bundleID)
                if !bundles.isEmpty {
                    tapDesc.bundleIDs = bundles
                    tapDesc.isProcessRestoreEnabled = true
                }
            }
            #endif
            activeMatchedProcessObjects = Set(matched)
        }

        if let existingUUID {
            tapDesc.uuid = existingUUID
        }
        tapDesc.name = "Margin Call Tap"
        tapDesc.isPrivate = true
        tapDesc.muteBehavior = .unmuted
        return tapDesc
    }

    private func createAggregateDevice(tapUID: String, outputUID: String?) throws -> AudioObjectID {
        let aggUID = "local.margin.tap.\(UUID().uuidString)"
        let tapEntry: [String: Any] = [
            kAudioSubTapUIDKey: tapUID,
            kAudioSubTapDriftCompensationKey: NSNumber(value: 1),
        ]

        if let outputUID, !outputUID.isEmpty {
            // Follow Apple's official CoreAudio Process Tap aggregate layout:
            // anchor the clock with MainSubDevice + SubDeviceList (without setting ClockDeviceKey,
            // which is reserved for AudioClockDevice objects) and attach the tap with drift compensation.
            let clockedDesc: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Margin Audio Tap",
                kAudioAggregateDeviceUIDKey: aggUID,
                kAudioAggregateDeviceMainSubDeviceKey: outputUID,
                kAudioAggregateDeviceIsPrivateKey: NSNumber(value: 1),
                kAudioAggregateDeviceIsStackedKey: NSNumber(value: 0),
                kAudioAggregateDeviceTapAutoStartKey: NSNumber(value: 0),
                kAudioAggregateDeviceSubDeviceListKey: [
                    [kAudioSubDeviceUIDKey: outputUID]
                ],
                kAudioAggregateDeviceTapListKey: [tapEntry],
            ]
            var createdID = AudioObjectID(kAudioObjectUnknown)
            let status = AudioHardwareCreateAggregateDevice(clockedDesc as CFDictionary, &createdID)
            if status == noErr, createdID != AudioObjectID(kAudioObjectUnknown) {
                return createdID
            }
        }

        let tapOnlyDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Margin Audio Tap",
            kAudioAggregateDeviceUIDKey: aggUID + ".taponly",
            kAudioAggregateDeviceIsPrivateKey: NSNumber(value: 1),
            kAudioAggregateDeviceIsStackedKey: NSNumber(value: 0),
            kAudioAggregateDeviceTapAutoStartKey: NSNumber(value: 0),
            kAudioAggregateDeviceTapListKey: [tapEntry],
        ]
        var fallbackID = AudioObjectID(kAudioObjectUnknown)
        let fallbackStatus = AudioHardwareCreateAggregateDevice(tapOnlyDesc as CFDictionary, &fallbackID)
        guard fallbackStatus == noErr, fallbackID != AudioObjectID(kAudioObjectUnknown) else {
            throw AudioCaptureError.tapCreationFailed(status: fallbackStatus)
        }
        return fallbackID
    }

    private func resolveIOFormatConfig(
        aggregateDeviceID: AudioObjectID,
        tapASBD: AudioStreamBasicDescription?,
        subDeviceInputBufferCount: Int
    ) throws -> IOFormatConfig {
        let aggBuffers = CoreAudioHAL.streamBufferChannelCounts(
            deviceID: aggregateDeviceID,
            scope: kAudioDevicePropertyScopeInput
        )
        let aggStreams = CoreAudioHAL.getObjectIDList(
            aggregateDeviceID,
            selector: kAudioDevicePropertyStreams,
            scope: kAudioDevicePropertyScopeInput
        )
        let tapStreamFormat = aggStreams.last.flatMap {
            CoreAudioHAL.getASBD($0, selector: kAudioStreamPropertyVirtualFormat)
        }
        let aggDeviceFormat = CoreAudioHAL.getASBD(
            aggregateDeviceID,
            selector: kAudioDevicePropertyStreamFormat,
            scope: kAudioDevicePropertyScopeInput
        )
        let aggNominalRate = CoreAudioHAL.nominalSampleRate(for: aggregateDeviceID)

        let effectiveASBD = tapStreamFormat ?? aggDeviceFormat ?? tapASBD
        let resolvedRate: Double = {
            if let r = aggNominalRate, r > 0 { return r }
            if let r = aggDeviceFormat?.mSampleRate, r > 0 { return r }
            if let r = tapStreamFormat?.mSampleRate, r > 0 { return r }
            if let r = tapASBD?.mSampleRate, r > 0 { return r }
            return 48000
        }()

        let flags = effectiveASBD?.mFormatFlags ?? (kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked)
        let isFloat = (flags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (flags & kAudioFormatFlagIsNonInterleaved) != 0
        let rawBits = effectiveASBD?.mBitsPerChannel ?? 32
        let resolvedBits = rawBits > 0 ? rawBits : 32

        try MicrophoneEngine.validateFormat(
            sampleRate: resolvedRate,
            isFloat: isFloat,
            bitsPerChannel: resolvedBits,
            deviceName: "Margin Audio Tap"
        )

        let channels = max(1, Int(effectiveASBD?.mChannelsPerFrame ?? 2))
        let expectedTapBuffers = isNonInterleaved ? channels : 1
        let totalBuffers = max(1, aggBuffers.count)
        let startIdx: Int
        if subDeviceInputBufferCount + expectedTapBuffers <= totalBuffers {
            startIdx = subDeviceInputBufferCount
        } else {
            startIdx = max(0, totalBuffers - expectedTapBuffers)
        }

        return IOFormatConfig(
            startBufferIndex: startIdx,
            bufferCount: min(expectedTapBuffers, max(1, totalBuffers - startIdx)),
            sampleRate: resolvedRate,
            isFloat: isFloat,
            bitsPerChannel: resolvedBits,
            isNonInterleaved: isNonInterleaved
        )
    }

    private func teardownPipeline() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        for sub in subscriptions { sub.invalidate() }
        subscriptions.removeAll()

        if let proc = ioProcID, aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) {
            AudioDeviceStop(aggregateDeviceID, proc)
            AudioDeviceDestroyIOProcID(aggregateDeviceID, proc)
        }
        ioProcID = nil
        ioProcContext = nil // Released strictly AFTER AudioDeviceStop + AudioDeviceDestroyIOProcID complete

        if aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        activeTapUUID = nil
        clockedOutputDeviceID = AudioObjectID(kAudioObjectUnknown)
    }

    // MARK: - Dynamic Route, Sample-Rate, Process-List & Daemon Restart Listeners

    private func installPropertyListeners() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        for sub in subscriptions { sub.invalidate() }
        subscriptions.removeAll()

        let scheduleRouteRebuild: @Sendable () -> Void = { [weak self] in
            self?.scheduleRebuild(delayMs: 140)
        }

        // 0. Recover cleanly if `coreaudiod` restarts mid-recording
        if let s = AudioPropertySubscription(
            objectID: CoreAudioHAL.systemObject,
            selector: kAudioHardwarePropertyServiceRestarted,
            queue: controlQueue,
            handler: { [weak self] in
                guard let self, self.isRunning, !self.isSuspendedForSleep else { return }
                AppLog.audio.warning("coreaudiod service restarted; rebuilding process tap pipeline")
                self.scheduleRebuild(delayMs: 200)
            }
        ) {
            subscriptions.append(s)
        }

        // 1. Default output device switched (e.g., Speakers ↔ AirPods / Sony WH-CH720N)
        if let s = AudioPropertySubscription(
            objectID: CoreAudioHAL.systemObject,
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            queue: controlQueue,
            handler: scheduleRouteRebuild
        ) {
            subscriptions.append(s)
        }

        // 2. Output device sample-rate switch (e.g., Bluetooth A2DP 48 kHz ↔ HFP 16 kHz when a call connects)
        if clockedOutputDeviceID != AudioObjectID(kAudioObjectUnknown) {
            if let s = AudioPropertySubscription(
                objectID: clockedOutputDeviceID,
                selector: kAudioDevicePropertyNominalSampleRate,
                queue: controlQueue,
                handler: scheduleRouteRebuild
            ) {
                subscriptions.append(s)
            }
            if let s = AudioPropertySubscription(
                objectID: clockedOutputDeviceID,
                selector: kAudioDevicePropertyDeviceIsAlive,
                queue: controlQueue,
                handler: scheduleRouteRebuild
            ) {
                subscriptions.append(s)
            }
        }

        // 3. Aggregate device or tap format / sample rate changed underneath us
        if tapID != AudioObjectID(kAudioObjectUnknown) {
            if let s = AudioPropertySubscription(
                objectID: tapID,
                selector: kAudioTapPropertyFormat,
                queue: controlQueue,
                handler: scheduleRouteRebuild
            ) {
                subscriptions.append(s)
            }
        }
        if aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) {
            if let s = AudioPropertySubscription(
                objectID: aggregateDeviceID,
                selector: kAudioDevicePropertyNominalSampleRate,
                queue: controlQueue,
                handler: scheduleRouteRebuild
            ) {
                subscriptions.append(s)
            }
            if let s = AudioPropertySubscription(
                objectID: aggregateDeviceID,
                selector: kAudioDevicePropertyStreamFormat,
                scope: kAudioDevicePropertyScopeInput,
                queue: controlQueue,
                handler: scheduleRouteRebuild
            ) {
                subscriptions.append(s)
            }
        }

        // 4. In targeted "App + Mic" mode, watch CoreAudio process connections so helpers spawned
        // AFTER recording starts are hot-added to the tap automatically.
        if case .specificApp = target {
            if let s = AudioPropertySubscription(
                objectID: CoreAudioHAL.systemObject,
                selector: kAudioHardwarePropertyProcessObjectList,
                queue: controlQueue,
                handler: { [weak self] in
                    self?.scheduleTargetProcessSync()
                }
            ) {
                subscriptions.append(s)
            }
        }
    }

    private func scheduleTargetProcessSync() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard isRunning, !isSuspendedForSleep, case .specificApp(let pid, let bundleID) = target else { return }
        pendingProcessSyncWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning, !self.isSuspendedForSleep else { return }
            let matched = Set(CoreAudioHAL.audioProcessObjects(matchingPID: pid, bundleID: bundleID))
            let hasNewProcess = !matched.isSubset(of: self.activeMatchedProcessObjects)
            let needsInitialTap = (self.tapID == AudioObjectID(kAudioObjectUnknown))
            guard !matched.isEmpty, (hasNewProcess || needsInitialTap) else { return }
            self.activeMatchedProcessObjects = matched

            if self.tapID != AudioObjectID(kAudioObjectUnknown) {
                // CRITICAL: preserve the existing tap UUID when updating kAudioTapPropertyDescription
                // so the Aggregate Device's kAudioAggregateDeviceTapListKey binding never breaks.
                let updated = self.makeTapDescription(preservingUUID: self.activeTapUUID)
                var descRef: Unmanaged<CATapDescription>? = Unmanaged.passUnretained(updated)
                var addr = CoreAudioHAL.address(kAudioTapPropertyDescription)
                let size = UInt32(MemoryLayout<Unmanaged<CATapDescription>?>.size)
                let status = AudioObjectSetPropertyData(self.tapID, &addr, 0, nil, size, &descRef)
                if status == noErr {
                    return
                }
            }
            self.scheduleRebuild(delayMs: 80)
        }
        pendingProcessSyncWork = work
        controlQueue.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
    }

    private func scheduleRebuild(delayMs: Int) {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard isRunning, !isSuspendedForSleep else { return }
        pendingRebuildWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.performRebuild()
        }
        pendingRebuildWork = work
        controlQueue.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: work)
    }

    private func performRebuild() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard isRunning, !isSuspendedForSleep else { return }
        emitHealth(.rebuilding)

        if let proc = ioProcID, aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) {
            AudioDeviceStop(aggregateDeviceID, proc)
        }
        onBeforeFormatSwap()
        teardownPipeline()

        attemptStartWithBackoff(delaysMs: Self.rebuildBackoffDelaysMs, retryIndex: 0, contextLabel: "route change", restartWatchdog: false)
    }

    private func attemptStartWithBackoff(
        delaysMs: [Int],
        retryIndex: Int,
        contextLabel: String,
        restartWatchdog: Bool
    ) {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard isRunning, !isSuspendedForSleep else { return }
        do {
            try buildAndStartPipeline()
            emitHealth(observedNonZeroSignal ? .capturing : .waitingForAudio)
            if restartWatchdog {
                startWatchdog()
            }
        } catch {
            teardownPipeline()
            guard retryIndex < delaysMs.count else {
                AppLog.audio.error("Process tap recovery failed (\(contextLabel, privacy: .public)) after \(delaysMs.count, privacy: .public) retries: \(error.localizedDescription, privacy: .public)")
                onError("Call audio route interrupted: \(error.localizedDescription)")
                return
            }
            let delay = delaysMs[retryIndex]
            emitHealth(.rebuilding)
            AppLog.audio.warning("Process tap rebuild (\(contextLabel, privacy: .public)) attempt \(retryIndex + 1, privacy: .public) scheduled in \(delay, privacy: .public) ms")
            let work = DispatchWorkItem { [weak self] in
                self?.attemptStartWithBackoff(
                    delaysMs: delaysMs,
                    retryIndex: retryIndex + 1,
                    contextLabel: contextLabel,
                    restartWatchdog: restartWatchdog
                )
            }
            pendingRebuildWork = work
            controlQueue.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
        }
    }

    // MARK: - Zero-Stream / TCC Permission Watchdog

    private func startWatchdog() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        watchdogTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: controlQueue)
        timer.schedule(deadline: .now() + .seconds(2), repeating: .seconds(1))
        timer.setEventHandler { [weak self] in
            self?.checkTapHealth()
        }
        watchdogTimer = timer
        timer.resume()
    }

    private func checkTapHealth() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard isRunning, !isSuspendedForSleep, !observedNonZeroSignal else { return }
        let externalPlaying: Bool
        switch target {
        case .globalSystem:
            externalPlaying = CoreAudioHAL.hasExternalAudioOutput()
        case .specificApp(let pid, let bundleID):
            let procs = CoreAudioHAL.allAudioProcesses()
            let ids = Set(CoreAudioHAL.audioProcessObjects(matchingPID: pid, bundleID: bundleID, in: procs))
            externalPlaying = procs.contains { ids.contains($0.objectID) && $0.isRunningOutput }
        }

        guard externalPlaying else {
            silentExternalAudioSince = nil
            return
        }

        let now = CoreAudioHAL.monotonicUptime()
        if let since = silentExternalAudioSince {
            let elapsed = now - since
            if !hasAttemptedZeroStreamRebuild && elapsed >= 2.5 {
                hasAttemptedZeroStreamRebuild = true
                silentExternalAudioSince = now
                performRebuild()
            } else if hasAttemptedZeroStreamRebuild && elapsed >= 3.5 {
                emitHealth(.permissionSuspected(
                    "Call audio is silent. Re-enable Margin in System Settings → Privacy & Security → System Audio Recording."
                ))
            }
        } else {
            silentExternalAudioSince = now
        }
    }

    private func emitHealth(_ health: TapHealth) {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard health != lastHealth else { return }
        lastHealth = health
        onHealthChanged(health)
    }
}
