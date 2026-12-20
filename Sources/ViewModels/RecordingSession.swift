import AppKit
import AVFoundation
import Foundation
import Observation
import OSLog

/// Leaf `@Observable` audio meter state updated at ~16 Hz during recording.
///
/// Observed **exclusively** by `RecordingDockMeterView` so `NotebookWindow`, `Sidebar`,
/// and `NoteEditorView` never re-evaluate their `body` on live meter ticks.
@MainActor
@Observable
final class AudioMeterModel {
    var micLevel: Float = 0
    var callLevel: Float = 0
    var micReceiving: Bool = false
    var callReceiving: Bool = false
    var lastMicBuffer: Date = .distantPast

    func reset() {
        micLevel = 0
        callLevel = 0
        micReceiving = false
        callReceiving = false
        lastMicBuffer = .distantPast
    }
}

/// Focused `@Observable` recording lifecycle, CoreAudio device/call environment, and live Whisper coordinator.
@MainActor
@Observable
final class RecordingSession {
    enum Phase: Equatable, Sendable {
        case idle
        case starting
        case recording(startedAt: Date, folder: URL)
        case paused(elapsed: TimeInterval, folder: URL)
        case stopping
        case failed(String)
    }

    private(set) var phase: Phase = .idle

    var isRecording: Bool {
        switch phase {
        case .recording, .paused: return true
        case .idle, .starting, .stopping, .failed: return false
        }
    }

    var isPaused: Bool {
        if case .paused = phase { return true }
        return false
    }

    var isBusyTransitioning: Bool {
        switch phase {
        case .starting, .stopping: return true
        case .idle, .recording, .paused, .failed: return false
        }
    }

    var activeRecordingFolder: URL? {
        switch phase {
        case .recording(_, let folder), .paused(_, let folder): return folder
        case .idle, .starting, .stopping, .failed: return nil
        }
    }

    var startedAt: Date? {
        if case .recording(let startedAt, _) = phase { return startedAt }
        return nil
    }

    var pausedElapsed: TimeInterval? {
        if case .paused(let elapsed, _) = phase { return elapsed }
        return nil
    }

    let meters = AudioMeterModel()

    var captureMode: AudioCaptureMode = AudioCaptureMode(
        rawValue: UserDefaults.standard.string(forKey: "audioCaptureMode") ?? ""
    ) ?? .systemAndMic {
        didSet {
            UserDefaults.standard.set(captureMode.rawValue, forKey: "audioCaptureMode")
        }
    }

    var apps = [RunningAppInfo]()
    var selection: pid_t?
    var detectedCalls = [DetectedCall]()
    var activeAudioPIDs: Set<pid_t> = []
    var microphone = ""
    var inputDevices = [AudioInputDevice]()
    var defaultInputName: String?
    var dismissedCallPIDs: Set<pid_t> = []

    var capturesCallTrack = false
    var tapHealth: TapHealth = .inactive
    var micHealth: MicHealth = .healthy
    var isSuspendedForSleep = false
    var lowDiskWarning: String?
    var activeMicName = ""
    var liveStatus = ""
    var livePassages = [Passage]()
    private(set) var isScanningApps = false

    @ObservationIgnored private let callMonitor = CallMonitor()
    @ObservationIgnored private var recorder: Recorder?
    @ObservationIgnored private var liveTask: Task<Void, Never>?
    @ObservationIgnored private var isTerminating = false
    @ObservationIgnored private var prefixPassages = [Passage]()
    @ObservationIgnored private var startedCaptureConfig: (mode: AudioCaptureMode, appPID: pid_t?, micUID: String)?

    var didChangeCaptureConfigWhilePaused: Bool {
        guard isPaused, let started = startedCaptureConfig else { return false }
        if started.mode != captureMode { return true }
        if started.micUID != microphone { return true }
        if captureMode == .appAndMic && started.appPID != selection { return true }
        return false
    }

    @ObservationIgnored var onLivePassagesUpdated: ((URL, [Passage]) -> Void)?
    @ObservationIgnored var onUnexpectedStop: ((String) async -> Void)?
    @ObservationIgnored var onStatusMessage: ((String) -> Void)?

    var detectedCall: DetectedCall? { detectedCalls.first }
    var detectedCallPIDs: Set<pid_t> { Set(detectedCalls.map(\.pid)) }

    var activeCallBanner: DetectedCall? {
        guard !isRecording, !isBusyTransitioning else { return nil }
        return detectedCalls.first { $0.isConfirmedLive && !dismissedCallPIDs.contains($0.pid) }
    }

    init(autoStartMonitoring: Bool = true) {
        if autoStartMonitoring {
            startCallMonitoring()
        }
    }

    // MARK: - Recording Lifecycle

    func start(
        in folder: URL,
        initialPrompt: String = "",
        append: Bool = false,
        existingPassages: [Passage] = []
    ) async throws {
        guard !isRecording, !isBusyTransitioning, !isTerminating else { return }
        phase = .starting

        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            let message = "Allow microphone access in System Settings → Privacy & Security."
            phase = .failed(message)
            postAccessibilityAnnouncement("Microphone access is off in System Settings")
            throw CaptureError.message(message)
        }

        guard !isTerminating else {
            phase = .idle
            return
        }

        var createdSession: Recorder?
        do {
            let session = try Recorder(directory: folder) { [weak self] reason in
                Task { @MainActor [weak self] in
                    guard let self, self.activeRecordingFolder == folder else { return }
                    if let handler = self.onUnexpectedStop {
                        await handler(reason)
                    } else {
                        _ = await self.stop(reason: reason)
                    }
                }
            }
            session.onTelemetry = { [weak self] telemetry in
                Task { @MainActor [weak self] in
                    guard let self, self.activeRecordingFolder == folder else { return }
                    self.applyTelemetry(telemetry)
                }
            }
            createdSession = session
            recorder = session

            let device = microphone.isEmpty ? nil : microphone
            let existingDuration: Double
            switch captureMode {
            case .micOnly:
                capturesCallTrack = false
                existingDuration = try await session.startMicrophone(device, append: append)
            case .systemAndMic:
                capturesCallTrack = true
                existingDuration = try await session.startSystemAudio(microphone: device, append: append)
            case .appAndMic:
                capturesCallTrack = true
                let cachedTarget = apps.first { $0.pid == selection }
                if apps.isEmpty || cachedTarget == nil || NSRunningApplication(processIdentifier: cachedTarget!.pid) == nil {
                    await loadApps()
                }
                let targetApp = apps.first { $0.pid == selection }
                    ?? detectedCall.flatMap { det in apps.first { $0.pid == det.pid } }
                guard let targetApp else {
                    throw AudioCaptureError.targetAppMissing
                }
                existingDuration = try await session.startAppAudio(
                    pid: targetApp.pid,
                    bundleID: targetApp.bundleID,
                    microphone: device,
                    append: append
                )
            }

            if isTerminating {
                if recorder === session {
                    recorder = nil
                }
                _ = await session.stop()
                phase = .idle
                return
            }

            meters.reset()
            micHealth = .healthy
            isSuspendedForSleep = false
            lowDiskWarning = nil
            prefixPassages = append ? existingPassages : []
            livePassages = prefixPassages
            if activeMicName.isEmpty {
                activeMicName = resolvedInitialMicName()
            }
            tapHealth = capturesCallTrack ? .waitingForAudio : .inactive
            startedCaptureConfig = (captureMode, captureMode == .appAndMic ? selection : nil, microphone)
            phase = .recording(startedAt: Date.now.addingTimeInterval(-existingDuration), folder: folder)
            postAccessibilityAnnouncement(append ? "Recording resumed on \(activeMicName)" : "Recording started on \(activeMicName)")
            startLive(
                feed: session.liveFeed,
                folder: folder,
                initialPrompt: initialPrompt,
                timeOffsetSeconds: existingDuration
            )
        } catch {
            if let createdSession, recorder === createdSession {
                recorder = nil
            }
            phase = .failed(error.localizedDescription)
            throw error
        }
    }

    func pause() async {
        guard case .recording(let startedAt, let folder) = phase, let session = recorder else { return }
        let elapsed = max(0, Date.now.timeIntervalSince(startedAt))
        await session.pause()
        guard case .recording(_, let currentFolder) = phase, currentFolder == folder else { return }
        meters.reset()
        phase = .paused(elapsed: elapsed, folder: folder)
        liveStatus = "Paused"
        postAccessibilityAnnouncement("Recording paused")
    }

    func resume() async {
        guard case .paused(let elapsed, let folder) = phase, let session = recorder else { return }
        await session.resume()
        guard case .paused(_, let currentFolder) = phase, currentFolder == folder else { return }
        meters.reset()
        phase = .recording(startedAt: Date.now.addingTimeInterval(-elapsed), folder: folder)
        liveStatus = ""
        postAccessibilityAnnouncement("Recording resumed")
    }

    @discardableResult
    func stop(reason: String = "") async -> (folder: URL?, issues: [String], livePassages: [Passage]) {
        guard let session = recorder else {
            return (nil, reason.isEmpty ? [] : [reason], [])
        }
        let finishedFolder = activeRecordingFolder
        recorder = nil
        phase = .stopping

        let worker = liveTask
        worker?.cancel()
        liveTask = nil

        let rawIssues = await session.stop()
        let issues = ([reason] + rawIssues).filter { !$0.isEmpty }
        await worker?.value

        let capturedLive = livePassages.map {
            Passage(
                source: $0.source,
                seconds: $0.seconds,
                endSeconds: $0.endSeconds,
                text: $0.text,
                isVolatile: false
            )
        }

        meters.reset()
        tapHealth = .inactive
        micHealth = .healthy
        isSuspendedForSleep = false
        lowDiskWarning = nil
        activeMicName = ""
        liveStatus = ""
        prefixPassages = []
        livePassages = []
        startedCaptureConfig = nil
        phase = issues.isEmpty ? .idle : .failed(issues.joined(separator: " · "))
        postAccessibilityAnnouncement("Recording stopped")

        return (finishedFolder, issues, capturedLive)
    }

    /// Stops HAL `IOProc`s, drains ring buffers, patches CAF byte offset `56`, `fsync`s, and clears
    /// `SessionJournal.json` for `⌘Q` termination without starting post-meeting Whisper transcription.
    func stopForTermination() async {
        isTerminating = true
        defer { isTerminating = false }

        callMonitor.stop()

        let worker = liveTask
        worker?.cancel()
        liveTask = nil

        if let session = recorder {
            recorder = nil
            phase = .stopping
            let issues = await session.stop()
            if !issues.isEmpty {
                AppLog.lifecycle.warning("Recorder finalized on termination with \(issues.count, privacy: .public) issue(s)")
            }
        }

        meters.reset()
        tapHealth = .inactive
        micHealth = .healthy
        isSuspendedForSleep = false
        lowDiskWarning = nil
        activeMicName = ""
        liveStatus = ""
        prefixPassages = []
        livePassages = []
        startedCaptureConfig = nil
        phase = .idle
    }

    private func startLive(
        feed: LiveAudioFeed,
        folder: URL,
        initialPrompt: String,
        timeOffsetSeconds: Double
    ) {
        liveStatus = "Warming up Whisper…"
        liveTask = Task { [weak self] in
            do {
                let worker = LiveWhisper(
                    model: try Engines.whisperURL(Engines.whisper),
                    feed: feed,
                    initialPrompt: initialPrompt,
                    timeOffsetSeconds: timeOffsetSeconds
                )
                try await worker.warmUp()
                try Task.checkCancellation()
                guard let self, self.activeRecordingFolder == folder else { return }
                self.liveStatus = self.isPaused ? "Paused" : "Listening for speech…"

                while !Task.isCancelled {
                    if !self.isPaused, let snapshot = try await worker.read() {
                        try Task.checkCancellation()
                        guard self.activeRecordingFolder == folder else { break }
                        let merged = self.prefixPassages + snapshot
                        self.livePassages = merged
                        if !snapshot.isEmpty && !self.liveStatus.isEmpty {
                            self.liveStatus = ""
                        }
                        self.onLivePassagesUpdated?(folder, merged)
                    }
                    try await Task.sleep(for: .milliseconds(250))
                }
            } catch {
                if !Task.isCancelled, let self, self.activeRecordingFolder == folder {
                    self.liveStatus = "Live transcript paused. " + error.localizedDescription
                }
            }
        }
    }

    private func applyTelemetry(_ telemetry: AudioTelemetry) {
        meters.micLevel = telemetry.micLevel
        meters.callLevel = telemetry.callLevel
        if meters.micReceiving != telemetry.micReceiving {
            meters.micReceiving = telemetry.micReceiving
        }
        if meters.callReceiving != telemetry.callReceiving {
            meters.callReceiving = telemetry.callReceiving
        }
        if telemetry.micReceiving {
            meters.lastMicBuffer = .now
        }

        // Guard non-meter health properties with equality checks so @Observable never fires on steady ticks
        if capturesCallTrack != telemetry.capturesCallTrack {
            capturesCallTrack = telemetry.capturesCallTrack
        }
        if tapHealth != telemetry.tapHealth {
            tapHealth = telemetry.tapHealth
        }
        if micHealth != telemetry.micHealth {
            micHealth = telemetry.micHealth
            switch telemetry.micHealth {
            case .muted:
                postAccessibilityAnnouncement("Microphone is muted")
            case .permissionDenied:
                postAccessibilityAnnouncement("Microphone access is off in System Settings")
            case .silentHardware(let micName):
                postAccessibilityAnnouncement("No audio signal from \(micName)")
            case .healthy, .rebuilding, .suspendedForSleep:
                break
            }
        }
        if isSuspendedForSleep != telemetry.isSuspendedForSleep {
            isSuspendedForSleep = telemetry.isSuspendedForSleep
        }
        if lowDiskWarning != telemetry.lowDiskWarning {
            lowDiskWarning = telemetry.lowDiskWarning
        }
        if !telemetry.activeMicName.isEmpty && activeMicName != telemetry.activeMicName {
            let hadPrevious = !activeMicName.isEmpty
            activeMicName = telemetry.activeMicName
            if hadPrevious {
                postAccessibilityAnnouncement("Switched microphone to \(telemetry.activeMicName)")
            }
        }
    }

    private func resolvedInitialMicName() -> String {
        if !microphone.isEmpty, let match = inputDevices.first(where: { $0.uid == microphone }) {
            return match.name
        }
        if let defaultInputName, !defaultInputName.isEmpty {
            return defaultInputName
        }
        return inputDevices.first?.name ?? "Microphone"
    }

    func postAccessibilityAnnouncement(_ text: String) {
        guard let app = NSApp, !text.isEmpty else { return }
        NSAccessibility.post(
            element: app,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }

    // MARK: - Audio Environment & Call Detection

    func refreshCallDetection() {
        callMonitor.triggerRefresh()
    }

    func refreshDevices() {
        callMonitor.triggerRefresh()
    }

    func dismissCallBanner(for pid: pid_t) {
        dismissedCallPIDs.insert(pid)
    }

    func openSystemAudioSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
        ].compactMap(URL.init(string:))
        for url in urls {
            if NSWorkspace.shared.open(url) { return }
        }
    }

    func openMicrophoneSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
            "x-apple.systempreferences:com.apple.preference.security",
        ].compactMap(URL.init(string:))
        for url in urls {
            if NSWorkspace.shared.open(url) { return }
        }
    }

    func loadApps() async {
        isScanningApps = true
        defer { isScanningApps = false }

        let snapshot = await Task.detached(priority: .userInitiated) {
            CallDetector.snapshot()
        }.value
        applyEnvironmentSnapshot(snapshot)

        let myPID = ProcessInfo.processInfo.processIdentifier
        let detectedPIDs = detectedCallPIDs
        let audioPIDs = activeAudioPIDs
        apps = NSWorkspace.shared.runningApplications
            .filter { app in
                app.processIdentifier != myPID
                && CallDetector.isRegularUserApp(pid: app.processIdentifier)
                && !(app.localizedName ?? "").isEmpty
            }
            .map { app in
                RunningAppInfo(
                    pid: app.processIdentifier,
                    name: app.localizedName ?? "App",
                    bundleID: app.bundleIdentifier ?? ""
                )
            }
            .sorted { lhs, rhs in
                let lDet = detectedPIDs.contains(lhs.pid)
                let rDet = detectedPIDs.contains(rhs.pid)
                if lDet != rDet { return lDet }
                let lAud = audioPIDs.contains(lhs.pid)
                let rAud = audioPIDs.contains(rhs.pid)
                if lAud != rAud { return lAud }
                let lKnown = CallDetector.isCallOrBrowserApp(bundleID: lhs.bundleID)
                let rKnown = CallDetector.isCallOrBrowserApp(bundleID: rhs.bundleID)
                if lKnown != rKnown { return lKnown }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

        if let sel = selection, apps.contains(where: { $0.pid == sel }) {
            selection = sel
        } else if let detected = detectedCall, apps.contains(where: { $0.pid == detected.pid }) {
            selection = detected.pid
        } else {
            selection = apps.first?.pid
        }

        onStatusMessage?(apps.isEmpty ? "Open your meeting app, then refresh." : "")
    }

    private func startCallMonitoring() {
        callMonitor.onUpdate = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.applyEnvironmentSnapshot(snapshot)
            }
        }
        callMonitor.start()
    }

    private func applyEnvironmentSnapshot(_ snapshot: AudioEnvironmentSnapshot) {
        if detectedCalls != snapshot.detectedCalls {
            detectedCalls = snapshot.detectedCalls
        }
        if activeAudioPIDs != snapshot.activeAudioPIDs {
            activeAudioPIDs = snapshot.activeAudioPIDs
        }
        if inputDevices != snapshot.inputDevices {
            inputDevices = snapshot.inputDevices
        }
        if defaultInputName != snapshot.defaultInputName {
            defaultInputName = snapshot.defaultInputName
        }

        // Clear dismissed badges once a call ends so future calls from that app notify cleanly
        let activePIDs = Set(snapshot.detectedCalls.map(\.pid))
        let nextDismissed = dismissedCallPIDs.intersection(activePIDs)
        if dismissedCallPIDs != nextDismissed {
            dismissedCallPIDs = nextDismissed
        }

        // If user is in One-app mode and hasn't picked an app yet, auto-select a detected live call
        if captureMode == .appAndMic, selection == nil, let detected = detectedCall,
           apps.contains(where: { $0.pid == detected.pid }) {
            selection = detected.pid
        }
    }
}
