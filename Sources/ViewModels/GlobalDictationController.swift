@preconcurrency import AVFoundation
import Foundation
import Observation
import OSLog

extension Notification.Name {
    static let marginDictationSettingsChanged = Notification.Name("MarginDictationSettingsChanged")
}

/// Coordinates Wispr Flow-style global voice dictation ("Dictate Anywhere") across any macOS app.
///
/// Reuses Margin's `DictationCaptureSession`, warm `WhisperEngine.shared` Metal context,
/// `VocabularyPromptBuilder.globalTerms`, optional local `DictationPolisher` (Ollama),
/// and `TextPasteInjector` while presenting a non-activating floating HUD capsule.
@Observable
@MainActor
final class GlobalDictationController {
    enum State: Equatable {
        case idle
        case listening
        case transcribing
        case polishing
        case completed(message: String)
        case error(message: String)
    }

    static let enabledKey = "dictateAnywhereEnabled"
    static let hotkeyKey = "dictateAnywhereHotkey"
    static let cleanupModeKey = "dictateAnywhereCleanupMode"
    static let restoreClipboardKey = "dictateAnywhereRestoreClipboard"

    var state: State = .idle
    var elapsedSeconds: TimeInterval = 0
    var level: Float = 0
    var levelHistory: [Float] = Array(repeating: 0.10, count: 14)
    var lastDictatedText: String = ""
    var accessibilityGranted: Bool = AccessibilityPermission.isTrusted

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            syncMonitorState()
        }
    }

    var hotkey: DictationHotkey {
        didSet {
            UserDefaults.standard.set(hotkey.rawValue, forKey: Self.hotkeyKey)
            monitor.hotkey = hotkey
        }
    }

    var cleanupMode: DictationCleanupMode {
        didSet {
            UserDefaults.standard.set(cleanupMode.rawValue, forKey: Self.cleanupModeKey)
        }
    }

    var restoreClipboard: Bool {
        didSet {
            UserDefaults.standard.set(restoreClipboard, forKey: Self.restoreClipboardKey)
        }
    }

    var isActive: Bool {
        switch state {
        case .listening, .transcribing, .polishing: return true
        case .idle, .completed, .error: return false
        }
    }

    var formattedElapsed: String {
        let total = max(0, Int(elapsedSeconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private let monitor: GlobalHotkeyMonitor
    private let isMeetingRecordingActive: () -> Bool
    private var hudPanel: DictationHUDPanel?
    private var captureSession: DictationCaptureSession?
    private var activeModelURL: URL?
    private var startedAt: Date?
    private var timerTask: Task<Void, Never>?
    private var decodeTask: Task<Void, Never>?
    private var dismissTask: Task<Void, Never>?
    private var settingsObserver: NSObjectProtocol?
    private var isActivated = false

    init(isMeetingRecordingActive: @escaping () -> Bool = { false }) {
        let defaults = UserDefaults.standard
        let savedEnabled = defaults.bool(forKey: Self.enabledKey)
        let savedHotkey = DictationHotkey(rawValue: defaults.string(forKey: Self.hotkeyKey) ?? "") ?? .rightOption
        let savedCleanup = DictationCleanupMode(rawValue: defaults.string(forKey: Self.cleanupModeKey) ?? "") ?? .instant
        let savedRestore = defaults.object(forKey: Self.restoreClipboardKey) as? Bool ?? true

        self.isEnabled = savedEnabled
        self.hotkey = savedHotkey
        self.cleanupMode = savedCleanup
        self.restoreClipboard = savedRestore
        self.isMeetingRecordingActive = isMeetingRecordingActive
        self.monitor = GlobalHotkeyMonitor(hotkey: savedHotkey)

        self.monitor.onStart = { [weak self] in
            self?.startDictation()
        }
        self.monitor.onStop = { [weak self] in
            self?.finishDictation()
        }
        self.monitor.onCancel = { [weak self] in
            self?.cancelDictation()
        }
    }

    /// Starts event monitoring after `NSApplication` has finished launching.
    /// Registering `NSEvent` monitors during `App.init()` (before `NSApplicationMain`) can break
    /// AppKit event routing on macOS.
    func activate() {
        guard !isActivated else { return }
        isActivated = true
        refreshAccessibilityStatus()
        syncMonitorState()

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .marginDictationSettingsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncFromDefaults()
            }
        }
    }

    func refreshAccessibilityStatus() {
        accessibilityGranted = AccessibilityPermission.isTrusted
    }

    func syncFromDefaults() {
        let defaults = UserDefaults.standard
        let nextEnabled = defaults.bool(forKey: Self.enabledKey)
        let nextHotkey = DictationHotkey(rawValue: defaults.string(forKey: Self.hotkeyKey) ?? "") ?? .rightOption
        let nextCleanup = DictationCleanupMode(rawValue: defaults.string(forKey: Self.cleanupModeKey) ?? "") ?? .instant
        let nextRestore = defaults.object(forKey: Self.restoreClipboardKey) as? Bool ?? true

        if isEnabled != nextEnabled { isEnabled = nextEnabled }
        if hotkey != nextHotkey { hotkey = nextHotkey }
        if cleanupMode != nextCleanup { cleanupMode = nextCleanup }
        if restoreClipboard != nextRestore { restoreClipboard = nextRestore }
        refreshAccessibilityStatus()
    }

    func toggleFromMenu() {
        switch state {
        case .idle, .completed, .error:
            startDictation()
        case .listening:
            finishDictation()
        case .transcribing, .polishing:
            cancelDictation()
        }
    }

    func startDictation() {
        guard state == .idle || isTransientToast(state) else { return }
        dismissTask?.cancel()
        dismissTask = nil

        if isMeetingRecordingActive() {
            monitor.notifyStoppedExternally()
            showTransientError("Finish or pause meeting recording first.")
            return
        }

        let resolvedModel: URL
        do {
            resolvedModel = try Engines.whisperURL(Engines.whisper)
        } catch {
            monitor.notifyStoppedExternally()
            showTransientError("Download a Whisper model in Settings → Speech.")
            return
        }

        activeModelURL = resolvedModel
        refreshAccessibilityStatus()

        Task {
            let authorized = await requestMicPermission()
            guard authorized else {
                self.monitor.notifyStoppedExternally()
                self.showTransientError("Enable Microphone access in System Settings.")
                return
            }
            self.beginCapture(modelURL: resolvedModel)
        }
    }

    func finishDictation() {
        guard state == .listening else { return }
        timerTask?.cancel()
        timerTask = nil
        monitor.notifyStoppedExternally()

        let session = captureSession
        captureSession = nil
        let targetModel = activeModelURL
        let mode = cleanupMode
        let shouldRestore = restoreClipboard
        let vocabTerms = VocabularyPromptBuilder.globalTerms
        let initialPrompt = VocabularyPromptBuilder.whisperInitialPrompt(
            project: [],
            global: vocabTerms,
            meetingTitle: ""
        )

        state = .transcribing
        ensureHUD().show(controller: self)

        decodeTask?.cancel()
        decodeTask = Task {
            let samples: [Float] = await Task.detached(priority: .userInitiated) {
                session?.stopAndDrain() ?? []
            }.value

            guard !Task.isCancelled else { return }

            guard let targetModel, samples.count >= Int(LiveAudioFeed.sampleRate * 0.18) else {
                self.hideAndReset()
                return
            }

            do {
                let rawTranscript = try await Self.decodeUtterance(
                    samples: samples,
                    modelURL: targetModel,
                    prompt: initialPrompt
                )
                guard !Task.isCancelled else { return }

                let trimmedRaw = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedRaw.isEmpty else {
                    self.hideAndReset()
                    return
                }

                let finalText: String
                if mode == .polished {
                    self.state = .polishing
                    finalText = await DictationPolisher.polish(trimmedRaw, vocabulary: vocabTerms)
                } else {
                    finalText = trimmedRaw
                }

                guard !Task.isCancelled else { return }
                self.lastDictatedText = finalText

                let pasteResult = TextPasteInjector.insert(finalText, restoreClipboard: shouldRestore)
                self.refreshAccessibilityStatus()

                switch pasteResult {
                case .pasted:
                    self.showTransientCompletion("Inserted")
                case .copiedOnlyNeedsAccessibility:
                    self.showTransientCompletion("Copied (enable Accessibility to auto-paste)")
                }
            } catch is CancellationError {
                self.hideAndReset()
            } catch {
                AppLog.whisper.error("Global dictation decode failed: \(error.localizedDescription, privacy: .public)")
                self.showTransientError("Transcription failed.")
            }
        }
    }

    func cancelDictation() {
        timerTask?.cancel()
        timerTask = nil
        decodeTask?.cancel()
        decodeTask = nil
        dismissTask?.cancel()
        dismissTask = nil
        monitor.notifyStoppedExternally()

        let session = captureSession
        captureSession = nil
        if let session {
            Task.detached(priority: .utility) {
                _ = session.stopAndDrain()
            }
        }
        hideAndReset()
    }

    func shutdown() {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
            self.settingsObserver = nil
        }
        monitor.stop()
        cancelDictation()
        hudPanel?.close()
        hudPanel = nil
    }

    // MARK: - Private

    private func syncMonitorState() {
        guard isActivated else { return }
        if isEnabled {
            monitor.hotkey = hotkey
            monitor.start()
        } else {
            monitor.stop()
            if isActive {
                cancelDictation()
            }
        }
    }

    private func beginCapture(modelURL: URL) {
        let preferredUID = UserDefaults.standard.string(forKey: "preferredMicUID")
        let capture = DictationCaptureSession(
            onLevel: { [weak self] lvl in
                Task { @MainActor [weak self] in
                    guard let self, self.state == .listening else { return }
                    self.level = lvl
                    self.levelHistory.removeFirst()
                    self.levelHistory.append(max(0.10, lvl))
                }
            },
            onError: { [weak self] msg in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.showTransientError(msg)
                }
            }
        )

        do {
            try capture.start(preferredDeviceUID: preferredUID)
        } catch {
            monitor.notifyStoppedExternally()
            showTransientError("Could not start microphone.")
            return
        }

        captureSession = capture
        startedAt = Date()
        elapsedSeconds = 0
        level = 0
        levelHistory = Array(repeating: 0.10, count: 14)
        state = .listening

        ensureHUD().show(controller: self)

        // Warm up Whisper context on Metal while the user is speaking so release feels instant.
        Task {
            try? await WhisperEngine.shared.warmUp(model: modelURL)
        }

        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.state == .listening, let started = self.startedAt else { break }
                self.elapsedSeconds = Date().timeIntervalSince(started)
                if self.elapsedSeconds >= Double(DictationCaptureSession.maxSeconds) {
                    self.finishDictation()
                    break
                }
            }
        }
    }

    private func ensureHUD() -> DictationHUDPanel {
        if let hudPanel { return hudPanel }
        let panel = DictationHUDPanel()
        self.hudPanel = panel
        return panel
    }

    private func showTransientCompletion(_ message: String) {
        state = .completed(message: message)
        ensureHUD().show(controller: self)
        scheduleDismiss(after: 1.2)
    }

    private func showTransientError(_ message: String) {
        state = .error(message: message)
        ensureHUD().show(controller: self)
        scheduleDismiss(after: 2.4)
    }

    private func scheduleDismiss(after seconds: Double) {
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.hideAndReset()
        }
    }

    private func hideAndReset() {
        state = .idle
        elapsedSeconds = 0
        level = 0
        levelHistory = Array(repeating: 0.10, count: 14)
        startedAt = nil
        hudPanel?.hideAnimated()
    }

    private func isTransientToast(_ state: State) -> Bool {
        switch state {
        case .completed, .error: return true
        default: return false
        }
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

    private static func decodeUtterance(
        samples: [Float],
        modelURL: URL,
        prompt: String
    ) async throws -> String {
        let regions = SpeechActivityDetector.speechRegions(in: samples, trackName: "Microphone")
        if regions.isEmpty {
            guard SpeechActivityDetector.hasActiveSpeech(in: samples, trackName: "Microphone") else {
                return ""
            }
            let maxWindow = Int(LiveAudioFeed.sampleRate * 28.0)
            let slice = samples.count > maxWindow ? Array(samples.suffix(maxWindow)) : samples
            let raw = try await WhisperEngine.shared.decode(model: modelURL, samples: slice, prompt: prompt)
            return ComposerDictationController.cleanSegments(raw, samples: slice)
        }

        var parts = [String]()
        for region in regions {
            try Task.checkCancellation()
            let lo = max(0, min(samples.count, region.startSample))
            let hi = max(lo, min(samples.count, region.endSample))
            guard hi - lo >= Int(LiveAudioFeed.sampleRate * 0.15) else { continue }
            let slice = Array(samples[lo..<hi])
            let raw = try await WhisperEngine.shared.decode(model: modelURL, samples: slice, prompt: prompt)
            let cleaned = ComposerDictationController.cleanSegments(raw, samples: slice)
            if !cleaned.isEmpty {
                parts.append(cleaned)
            }
        }
        return parts.joined(separator: " ")
    }
}
