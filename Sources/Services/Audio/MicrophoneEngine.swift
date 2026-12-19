import CoreAudio
import Foundation
import OSLog

/// Low-latency, resilient CoreAudio HAL Microphone capture engine.
///
/// Architectural guarantees:
/// - Connects directly to the CoreAudio HAL input device via C `AudioDeviceCreateIOProcID`
///   (< 5ms startup, zero `AVCaptureSession`/CoreMediaIO overhead, never conflicts with VoIP
///   `VoiceProcessingIO` in Teams, Zoom, WhatsApp, FaceTime, or Phone).
/// - Real-time `cAudioIOProc` writes straight into a wait-free SPSC `AudioRingBuffer` (ZERO heap allocations,
///   ZERO Swift ARC retain/release calls, ZERO Objective-C calls, ZERO locks, and ZERO syscalls on the HAL IO thread).
/// - Natively supports mono, stereo, and multi-channel (>2 ch) MacBook mic arrays as well as
///   16 kHz / 24 kHz Bluetooth HFP headsets, 24-bit USB interfaces, and 64-bit float virtual devices.
/// - Subscribes to `DefaultInputDevice`, `NominalSampleRate`, `StreamFormat`, `DeviceIsAlive`,
///   `Devices`, and `ServiceRestarted` (`coreaudiod`) changes to seamlessly hot-swap or recover mid-call.
///
/// Safety (@unchecked Sendable): All mutable state (`isRunning`, `isSuspendedForSleep`, `deviceID`,
/// `ioProcID`, `ioProcContext`, `subscriptions`, `pendingRebuildWork`) is confined exclusively to
/// the serial `controlQueue`, verified with `dispatchPrecondition`.
final class MicrophoneEngine: @unchecked Sendable {
    static let rebuildBackoffDelaysMs = [150, 400, 1000, 2500]
    static let wakeBackoffDelaysMs = [250, 750, 1500, 3000]

    private let preferredDeviceUID: String? // nil / empty = follow system default dynamically
    private let ringBuffer: AudioRingBuffer
    private let controlQueue: DispatchQueue
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let onBeforeFormatSwap: @Sendable () -> Void
    private let onSampleRateChanged: @Sendable (Double) -> Void
    private let onDeviceChanged: @Sendable (String) -> Void
    private let onRebuildingChanged: @Sendable (Bool) -> Void
    private let onError: @Sendable (String) -> Void

    private var isRunning = false
    private var isSuspendedForSleep = false
    private var usingFallbackDefaultDevice = false
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var ioProcContext: IOProcContext?
    private(set) var currentSampleRate: Double = 48000
    private(set) var activeDeviceName: String = "Microphone"

    private var subscriptions: [AudioPropertySubscription] = []
    private var pendingRebuildWork: DispatchWorkItem?

    init(
        preferredDeviceUID: String?,
        ringBuffer: AudioRingBuffer,
        controlQueue: DispatchQueue,
        onBeforeFormatSwap: @escaping @Sendable () -> Void,
        onSampleRateChanged: @escaping @Sendable (Double) -> Void,
        onDeviceChanged: @escaping @Sendable (String) -> Void,
        onRebuildingChanged: @escaping @Sendable (Bool) -> Void = { _ in },
        onError: @escaping @Sendable (String) -> Void
    ) {
        self.preferredDeviceUID = (preferredDeviceUID?.isEmpty == false) ? preferredDeviceUID : nil
        self.ringBuffer = ringBuffer
        self.controlQueue = controlQueue
        self.controlQueue.setSpecific(key: queueKey, value: 1)
        self.onBeforeFormatSwap = onBeforeFormatSwap
        self.onSampleRateChanged = onSampleRateChanged
        self.onDeviceChanged = onDeviceChanged
        self.onRebuildingChanged = onRebuildingChanged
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
            do {
                try buildAndStartInput()
                onRebuildingChanged(false)
            } catch {
                isRunning = false
                teardownInput()
                throw error
            }
        }
    }

    func stopSync() {
        runSyncOnControlQueue {
            stopOnControlQueue()
        }
    }

    func stopOnControlQueue() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard isRunning || isSuspendedForSleep || deviceID != AudioObjectID(kAudioObjectUnknown) else { return }
        isRunning = false
        isSuspendedForSleep = false
        pendingRebuildWork?.cancel()
        pendingRebuildWork = nil
        teardownInput()
        onRebuildingChanged(false)
    }

    func suspendForSleepOnControlQueue() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard isRunning, !isSuspendedForSleep else { return }
        isSuspendedForSleep = true
        pendingRebuildWork?.cancel()
        pendingRebuildWork = nil
        if let proc = ioProcID, deviceID != AudioObjectID(kAudioObjectUnknown) {
            AudioDeviceStop(deviceID, proc)
        }
        onBeforeFormatSwap()
        teardownInput()
        onRebuildingChanged(false)
    }

    func resumeAfterWakeOnControlQueue() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard isRunning, isSuspendedForSleep else { return }
        isSuspendedForSleep = false
        attemptStartWithBackoff(delaysMs: Self.wakeBackoffDelaysMs, retryIndex: 0, contextLabel: "after wake")
    }

    private func runSyncOnControlQueue<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return try body()
        }
        return try controlQueue.sync(execute: body)
    }

    // MARK: - CoreAudio HAL Input Setup (controlQueue)

    static func validateFormat(
        sampleRate: Double,
        isFloat: Bool,
        bitsPerChannel: UInt32,
        deviceName: String
    ) throws {
        guard sampleRate > 0, sampleRate.isFinite,
              IOFormatConfig.isSupported(isFloat: isFloat, bitsPerChannel: bitsPerChannel) else {
            throw AudioCaptureError.invalidFormat(deviceName: deviceName)
        }
    }

    private func resolveInputDevice() -> (deviceID: AudioObjectID, didFallback: Bool)? {
        if let uid = preferredDeviceUID {
            if let specific = CoreAudioHAL.deviceID(forUID: uid),
               CoreAudioHAL.isDeviceAlive(specific) {
                let inputCh = CoreAudioHAL.streamBufferChannelCounts(deviceID: specific, scope: kAudioDevicePropertyScopeInput).reduce(0, +)
                if inputCh > 0 {
                    return (specific, false)
                }
            }
            if let fallback = CoreAudioHAL.defaultInputDeviceID(),
               CoreAudioHAL.isDeviceAlive(fallback) {
                let inputCh = CoreAudioHAL.streamBufferChannelCounts(deviceID: fallback, scope: kAudioDevicePropertyScopeInput).reduce(0, +)
                if inputCh > 0 {
                    return (fallback, true)
                }
            }
            return nil
        }

        guard let defaultDevice = CoreAudioHAL.defaultInputDeviceID(),
              CoreAudioHAL.isDeviceAlive(defaultDevice) else {
            return nil
        }
        let inputCh = CoreAudioHAL.streamBufferChannelCounts(deviceID: defaultDevice, scope: kAudioDevicePropertyScopeInput).reduce(0, +)
        return inputCh > 0 ? (defaultDevice, false) : nil
    }

    private func buildAndStartInput() throws {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard let resolved = resolveInputDevice() else {
            throw AudioCaptureError.noMicrophoneAvailable
        }
        let targetDevice = resolved.deviceID
        let name = CoreAudioHAL.deviceName(for: targetDevice) ?? "Microphone"
        let ioConfig = try resolveIOFormatConfig(deviceID: targetDevice, deviceName: name)

        if resolved.didFallback && !usingFallbackDefaultDevice {
            AppLog.audio.notice("Preferred microphone unavailable; switched to fallback default input '\(name, privacy: .public)'")
        }
        self.usingFallbackDefaultDevice = resolved.didFallback
        self.deviceID = targetDevice
        self.activeDeviceName = name
        self.currentSampleRate = ioConfig.sampleRate
        onSampleRateChanged(ioConfig.sampleRate)
        onDeviceChanged(name)

        let context = IOProcContext(ringBuffer: ringBuffer, format: ioConfig)
        self.ioProcContext = context
        let clientData = Unmanaged.passUnretained(context).toOpaque()

        var createdProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcID(targetDevice, cAudioIOProc, clientData, &createdProcID)
        guard procStatus == noErr, let createdProcID else {
            self.deviceID = AudioObjectID(kAudioObjectUnknown)
            self.ioProcContext = nil
            throw AudioCaptureError.ioProcAttachFailed(deviceName: name, status: procStatus)
        }
        self.ioProcID = createdProcID

        let startStatus = AudioDeviceStart(targetDevice, createdProcID)
        guard startStatus == noErr else {
            teardownInput()
            throw AudioCaptureError.deviceStartFailed(deviceName: name, status: startStatus)
        }

        AppLog.audio.info("Microphone IOProc active on '\(name, privacy: .public)' at \(Int(ioConfig.sampleRate), privacy: .public) Hz (\(ioConfig.bitsPerChannel, privacy: .public)-bit)")
        installPropertyListeners()
    }

    private func resolveIOFormatConfig(deviceID: AudioObjectID, deviceName: String) throws -> IOFormatConfig {
        let buffers = CoreAudioHAL.streamBufferChannelCounts(deviceID: deviceID, scope: kAudioDevicePropertyScopeInput)
        let streams = CoreAudioHAL.getObjectIDList(
            deviceID,
            selector: kAudioDevicePropertyStreams,
            scope: kAudioDevicePropertyScopeInput
        )
        let streamFormat = streams.first.flatMap {
            CoreAudioHAL.getASBD($0, selector: kAudioStreamPropertyVirtualFormat)
        }
        let deviceFormat = CoreAudioHAL.getASBD(
            deviceID,
            selector: kAudioDevicePropertyStreamFormat,
            scope: kAudioDevicePropertyScopeInput
        )
        let nominalRate = CoreAudioHAL.nominalSampleRate(for: deviceID)

        let effective = streamFormat ?? deviceFormat
        let rate: Double = {
            if let r = nominalRate, r > 0 { return r }
            if let r = deviceFormat?.mSampleRate, r > 0 { return r }
            if let r = streamFormat?.mSampleRate, r > 0 { return r }
            return 48000
        }()

        let flags = effective?.mFormatFlags ?? (kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked)
        let isFloat = (flags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (flags & kAudioFormatFlagIsNonInterleaved) != 0
        let rawBits = effective?.mBitsPerChannel ?? 32
        let resolvedBits = rawBits > 0 ? rawBits : 32

        try Self.validateFormat(
            sampleRate: rate,
            isFloat: isFloat,
            bitsPerChannel: resolvedBits,
            deviceName: deviceName
        )

        let channels = max(1, Int(effective?.mChannelsPerFrame ?? 1))
        let bufCount = isNonInterleaved ? min(channels, max(1, buffers.count)) : 1

        return IOFormatConfig(
            startBufferIndex: 0,
            bufferCount: bufCount,
            sampleRate: rate,
            isFloat: isFloat,
            bitsPerChannel: resolvedBits,
            isNonInterleaved: isNonInterleaved
        )
    }

    private func teardownInput() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        for sub in subscriptions { sub.invalidate() }
        subscriptions.removeAll()

        if let proc = ioProcID, deviceID != AudioObjectID(kAudioObjectUnknown) {
            AudioDeviceStop(deviceID, proc)
            AudioDeviceDestroyIOProcID(deviceID, proc)
        }
        ioProcID = nil
        ioProcContext = nil // Released strictly AFTER AudioDeviceStop + AudioDeviceDestroyIOProcID complete
        deviceID = AudioObjectID(kAudioObjectUnknown)
    }

    // MARK: - Device, Format & Daemon Restart Recovery

    private func installPropertyListeners() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        for sub in subscriptions { sub.invalidate() }
        subscriptions.removeAll()

        let scheduleSwap: @Sendable () -> Void = { [weak self] in
            self?.scheduleRebuild(delayMs: 140)
        }

        // Recover cleanly if `coreaudiod` restarts mid-recording
        if let s = AudioPropertySubscription(
            objectID: CoreAudioHAL.systemObject,
            selector: kAudioHardwarePropertyServiceRestarted,
            queue: controlQueue,
            handler: { [weak self] in
                guard let self, self.isRunning, !self.isSuspendedForSleep else { return }
                AppLog.audio.warning("coreaudiod service restarted; rebuilding microphone pipeline")
                self.scheduleRebuild(delayMs: 200)
            }
        ) {
            subscriptions.append(s)
        }

        // Follow default input device switches automatically when user selected "System default"
        // or when currently on a fallback default input after preferred device disconnected.
        if preferredDeviceUID == nil || usingFallbackDefaultDevice {
            if let s = AudioPropertySubscription(
                objectID: CoreAudioHAL.systemObject,
                selector: kAudioHardwarePropertyDefaultInputDevice,
                queue: controlQueue,
                handler: scheduleSwap
            ) {
                subscriptions.append(s)
            }
        }

        if preferredDeviceUID != nil {
            // If preferred device reconnects or vanishes, recover cleanly
            if let s = AudioPropertySubscription(
                objectID: CoreAudioHAL.systemObject,
                selector: kAudioHardwarePropertyDevices,
                queue: controlQueue,
                handler: { [weak self] in
                    guard let self, self.isRunning, !self.isSuspendedForSleep else { return }
                    let resolved = self.resolveInputDevice()?.deviceID ?? AudioObjectID(kAudioObjectUnknown)
                    if resolved != self.deviceID {
                        self.scheduleRebuild(delayMs: 140)
                    }
                }
            ) {
                subscriptions.append(s)
            }
        }

        if deviceID != AudioObjectID(kAudioObjectUnknown) {
            if let s = AudioPropertySubscription(
                objectID: deviceID,
                selector: kAudioDevicePropertyNominalSampleRate,
                queue: controlQueue,
                handler: scheduleSwap
            ) {
                subscriptions.append(s)
            }
            if let s = AudioPropertySubscription(
                objectID: deviceID,
                selector: kAudioDevicePropertyStreamFormat,
                scope: kAudioDevicePropertyScopeInput,
                queue: controlQueue,
                handler: scheduleSwap
            ) {
                subscriptions.append(s)
            }
            if let s = AudioPropertySubscription(
                objectID: deviceID,
                selector: kAudioDevicePropertyDeviceIsAlive,
                queue: controlQueue,
                handler: scheduleSwap
            ) {
                subscriptions.append(s)
            }
        }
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
        onRebuildingChanged(true)
        if let proc = ioProcID, deviceID != AudioObjectID(kAudioObjectUnknown) {
            AudioDeviceStop(deviceID, proc)
        }
        onBeforeFormatSwap()
        teardownInput()

        attemptStartWithBackoff(delaysMs: Self.rebuildBackoffDelaysMs, retryIndex: 0, contextLabel: "route change")
    }

    private func attemptStartWithBackoff(delaysMs: [Int], retryIndex: Int, contextLabel: String) {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard isRunning, !isSuspendedForSleep else { return }
        do {
            try buildAndStartInput()
            onRebuildingChanged(false)
        } catch {
            teardownInput()
            guard retryIndex < delaysMs.count else {
                onRebuildingChanged(false)
                AppLog.audio.error("Microphone recovery failed (\(contextLabel, privacy: .public)) after \(delaysMs.count, privacy: .public) retries: \(error.localizedDescription, privacy: .public)")
                onError("Microphone interrupted: \(error.localizedDescription)")
                return
            }
            let delay = delaysMs[retryIndex]
            onRebuildingChanged(true)
            AppLog.audio.warning("Microphone rebuild (\(contextLabel, privacy: .public)) attempt \(retryIndex + 1, privacy: .public) scheduled in \(delay, privacy: .public) ms")
            let work = DispatchWorkItem { [weak self] in
                self?.attemptStartWithBackoff(delaysMs: delaysMs, retryIndex: retryIndex + 1, contextLabel: contextLabel)
            }
            pendingRebuildWork = work
            controlQueue.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
        }
    }
}
