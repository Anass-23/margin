import AppKit
import ApplicationServices
import Foundation
import OSLog

/// Helpers for checking and requesting macOS Accessibility permission needed to paste into other apps.
enum AccessibilityPermission {
    static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Shows the native macOS Accessibility prompt so the user can toggle Margin on.
    @MainActor
    static func requestPrompt() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    @MainActor
    static func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}

/// Pure, unit-testable state machine for hybrid push-to-talk + hands-free tap-toggle dictation hotkeys.
///
/// - **Hold >= 300 ms, then release:** Push-to-talk (stops & transcribes on release).
/// - **Quick tap (< 300 ms):** Enters hands-free mode; a second tap stops & transcribes.
/// - **Escape while active:** Cancels dictation without pasting.
struct HotkeyTriggerLogic: Sendable, Equatable {
    enum Action: Equatable, Sendable {
        case none
        case start
        case stop
        case cancel
    }

    static let defaultHoldThreshold: TimeInterval = 0.30

    private(set) var isRecording = false
    private(set) var isHandsFree = false
    private(set) var keyIsDown = false
    private(set) var pressedAt: TimeInterval?

    let holdThreshold: TimeInterval

    init(holdThreshold: TimeInterval = HotkeyTriggerLogic.defaultHoldThreshold) {
        self.holdThreshold = holdThreshold
    }

    mutating func handleKeyDown(at timestamp: TimeInterval) -> Action {
        guard !keyIsDown else { return .none }
        keyIsDown = true
        pressedAt = timestamp

        if isRecording {
            // Second tap while in hands-free mode stops dictation immediately.
            isRecording = false
            isHandsFree = false
            return .stop
        } else {
            isRecording = true
            isHandsFree = false
            return .start
        }
    }

    mutating func handleKeyUp(at timestamp: TimeInterval) -> Action {
        guard keyIsDown else { return .none }
        keyIsDown = false
        let elapsed = pressedAt.map { max(0, timestamp - $0) } ?? 0
        pressedAt = nil

        guard isRecording else { return .none }

        if elapsed >= holdThreshold {
            // Held long enough: push-to-talk release finishes dictation.
            isRecording = false
            isHandsFree = false
            return .stop
        } else {
            // Quick tap: stay active in hands-free toggle mode until tapped again.
            isHandsFree = true
            return .none
        }
    }

    mutating func handleEscape() -> Action {
        guard isRecording else { return .none }
        isRecording = false
        isHandsFree = false
        keyIsDown = false
        pressedAt = nil
        return .cancel
    }

    mutating func resetExternalStop() {
        isRecording = false
        isHandsFree = false
        keyIsDown = false
        pressedAt = nil
    }
}

/// Global + local macOS keyboard monitor that triggers Dictate Anywhere from any application.
@MainActor
final class GlobalHotkeyMonitor {
    var hotkey: DictationHotkey {
        didSet {
            if oldValue != hotkey {
                logic.resetExternalStop()
            }
        }
    }

    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?

    private var logic = HotkeyTriggerLogic()
    private var globalMonitor: Any?
    private var localMonitor: Any?

    init(hotkey: DictationHotkey = .rightOption) {
        self.hotkey = hotkey
    }

    var isRunning: Bool {
        globalMonitor != nil || localMonitor != nil
    }

    func start() {
        guard !isRunning else { return }

        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            Task { @MainActor [weak self] in
                _ = self?.process(event: event, isLocal: false)
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self else { return event }
            let consumed = self.process(event: event, isLocal: true)
            return consumed ? nil : event
        }
    }

    func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        logic.resetExternalStop()
    }

    func notifyStoppedExternally() {
        logic.resetExternalStop()
    }

    /// Returns `true` if the local event should be consumed so it doesn't type into Margin.
    private func process(event: NSEvent, isLocal: Bool) -> Bool {
        let now = event.timestamp

        // Escape cancels an active dictation from anywhere
        if event.type == .keyDown, event.keyCode == 53, logic.isRecording {
            let action = logic.handleEscape()
            dispatch(action)
            return isLocal
        }

        switch hotkey {
        case .rightOption:
            guard event.type == .flagsChanged, event.keyCode == hotkey.keyCode else { return false }
            let optionDown = event.modifierFlags.contains(.option)
            // Ignore chords when Command, Control, or Shift are also held
            let extraModifiers = event.modifierFlags.intersection([.command, .control, .shift])
            if optionDown && extraModifiers.isEmpty {
                dispatch(logic.handleKeyDown(at: now))
            } else if !optionDown {
                dispatch(logic.handleKeyUp(at: now))
            }
            return false

        case .globeFn:
            guard event.type == .flagsChanged, event.keyCode == hotkey.keyCode else { return false }
            let fnDown = event.modifierFlags.contains(.function)
            let extraModifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if fnDown && extraModifiers.isEmpty {
                dispatch(logic.handleKeyDown(at: now))
            } else if !fnDown {
                dispatch(logic.handleKeyUp(at: now))
            }
            return false

        case .optionSpace:
            return handleComboKey(event: event, requiredFlag: .option, forbiddenFlags: [.command, .control, .shift], isLocal: isLocal)

        case .controlSpace:
            return handleComboKey(event: event, requiredFlag: .control, forbiddenFlags: [.command, .option, .shift], isLocal: isLocal)
        }
    }

    private func handleComboKey(
        event: NSEvent,
        requiredFlag: NSEvent.ModifierFlags,
        forbiddenFlags: NSEvent.ModifierFlags,
        isLocal: Bool
    ) -> Bool {
        let now = event.timestamp
        if event.type == .keyDown, event.keyCode == hotkey.keyCode, !event.isARepeat {
            let flags = event.modifierFlags
            guard flags.contains(requiredFlag), flags.intersection(forbiddenFlags).isEmpty else {
                return false
            }
            dispatch(logic.handleKeyDown(at: now))
            return isLocal
        }
        if event.type == .keyUp, event.keyCode == hotkey.keyCode, logic.keyIsDown {
            dispatch(logic.handleKeyUp(at: now))
            return isLocal
        }
        return false
    }

    private func dispatch(_ action: HotkeyTriggerLogic.Action) {
        switch action {
        case .none: break
        case .start: onStart?()
        case .stop: onStop?()
        case .cancel: onCancel?()
        }
    }
}

/// Inserts transcribed text into whichever macOS app currently holds keyboard focus by writing to
/// the pasteboard, sending a synthetic `⌘V`, and optionally restoring the user's original clipboard.
enum TextPasteInjector {
    enum Result: Equatable, Sendable {
        case pasted
        case copiedOnlyNeedsAccessibility
    }

    /// Snapshot of plain-text / typed pasteboard items so we can restore the user's clipboard cleanly.
    private struct ClipboardSnapshot {
        let items: [[NSPasteboard.PasteboardType: Data]]

        static func capture(from pb: NSPasteboard) -> ClipboardSnapshot {
            let rawItems = pb.pasteboardItems ?? []
            let saved: [[NSPasteboard.PasteboardType: Data]] = rawItems.compactMap { item in
                var dict: [NSPasteboard.PasteboardType: Data] = [:]
                for type in item.types {
                    if let data = item.data(forType: type) {
                        dict[type] = data
                    }
                }
                return dict.isEmpty ? nil : dict
            }
            return ClipboardSnapshot(items: saved)
        }

        func restore(to pb: NSPasteboard) {
            pb.clearContents()
            guard !items.isEmpty else { return }
            let restoredItems: [NSPasteboardItem] = items.map { dict in
                let pbItem = NSPasteboardItem()
                for (type, data) in dict {
                    pbItem.setData(data, forType: type)
                }
                return pbItem
            }
            pb.writeObjects(restoredItems)
        }
    }

    @MainActor
    static func insert(_ text: String, restoreClipboard: Bool) -> Result {
        let pb = NSPasteboard.general
        let snapshot = restoreClipboard ? ClipboardSnapshot.capture(from: pb) : nil

        pb.clearContents()
        pb.setString(text, forType: .string)
        let writtenChangeCount = pb.changeCount

        guard AccessibilityPermission.isTrusted else {
            return .copiedOnlyNeedsAccessibility
        }

        postCommandV()

        if let snapshot {
            Task { @MainActor in
                // Give Electron/browser apps (Gmail, Slack, VS Code) time to read the pasteboard.
                try? await Task.sleep(for: .milliseconds(260))
                if pb.changeCount == writtenChangeCount {
                    snapshot.restore(to: pb)
                }
            }
        }
        return .pasted
    }

    private static func postCommandV() {
        let keyCodeV: CGKeyCode = 9 // kVK_ANSI_V
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCodeV, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCodeV, keyDown: false)
        else { return }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cgAnnotatedSessionEventTap)
        keyUp.post(tap: .cgAnnotatedSessionEventTap)
    }
}

/// Optional fast local Ollama cleanup pass for dictated text (removes filler words & fixes punctuation).
enum DictationPolisher {
    static let defaultTimeoutSeconds: Double = 6.0

    static func systemPrompt(vocabulary: [String]) -> String {
        var lines = [
            "You clean up raw voice dictation into crisp, natural written text ready to paste into an email, chat message, or document.",
            "Rules:",
            "- Remove filler words (um, uh, ah, like, you know) and false starts or self-corrections.",
            "- Fix punctuation, capitalization, and spacing naturally.",
            "- Preserve the speaker's exact meaning, tone, and language (do not translate).",
            "- Output ONLY the cleaned text with no surrounding quotes, no preamble, and no explanation."
        ]
        if let glossary = VocabularyPromptBuilder.ollamaGlossarySection(terms: vocabulary) {
            lines.append("- \(glossary)")
        }
        return lines.joined(separator: "\n")
    }

    /// Cleans up common LLM wrapper artifacts (e.g. accidental surrounding quotes) while never returning empty for non-empty input.
    static func sanitizeModelOutput(_ raw: String, fallback: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count >= 2,
           ((cleaned.hasPrefix("\"") && cleaned.hasSuffix("\"")) ||
            (cleaned.hasPrefix("“") && cleaned.hasSuffix("”"))) {
            cleaned = String(cleaned.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned.isEmpty ? fallback : cleaned
    }

    /// Runs a quick local Ollama cleanup pass, gracefully falling back to `rawText` if Ollama is offline or times out.
    static func polish(
        _ rawText: String,
        vocabulary: [String],
        client: OllamaClient = .shared,
        model: String? = nil,
        timeoutSeconds: Double = defaultTimeoutSeconds
    ) async -> String {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let targetModel = model ?? Engines.ollama
        let sys = systemPrompt(vocabulary: vocabulary)

        return await withTaskGroup(of: String?.self) { group in
            group.addTask {
                do {
                    let result = try await client.streamGenerate(
                        model: targetModel,
                        system: sys,
                        prompt: trimmed,
                        numCtx: 2048
                    )
                    return sanitizeModelOutput(result, fallback: trimmed)
                } catch {
                    AppLog.ollama.debug("Dictation polish skipped (falling back to raw Whisper): \(error.localizedDescription, privacy: .public)")
                    return nil
                }
            }

            group.addTask {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                return nil
            }

            if let first = await group.next() {
                group.cancelAll()
                return first ?? trimmed
            }
            return trimmed
        }
    }
}
