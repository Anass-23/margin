import SwiftUI
import AppKit
import OSLog

@MainActor
final class MarginAppDelegate: NSObject, NSApplicationDelegate {
    var store: NoteStore?
    var globalDictation: GlobalDictationController?
    private var hasRepliedToTerminate = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        globalDictation?.activate()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        NotificationCenter.default.post(name: .marginFlushPendingEdits, object: nil)
        globalDictation?.shutdown()
        guard let store else {
            WhisperEngine.shared.shutdownSync()
            return .terminateNow
        }
        store.flushSave()
        store.cancelProcessing()

        guard store.recording.isRecording || store.recording.isBusyTransitioning else {
            store.audioPlayer.stop()
            store.stopAsk()
            WhisperEngine.shared.shutdownSync()
            return .terminateNow
        }

        hasRepliedToTerminate = false
        let replyOnce: @MainActor () -> Void = { [weak self] in
            guard let self, !self.hasRepliedToTerminate else { return }
            self.hasRepliedToTerminate = true
            WhisperEngine.shared.shutdownSync()
            sender.reply(toApplicationShouldTerminate: true)
        }

        let timeoutTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.0))
            guard !Task.isCancelled else { return }
            AppLog.lifecycle.error("Termination audio finalization timed out after 2.0s; proceeding with quit")
            replyOnce()
        }

        Task { @MainActor in
            await store.stopAndFinalizeForTermination()
            timeoutTask.cancel()
            replyOnce()
        }

        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        globalDictation?.shutdown()
        WhisperEngine.shared.shutdownSync()
    }
}

@main
struct MarginApp: App {
    @NSApplicationDelegateAdaptor(MarginAppDelegate.self) private var appDelegate
    @State private var store: NoteStore
    @State private var stats = RuntimeViewModel()
    @State private var globalDictation: GlobalDictationController

    init() {
        Self.migrateLegacyDataIfNeeded()
        let initialStore = NoteStore()
        let dictation = GlobalDictationController(isMeetingRecordingActive: {
            initialStore.recording.isRecording && !initialStore.recording.isPaused
        })
        _store = State(initialValue: initialStore)
        _globalDictation = State(initialValue: dictation)
        appDelegate.store = initialStore
        appDelegate.globalDictation = dictation
    }

    var body: some Scene {
        Window("Margin", id: "notebook") {
            NotebookWindow(store: store, stats: stats)
                .task {
                    appDelegate.store = store
                    appDelegate.globalDictation = globalDictation
                    globalDictation.activate()
                    stats.startMonitoring()
                }
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1140, height: 740)
        MenuBarExtra {
            MenuContents(store: store, stats: stats, globalDictation: globalDictation)
        } label: {
            if store.recording.isRecording {
                Image(systemName: "record.circle.fill")
                    .accessibilityLabel("Margin, Recording active")
            } else if let img = Self.menuBarIcon() {
                Image(nsImage: img)
                    .accessibilityLabel("Margin")
            } else {
                Image(systemName: "waveform")
                    .accessibilityLabel("Margin")
            }
        }
    }

    private static func menuBarIcon() -> NSImage? {
        guard let url = Bundle.main.url(forResource: "menubar-icon@2x", withExtension: "png")
                ?? Bundle.main.url(forResource: "menubar-icon@1x", withExtension: "png"),
              let img = NSImage(contentsOf: url) else { return nil }
        img.size = NSSize(width: 18, height: 18)
        img.isTemplate = true
        return img
    }

    /// One-time migration from the legacy `PersonAI` Application Support folder to `Margin`.
    private static func migrateLegacyDataIfNeeded() {
        let fm = FileManager.default
        let legacy = URL.applicationSupportDirectory.appending(path: "PersonAI")
        let target = URL.applicationSupportDirectory.appending(path: "Margin")
        if fm.fileExists(atPath: legacy.path), !fm.fileExists(atPath: target.path) {
            try? fm.moveItem(at: legacy, to: target)
        }
    }
}

private struct MenuContents: View {
    let store: NoteStore
    let stats: RuntimeViewModel
    let globalDictation: GlobalDictationController
    @Environment(\.openWindow) var openWindow

    var body: some View {
        Button("Open meeting notebook") {
            openWindow(id: "notebook")
            NSApp.activate(ignoringOtherApps: true)
        }
        if store.recording.isRecording {
            Button(store.recording.isPaused ? "Resume recording" : "Pause recording") {
                Task { await store.togglePauseRecording() }
            }
            .disabled(store.recording.isBusyTransitioning)

            Button("End recording") {
                Task { await store.stopRecording() }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(store.recording.isBusyTransitioning)
        } else if let call = store.recording.activeCallBanner {
            Button("Record \(call.displayLabel) call") {
                openWindow(id: "notebook")
                NSApp.activate(ignoringOtherApps: true)
                Task { await store.recordDetectedCall(call) }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(store.isBusy)
        } else if store.hasAudio {
            Button("Continue recording") {
                openWindow(id: "notebook")
                NSApp.activate(ignoringOtherApps: true)
                Task { await store.continueRecording() }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(store.isBusy)
        } else {
            Button("Start recording") {
                openWindow(id: "notebook")
                NSApp.activate(ignoringOtherApps: true)
                Task { await store.startRecording() }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(store.isBusy)
        }
        Divider()
        if globalDictation.isEnabled {
            Button(globalDictation.isActive ? "Stop dictating" : "Dictate anywhere (\(globalDictation.hotkey.label))") {
                globalDictation.toggleFromMenu()
            }
            .disabled(store.recording.isRecording && !store.recording.isPaused)
        } else {
            Button("Enable Dictate Anywhere") {
                globalDictation.isEnabled = true
                if !AccessibilityPermission.isTrusted {
                    AccessibilityPermission.requestPrompt()
                }
            }
        }
        Divider()
        if let s = stats.latest {
            let gpuText = s.gpu.map { String(format: "%.0f%%", $0) } ?? "—"
            let cpuText = s.systemCPU.map { String(format: "%.0f%%", $0) } ?? "—"
            Text("GPU \(gpuText) · CPU \(cpuText)")
        }
        Text(stats.connected ? "Ollama connected" : "Ollama offline")
    }
}
