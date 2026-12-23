import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
}

enum ChatLayout: String, CaseIterable, Identifiable, Sendable {
    case sidebar = "Side panel"
    case fullChat = "Full chat"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .sidebar: return "sidebar.right"
        case .fullChat: return "bubble.left.and.bubble.right"
        }
    }
}

enum PlaybackMode: String, CaseIterable, Identifiable, Sendable {
    case exact = "Exact"
    case tenSeconds = "10s"
    case fifteenSeconds = "15s"
    case continuous = "Continuous"

    var id: String { rawValue }
}

enum AudioCaptureMode: String, CaseIterable, Identifiable, Sendable {
    case systemAndMic = "System + Mic"
    case appAndMic = "One app"
    case micOnly = "Mic only"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .systemAndMic: return "Meeting"
        case .appAndMic: return "Focused"
        case .micOnly: return "Solo"
        }
    }

    var icon: String {
        switch self {
        case .systemAndMic: return "waveform"
        case .appAndMic: return "macwindow"
        case .micOnly: return "mic"
        }
    }

    var subtitle: String {
        switch self {
        case .systemAndMic: return "Captures any call (Meet, Teams, Zoom, Discord, Safari) alongside your mic."
        case .appAndMic: return "Isolates audio from one chosen app alongside your mic."
        case .micOnly: return "Records only your microphone. Ideal for in-person or voice notes."
        }
    }
}


enum RuntimeTab: String, CaseIterable, Identifiable, Sendable {
    case general = "General"
    case system = "System"
    case whisper = "Whisper"
    case ollama = "Ollama"
    var id: String { rawValue }
}

enum DictationHotkey: String, CaseIterable, Identifiable, Sendable {
    case rightOption = "rightOption"
    case globeFn = "globeFn"
    case optionSpace = "optionSpace"
    case controlSpace = "controlSpace"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .rightOption: return "Right ⌥"
        case .globeFn: return "Fn"
        case .optionSpace: return "⌥ Space"
        case .controlSpace: return "⌃ Space"
        }
    }

    var isModifierOnly: Bool {
        switch self {
        case .rightOption, .globeFn: return true
        case .optionSpace, .controlSpace: return false
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .rightOption: return 61  // kVK_RightOption
        case .globeFn: return 63      // kVK_Function
        case .optionSpace, .controlSpace: return 49 // kVK_Space
        }
    }
}

enum DictationCleanupMode: String, CaseIterable, Identifiable, Sendable {
    case instant = "instant"
    case polished = "polished"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .instant: return "Instant (Whisper)"
        case .polished: return "Polished (Ollama)"
        }
    }

    var subtitle: String {
        switch self {
        case .instant: return "Pastes raw Whisper output in ~200 ms using your Personal vocabulary."
        case .polished: return "Strips filler words and fixes punctuation locally with Ollama (falls back to Whisper if offline)."
        }
    }
}

struct PaletteItem: Identifiable {
    enum Kind {
        case command(icon: String, shortcut: String?)
        case whisper
        case ollama
        case note(subtitle: String)
    }

    let id: String
    let title: String
    let section: String
    let kind: Kind
    let action: () -> Void
}

