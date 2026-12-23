import SwiftUI
import Charts
import AppKit
import AVFoundation

// MARK: - Unified Settings Section Enum

enum SettingsPane: String, CaseIterable, Identifiable, Sendable {
    case general = "General"
    case audio = "Audio & Privacy"
    case speech = "Speech"
    case intelligence = "Intelligence"
    case hardware = "Hardware & Storage"
    case about = "About"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .general: return "Appearance, playback behavior, and launch preferences"
        case .audio: return "Capture mode, microphone input, and macOS permissions"
        case .speech: return "Local Metal Whisper models for live and post-meeting transcription"
        case .intelligence: return "Local Ollama models for summaries, follow-ups, and Ask Margin"
        case .hardware: return "Live Apple Silicon GPU, CPU, unified memory, and local storage"
        case .about: return "Privacy guarantee, keyboard shortcuts, and open-source info"
        }
    }

    var icon: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .audio: return "waveform"
        case .speech: return "mic.fill"
        case .intelligence: return "sparkles"
        case .hardware: return "cpu"
        case .about: return "info.circle.fill"
        }
    }

    var badgeColor: Color {
        switch self {
        case .general: return Theme.pillBlue
        case .audio: return Theme.crimson
        case .speech: return Theme.rose
        case .intelligence: return Theme.pillIndigo
        case .hardware: return Theme.pillGreen
        case .about: return Color(red: 0.45, green: 0.48, blue: 0.54)
        }
    }

    static func from(_ tab: RuntimeTab) -> SettingsPane {
        switch tab {
        case .general: return .general
        case .system: return .hardware
        case .whisper: return .speech
        case .ollama: return .intelligence
        }
    }
}

// MARK: - Hardware Recommendation Advisor Banner

struct SettingsHardwareAdvisorBanner: View {
    let tierTitle: String
    let gpuBudget: String
    let guidance: String
    var accent: Color = Theme.pillIndigo

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: "cpu.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 26, height: 26)
                .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(tierTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text("·")
                        .foregroundStyle(Theme.subtle)
                    Text(gpuBudget)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                }
                Text(guidance)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Theme.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
    }
}

// MARK: - Background Local Storage Scanner

struct SettingsStorageBreakdown: Sendable, Equatable {
    var meetingsBytes: Int64 = 0
    var modelsBytes: Int64 = 0
    var meetingCount: Int = 0
    var freeBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var scanned: Bool = false

    var marginTotalBytes: Int64 { meetingsBytes + modelsBytes }

    var estimatedHoursRemaining: Int {
        guard freeBytes > 0 else { return 0 }
        // Dual-track 48 kHz mono Float32 CAF ≈ 1.38 GB/hour
        return Int(Double(freeBytes) / (1.38 * 1_000_000_000))
    }

    nonisolated static func scan(meetingsURL: URL, modelsURL: URL) -> SettingsStorageBreakdown {
        let meetingsSize = directorySize(at: meetingsURL)
        let modelsSize = directorySize(at: modelsURL)
        let count = (try? FileManager.default.contentsOfDirectory(
            at: meetingsURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        ).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }.count) ?? 0

        let free = SystemMetrics.freeDiskBytes(for: meetingsURL) ?? 0
        let total = (try? meetingsURL.resourceValues(forKeys: [.volumeTotalCapacityKey]).volumeTotalCapacity).map(Int64.init) ?? 0

        return SettingsStorageBreakdown(
            meetingsBytes: meetingsSize,
            modelsBytes: modelsSize,
            meetingCount: count,
            freeBytes: free,
            totalBytes: total,
            scanned: true
        )
    }

    nonisolated private static func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
              let enumerator = fm.enumerator(
                  at: url,
                  includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                  options: [.skipsHiddenFiles]
              ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }
}

// MARK: - Formatting & Ratings Helpers

enum SettingsFormat {
    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, n), countStyle: .file)
    }

    static func memoryBytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, n), countStyle: .memory)
    }

    static func whisperRatings(for id: String) -> (speed: Int, accuracy: Int) {
        switch id {
        case "ggml-tiny.bin": return (5, 2)
        case "ggml-base.bin": return (5, 3)
        case "ggml-small.bin": return (4, 3)
        case "ggml-medium.bin": return (3, 4)
        case "ggml-large-v3-turbo.bin": return (4, 5)
        case "ggml-large-v3.bin": return (2, 5)
        default: return (3, 4)
        }
    }

    static var appVersionString: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        if let build, !build.isEmpty, build != version {
            return "Version \(version) Beta (\(build))"
        }
        return "Version \(version) Beta"
    }
}

// MARK: - Apple System Settings Icon Squircle

struct SettingsIconBadge: View {
    let icon: String
    let color: Color
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(color.gradient)
                .frame(width: size, height: size)
            Image(systemName: icon)
                .font(.system(size: size * 0.50, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

// MARK: - Grouped Inset Card & Row Primitives

struct SettingsCard<Content: View>: View {
    var title: String? = nil
    var trailingHeader: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                HStack {
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                    Spacer()
                    if let trailingHeader {
                        Text(trailingHeader)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.subtle)
                    }
                }
                .padding(.horizontal, 4)
            }

            VStack(spacing: 0) {
                content()
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(Theme.border, lineWidth: 1)
            )
        }
    }
}

struct SettingsCardDivider: View {
    var inset: CGFloat = 14
    var body: some View {
        Rectangle()
            .fill(Theme.border)
            .frame(height: 1)
            .padding(.leading, inset)
    }
}

// MARK: - Iconic Miniature Appearance Preview Cards (Light / Dark / Auto)

struct AppearancePreviewSelector: View {
    @Binding var selection: String
    var compact: Bool = false

    var body: some View {
        HStack(spacing: compact ? 8 : 12) {
            ForEach(AppAppearance.allCases) { mode in
                let active = selection == mode.rawValue
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        selection = mode.rawValue
                    }
                } label: {
                    VStack(spacing: compact ? 5 : 7) {
                        miniWindowThumbnail(for: mode)
                            .frame(height: compact ? 46 : 62)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(
                                        active ? Theme.pillBlue : Theme.borderStrong,
                                        lineWidth: active ? 2 : 1
                                    )
                            )
                            .shadow(color: active ? Theme.pillBlue.opacity(0.22) : .black.opacity(0.06), radius: active ? 6 : 3, y: 2)

                        HStack(spacing: 4) {
                            if active {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Theme.pillBlue)
                            }
                            Text(mode.rawValue)
                                .font(.system(size: compact ? 11 : 12, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? Theme.ink : Theme.muted)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(mode.rawValue) appearance")
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private func miniWindowThumbnail(for mode: AppAppearance) -> some View {
        switch mode {
        case .light:
            miniWindowSurface(isDark: false)
        case .dark:
            miniWindowSurface(isDark: true)
        case .system:
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    miniWindowSurface(isDark: true)
                    miniWindowSurface(isDark: false)
                        .frame(width: geo.size.width)
                        .mask(
                            Rectangle()
                                .frame(width: geo.size.width * 0.5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        )
                    Rectangle()
                        .fill(Color.white.opacity(0.35))
                        .frame(width: 1)
                        .offset(x: geo.size.width * 0.5)
                }
            }
        }
    }

    private func miniWindowSurface(isDark: Bool) -> some View {
        let bg = isDark ? Color(red: 0.10, green: 0.10, blue: 0.11) : Color(red: 0.99, green: 0.99, blue: 0.99)
        let sidebarBg = isDark ? Color(red: 0.15, green: 0.15, blue: 0.17) : Color(red: 0.93, green: 0.93, blue: 0.95)
        let line = isDark ? Color.white.opacity(0.22) : Color.black.opacity(0.14)
        let heading = isDark ? Color.white.opacity(0.75) : Color.black.opacity(0.68)

        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 2.5) {
                    Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 4, height: 4)
                    Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 4, height: 4)
                    Circle().fill(Color(red: 0.16, green: 0.80, blue: 0.25)).frame(width: 4, height: 4)
                }
                RoundedRectangle(cornerRadius: 2).fill(line).frame(height: 3.5)
                RoundedRectangle(cornerRadius: 2).fill(line.opacity(0.65)).frame(width: 18, height: 3)
                RoundedRectangle(cornerRadius: 2).fill(line.opacity(0.45)).frame(width: 14, height: 3)
                Spacer(minLength: 0)
            }
            .padding(5)
            .frame(width: 30)
            .background(sidebarBg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .padding(.leading, 4)
            .padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Spacer()
                    Capsule().fill(Theme.rose.opacity(0.75)).frame(width: 16, height: 4.5)
                    Spacer()
                }
                RoundedRectangle(cornerRadius: 2).fill(heading).frame(width: 38, height: 4.5)
                RoundedRectangle(cornerRadius: 1.5).fill(line).frame(height: 3)
                RoundedRectangle(cornerRadius: 1.5).fill(line.opacity(0.65)).frame(width: 44, height: 3)
                Spacer(minLength: 0)
            }
            .padding(.top, 6)
            .padding(.trailing, 7)
            .padding(.leading, 3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(bg)
    }
}

// MARK: - Speed / Accuracy Mini Bar

struct RatingPipsView: View {
    let label: String
    let filled: Int
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.subtle)
            HStack(spacing: 2) {
                ForEach(1...5, id: \.self) { idx in
                    Capsule()
                        .fill(idx <= filled ? tint : Theme.track)
                        .frame(width: 7, height: 3.5)
                }
            }
        }
    }
}

// MARK: - Visual Storage Breakdown Bar

struct StorageBreakdownCard: View {
    let storage: SettingsStorageBreakdown
    let libraryURL: URL

    var body: some View {
        SettingsCard(
            title: "Local storage",
            trailingHeader: storage.scanned ? "\(SettingsFormat.bytes(storage.freeBytes)) free" : "Calculating…"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                // Segmented storage bar
                GeometryReader { geo in
                    let totalRef = max(Int64(1), storage.totalBytes > 0 ? storage.totalBytes : (storage.marginTotalBytes + storage.freeBytes))
                    let usedNonMargin = max(Int64(0), totalRef - storage.freeBytes - storage.marginTotalBytes)
                    let minVis: CGFloat = 5
                    let w = geo.size.width

                    let otherW = storage.totalBytes > 0 ? max(0, w * CGFloat(Double(usedNonMargin) / Double(totalRef))) : 0
                    let meetingsW = storage.meetingsBytes > 0 ? max(minVis, w * CGFloat(Double(storage.meetingsBytes) / Double(totalRef))) : 0
                    let modelsW = storage.modelsBytes > 0 ? max(minVis, w * CGFloat(Double(storage.modelsBytes) / Double(totalRef))) : 0

                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.track)
                        HStack(spacing: 1.5) {
                            if meetingsW > 0 {
                                Rectangle().fill(Theme.crimson).frame(width: min(w * 0.45, meetingsW))
                            }
                            if modelsW > 0 {
                                Rectangle().fill(Theme.pillIndigo).frame(width: min(w * 0.45, modelsW))
                            }
                            if otherW > 0 {
                                Rectangle().fill(Theme.subtle.opacity(0.32)).frame(width: max(0, min(w - meetingsW - modelsW, otherW)))
                            }
                            Spacer(minLength: 0)
                        }
                        .clipShape(Capsule())
                    }
                }
                .frame(height: 8)

                // Legend row
                HStack(spacing: 14) {
                    legendDot(color: Theme.crimson, label: "Meetings (\(storage.meetingCount))", value: SettingsFormat.bytes(storage.meetingsBytes))
                    legendDot(color: Theme.pillIndigo, label: "Whisper models", value: SettingsFormat.bytes(storage.modelsBytes))
                    Spacer()
                    if storage.estimatedHoursRemaining > 0 {
                        Text("~\(storage.estimatedHoursRemaining) hrs recording left")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.muted)
                    }
                }

                SettingsCardDivider(inset: 0)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Margin library folder")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Text("~/Library/Application Support/Margin/")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.subtle)
                    }
                    Spacer()
                    Button {
                        NSWorkspace.shared.open(libraryURL.deletingLastPathComponent())
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(SoftPillStyle())
                }
            }
            .padding(14)
        }
    }

    private func legendDot(color: Color, label: String, value: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.ink)
        }
    }
}

// MARK: - Shared Pane Contents (General, Audio, Speech, Intelligence, Hardware, About)

struct SettingsGeneralPane: View {
    let store: NoteStore
    @AppStorage("appearance") private var appearanceRaw = AppAppearance.system.rawValue
    @AppStorage("playbackMode") private var playbackModeRaw = PlaybackMode.exact.rawValue
    @AppStorage("playIntroOnLaunch") private var playIntroOnLaunch = false
    var onOpenSetup: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(title: "Appearance") {
                VStack(alignment: .leading, spacing: 12) {
                    AppearancePreviewSelector(selection: $appearanceRaw)
                }
                .padding(14)
            }

            SettingsCard(title: "Workspace & Playback") {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Passage citation playback")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Text("How audio plays when you click a timestamp citation")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    HStack(spacing: 2) {
                        ForEach(PlaybackMode.allCases) { mode in
                            let active = playbackModeRaw == mode.rawValue
                            Button { playbackModeRaw = mode.rawValue } label: {
                                Text(mode.rawValue)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                                    .foregroundStyle(active ? Theme.ink : Theme.muted)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(active ? Theme.card : .clear, in: Capsule())
                                    .shadow(color: active ? .black.opacity(0.08) : .clear, radius: 2, y: 1)
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                        }
                    }
                    .padding(3)
                    .background(Theme.surface, in: Capsule())
                    .fixedSize()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                SettingsCardDivider()

                VStack(alignment: .leading, spacing: 9) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Default summary template")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Text("Applied when generating new meeting briefs")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                    }
                    HStack(spacing: 3) {
                        ForEach(MeetingTemplate.allCases) { tpl in
                            let active = store.activeCustomTemplateID == nil && store.selectedTemplate == tpl
                            Button {
                                store.activeCustomTemplateID = nil
                                store.selectedTemplate = tpl
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: tpl.icon)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(active ? tpl.accentColor : Theme.subtle)
                                    Text(tpl.rawValue)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .lineLimit(1)
                                        .foregroundStyle(active ? Theme.ink : Theme.muted)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(active ? Theme.card : .clear, in: Capsule())
                                .shadow(color: active ? .black.opacity(0.07) : .clear, radius: 2, y: 1)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(Theme.surface, in: Capsule())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                SettingsCardDivider()

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Play signature intro on launch")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Text("Show the opening Margin animation each time the app opens")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Toggle("", isOn: $playIntroOnLaunch)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }

            SettingsCard(title: "Guided Setup") {
                HStack(spacing: 12) {
                    SettingsIconBadge(icon: "wand.and.stars", color: Theme.pillIndigo, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hardware & Model Setup Wizard")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Text("Re-run Apple Silicon detection and pick recommended models")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("Open wizard") { onOpenSetup() }
                        .buttonStyle(SoftPillStyle())
                }
                .padding(14)
            }
        }
    }
}

struct SettingsAudioPane: View {
    let store: NoteStore
    @State private var micAuth = AVCaptureDevice.authorizationStatus(for: .audio)

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Capture Mode Cards
            SettingsCard(title: "Default capture mode") {
                HStack(spacing: 10) {
                    ForEach(AudioCaptureMode.allCases) { mode in
                        let active = store.recording.captureMode == mode
                        Button {
                            store.recording.captureMode = mode
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Image(systemName: mode.icon)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(active ? Theme.crimson : Theme.muted)
                                    Spacer()
                                    if active {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 12))
                                            .foregroundStyle(Theme.crimson)
                                    }
                                }
                                Text(mode.shortLabel)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.ink)
                                Text(mode.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.muted)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(active ? Theme.crimson.opacity(0.08) : Theme.surface.opacity(0.75))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(active ? Theme.crimson.opacity(0.40) : Theme.border, lineWidth: 1)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
            }

            // Default Microphone (shared CoreAudio HAL list from AudioInputPopover)
            SettingsCard(title: "Microphone input") {
                MicrophoneDeviceList(session: store.recording, embedded: true)
            }

            // macOS Permissions Health
            SettingsCard(title: "macOS privacy & permissions") {
                HStack(spacing: 12) {
                    SettingsIconBadge(icon: "mic.fill", color: micAuth == .authorized ? Theme.live : .orange, size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Microphone access")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.ink)
                            permissionPill(
                                label: micAuth == .authorized ? "Allowed" : (micAuth == .notDetermined ? "Not requested" : "Denied"),
                                healthy: micAuth == .authorized
                            )
                        }
                        Text("Required to record your voice and dictate prompts in Ask Margin")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("System Settings") {
                        store.recording.openMicrophoneSettings()
                    }
                    .buttonStyle(SoftPillStyle())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                SettingsCardDivider()

                HStack(spacing: 12) {
                    SettingsIconBadge(icon: "waveform.circle.fill", color: Theme.pillBlue, size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("System Audio Recording")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Text("Captures remote meeting audio via macOS CoreAudio Process Tap")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("System Settings") {
                        store.recording.openSystemAudioSettings()
                    }
                    .buttonStyle(SoftPillStyle())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                SettingsCardDivider()

                HStack(spacing: 12) {
                    SettingsIconBadge(icon: "lock.shield.fill", color: Theme.pillGreen, size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("48 kHz Crash-Safe Local Recordings")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Text("Saved as uncompressed .caf tracks strictly on this Mac, never uploaded")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("Open Folder") {
                        NSWorkspace.shared.open(store.library)
                    }
                    .buttonStyle(SoftPillStyle())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
        .onAppear {
            micAuth = AVCaptureDevice.authorizationStatus(for: .audio)
            store.recording.refreshDevices()
        }
    }

    private func permissionPill(label: String, healthy: Bool) -> some View {
        HStack(spacing: 4) {
            Circle().fill(healthy ? Theme.live : .orange).frame(width: 5.5, height: 5.5)
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(healthy ? Theme.live : .orange)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background((healthy ? Theme.live : Color.orange).opacity(0.12), in: Capsule())
    }
}

struct SettingsSpeechPane: View {
    let store: NoteStore
    let stats: RuntimeViewModel
    let specs: HardwareSpecs
    @Binding var importing: Bool
    @Binding var errorMessage: String
    @AppStorage("whisperModel") private var selectedWhisperModel = Engines.turbo
    @AppStorage(VocabularyPromptBuilder.globalStorageKey) private var globalVocabularyText = ""
    @AppStorage(GlobalDictationController.enabledKey) private var dictateEnabled = false
    @AppStorage(GlobalDictationController.hotkeyKey) private var dictateHotkeyRaw = DictationHotkey.rightOption.rawValue
    @AppStorage(GlobalDictationController.cleanupModeKey) private var dictateCleanupRaw = DictationCleanupMode.instant.rawValue
    @AppStorage(GlobalDictationController.restoreClipboardKey) private var dictateRestoreClipboard = true
    @State private var globalVocabularyDraft = ""
    @State private var showAdvancedImport = false
    @State private var accessibilityTrusted = AccessibilityPermission.isTrusted

    private var activeDictateCleanup: DictationCleanupMode {
        DictationCleanupMode(rawValue: dictateCleanupRaw) ?? .instant
    }

    private func notifyDictationSettingsChanged() {
        accessibilityTrusted = AccessibilityPermission.isTrusted
        NotificationCenter.default.post(name: .marginDictationSettingsChanged, object: nil)
    }

    private var globalVocabularyBinding: Binding<[String]> {
        Binding(
            get: { VocabularyPromptBuilder.parse(globalVocabularyText) },
            set: { globalVocabularyText = VocabularyPromptBuilder.serialize($0) }
        )
    }

    var body: some View {
        let _ = stats.whisperRevision
        let catalogIDs = Set(ModelCatalog.whisper.map(\.id))
        let customModels = Engines.localWhispers().filter { !catalogIDs.contains($0) }

        VStack(alignment: .leading, spacing: 16) {
            // Active Speech Engine Hero + Hardware Advisor
            SettingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        WhisperIcon(size: 34)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 7) {
                                Text("Whisper Speech")
                                    .font(.system(size: 14, weight: .semibold))
                                HStack(spacing: 4) {
                                    Circle().fill(Theme.live).frame(width: 5.5, height: 5.5)
                                    Text(Engines.name(selectedWhisperModel))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(Theme.ink)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Theme.surface, in: Capsule())
                                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                            }
                            Text("On-device Metal acceleration · Live drafts & full post-meeting decode")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.muted)
                        }
                        Spacer()
                    }

                    SettingsHardwareAdvisorBanner(
                        tierTitle: specs.tierTitle,
                        gpuBudget: specs.gpuBudgetLabel,
                        guidance: specs.speechAdvisorNote,
                        accent: Theme.rose
                    )
                }
                .padding(14)
            }

            // Dictate Anywhere (global push-to-talk / hands-free dictation in any app)
            SettingsCard(title: "Dictate anywhere") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        SettingsIconBadge(icon: "mic.fill", color: Theme.crimson, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("System-wide voice dictation")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                            Text("Speak into Mail, Gmail, Notes, Slack, or any text field using local Whisper.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Toggle("", isOn: $dictateEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .onChange(of: dictateEnabled) { _, enabled in
                                if enabled && !AccessibilityPermission.isTrusted {
                                    AccessibilityPermission.requestPrompt()
                                }
                                notifyDictationSettingsChanged()
                            }
                    }

                    if dictateEnabled {
                        SettingsCardDivider()

                        // Accessibility status row
                        HStack(spacing: 10) {
                            Circle()
                                .fill(accessibilityTrusted ? Theme.live : .orange)
                                .frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(accessibilityTrusted ? "Auto-paste ready" : "Accessibility access needed for auto-paste")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                Text(accessibilityTrusted
                                     ? "Margin inserts text directly at your cursor in any app."
                                     : "Without Accessibility, Margin copies dictated text to your clipboard.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            if !accessibilityTrusted {
                                Button("Grant Access") {
                                    AccessibilityPermission.requestPrompt()
                                    AccessibilityPermission.openSystemSettings()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Button {
                                accessibilityTrusted = AccessibilityPermission.isTrusted
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Theme.muted)
                            }
                            .buttonStyle(.plain)
                            .help("Refresh permission status")
                        }

                        SettingsCardDivider()

                        // Hotkey picker
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Shortcut")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                Spacer()
                                HStack(spacing: 5) {
                                    ForEach(DictationHotkey.allCases) { option in
                                        let active = dictateHotkeyRaw == option.rawValue
                                        Button {
                                            dictateHotkeyRaw = option.rawValue
                                            notifyDictationSettingsChanged()
                                        } label: {
                                            Text(option.label)
                                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                                .foregroundStyle(active ? Theme.obsidianFg : Theme.ink)
                                                .padding(.horizontal, 9)
                                                .padding(.vertical, 4)
                                                .background(active ? Theme.obsidian : Theme.surface, in: Capsule())
                                                .overlay(Capsule().stroke(active ? Color.clear : Theme.border, lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            Text("Hold to talk and release to insert, or tap once for hands-free mode. Press Esc to cancel.")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.muted)
                        }

                        SettingsCardDivider()

                        // Output cleanup mode picker
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Processing")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                Spacer()
                                HStack(spacing: 5) {
                                    ForEach(DictationCleanupMode.allCases) { mode in
                                        let active = dictateCleanupRaw == mode.rawValue
                                        Button {
                                            dictateCleanupRaw = mode.rawValue
                                            notifyDictationSettingsChanged()
                                        } label: {
                                            Text(mode.label)
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundStyle(active ? Theme.obsidianFg : Theme.ink)
                                                .padding(.horizontal, 9)
                                                .padding(.vertical, 4)
                                                .background(active ? Theme.obsidian : Theme.surface, in: Capsule())
                                                .overlay(Capsule().stroke(active ? Color.clear : Theme.border, lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            Text(activeDictateCleanup.subtitle)
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.muted)
                        }

                        SettingsCardDivider()

                        HStack {
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text("Preserve clipboard")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                Text("Restores your previous clipboard contents right after pasting.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Toggle("", isOn: $dictateRestoreClipboard)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .onChange(of: dictateRestoreClipboard) { _, _ in
                                    notifyDictationSettingsChanged()
                                }
                        }
                    }
                }
                .padding(14)
                .onAppear {
                    accessibilityTrusted = AccessibilityPermission.isTrusted
                }
            }

            // Personal vocabulary (shared across all meetings)
            SettingsCard(title: "Personal vocabulary") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Add your name, company, teammates, internal product names, or recurring acronyms that speech recognition often mishears. Margin combines this list with each project's vocabulary to guide Whisper and Ollama.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    VocabularyChipsEditor(
                        terms: globalVocabularyBinding,
                        draft: $globalVocabularyDraft,
                        placeholder: "e.g. Anass, Margin, CoreAudio, QBR"
                    )
                }
                .padding(14)
            }

            // Clean Catalog (No repetitive icon spam!)
            SettingsCard(title: "Speech models for \(specs.memoryLabel) Apple Silicon") {
                ForEach(Array(ModelCatalog.whisper.enumerated()), id: \.element.id) { index, spec in
                    let installed = spec.isInstalled
                    let active = selectedWhisperModel == spec.id
                    let downloading = stats.whisperDownloadingID == spec.id
                    let paused = downloading && stats.whisperDownloadPaused
                    let fit = specs.fit(forWhisper: spec)
                    let ratings = SettingsFormat.whisperRatings(for: spec.id)

                    if index > 0 { SettingsCardDivider() }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(active ? Theme.live : (installed ? Theme.rose.opacity(0.45) : Theme.borderStrong))
                                .frame(width: 8, height: 8)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(spec.label)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(Theme.ink)
                                    ModelFitBadge(fit: fit)
                                    if spec.isBundled {
                                        Text("Bundled")
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(Theme.muted)
                                            .padding(.horizontal, 6.5).padding(.vertical, 2)
                                            .background(Theme.surface, in: Capsule())
                                    }
                                }
                                Text(spec.tagline)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.muted)

                                HStack(spacing: 12) {
                                    RatingPipsView(label: "Speed", filled: ratings.speed, tint: Theme.pillGreen)
                                    RatingPipsView(label: "Accuracy", filled: ratings.accuracy, tint: Theme.rose)
                                    SettingsModelSpecsRow(
                                        ramLabel: "~\(Int(spec.vramGB)) GB VRAM",
                                        diskLabel: "\(spec.diskLabel) disk",
                                        fit: fit
                                    )
                                }
                            }
                            Spacer(minLength: 8)

                            if downloading {
                                SettingsDownloadControls(
                                    progress: stats.whisperDownloadProgress,
                                    isPaused: paused,
                                    onTogglePause: {
                                        if paused {
                                            stats.resumeWhisperDownload()
                                        } else {
                                            stats.pauseWhisperDownload()
                                        }
                                    },
                                    onCancel: {
                                        stats.cancelWhisperDownload()
                                    }
                                )
                            } else if active {
                                SettingsActivePill()
                            } else if installed {
                                HStack(spacing: 6) {
                                    if !spec.isBundled {
                                        IconToolbarButton(icon: "trash", help: "Delete downloaded model") {
                                            do { try stats.deleteWhisper(spec.id) } catch { errorMessage = error.localizedDescription }
                                        }
                                        .disabled(!store.canSwitchModels)
                                    }
                                    SettingsOutlineAction("Select") { store.setEngine("whisperModel", spec.id) }
                                        .disabled(!store.canSwitchModels)
                                }
                            } else if fit == .recommended {
                                SettingsPrimaryAction("Download") { stats.startWhisperDownload(spec) }
                                    .disabled(stats.whisperDownloadingID != nil || !store.canSwitchModels)
                            } else {
                                SettingsOutlineAction("Download") { stats.startWhisperDownload(spec) }
                                    .disabled(stats.whisperDownloadingID != nil || !store.canSwitchModels)
                            }
                        }

                        if downloading {
                            ProgressView(value: stats.whisperDownloadProgress)
                                .tint(paused ? Color.orange : Theme.live)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
            }

            if !customModels.isEmpty {
                SettingsCard(title: "Imported custom weights") {
                    ForEach(Array(customModels.enumerated()), id: \.element) { index, file in
                        let active = selectedWhisperModel == file
                        if index > 0 { SettingsCardDivider() }
                        HStack {
                            Text(Engines.name(file)).font(.system(size: 13, weight: .medium))
                            Spacer()
                            if active {
                                SettingsActivePill()
                            } else {
                                IconToolbarButton(icon: "trash", help: "Remove model") {
                                    do { try stats.deleteWhisper(file) } catch { errorMessage = error.localizedDescription }
                                }
                                .disabled(!store.canSwitchModels)
                                SettingsOutlineAction("Select") { store.setEngine("whisperModel", file) }
                                    .disabled(!store.canSwitchModels)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }
            }

            // Collapsible Advanced .bin Import
            SettingsCard {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) { showAdvancedImport.toggle() }
                    } label: {
                        HStack {
                            Label("Advanced · Custom GGML .bin weights", systemImage: "wrench.and.screwdriver")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.muted)
                            Spacer()
                            Image(systemName: showAdvancedImport ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.subtle)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if showAdvancedImport {
                        SettingsCardDivider(inset: 0)
                        HStack(spacing: 12) {
                            Text("Import any whisper.cpp ggml-*.bin file (e.g. quantized q5_0 weights) from Hugging Face.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.muted)
                            Spacer()
                            Button {
                                if let url = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/tree/main") {
                                    NSWorkspace.shared.open(url)
                                }
                            } label: {
                                Label("Browse", systemImage: "arrow.up.right")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .buttonStyle(SoftPillStyle())

                            Button { importing = true } label: {
                                Label("Import .bin…", systemImage: "folder")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .buttonStyle(ObsidianPillStyle())
                            .disabled(!store.canSwitchModels)
                        }
                        .padding(14)
                    }
                }
            }
        }
    }
}

struct SettingsIntelligencePane: View {
    let store: NoteStore
    let stats: RuntimeViewModel
    let specs: HardwareSpecs

    @AppStorage("ollamaModel") private var selectedOllamaModel = "llama3.2:latest"
    @State private var query = ""
    @State private var modalityFilter: ModelModality? = nil
    @State private var endpointDraft = Engines.endpointString
    @State private var testingEndpoint = false
    @State private var showEndpointConfig = false

    var body: some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredInstalled = stats.installedDetails.filter { model in
            let matchesText = trimmed.isEmpty || model.name.localizedCaseInsensitiveContains(trimmed)
            let matchesModality = modalityFilter == nil || stats.modality(for: model.name) == modalityFilter
            return matchesText && matchesModality
        }
        let installedNames = Set(stats.installed)
        let filteredCatalog = ModelCatalog.ollama.filter { spec in
            let notInstalled = !installedNames.contains(spec.id)
            let matchesText = trimmed.isEmpty
                || spec.id.localizedCaseInsensitiveContains(trimmed)
                || spec.family.localizedCaseInsensitiveContains(trimmed)
                || spec.tagline.localizedCaseInsensitiveContains(trimmed)
            let matchesModality = modalityFilter == nil || spec.modality == modalityFilter
            return notInstalled && matchesText && matchesModality
        }.sorted { lhs, rhs in
            let lRank = specs.fit(forOllama: lhs).sortRank
            let rRank = specs.fit(forOllama: rhs).sortRank
            if lRank != rRank { return lRank < rRank }
            return lhs.vramGB > rhs.vramGB
        }
        let exactMatchExists = installedNames.contains(trimmed)
            || ModelCatalog.ollama.contains { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }

        VStack(alignment: .leading, spacing: 16) {
            // Connection Hero + Hardware Recommendation Advisor
            SettingsCard {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            OllamaIcon(size: 34)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 7) {
                                    Text("Local Ollama Engine")
                                        .font(.system(size: 14, weight: .semibold))
                                    HStack(spacing: 4) {
                                        Circle()
                                            .fill(stats.connected ? Theme.live : Theme.subtle.opacity(0.5))
                                            .frame(width: 5.5, height: 5.5)
                                        Text(stats.connected ? "Connected" : (stats.installation.isInstalled ? "Offline" : "Not installed"))
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(stats.connected ? Theme.live : Theme.muted)
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Theme.surface, in: Capsule())
                                }
                                Text(stats.connected
                                     ? "Active: \(selectedOllamaModel) · \(stats.installed.count) installed locally"
                                     : (stats.installation.isInstalled
                                        ? "Ollama is installed. Start it to run local summaries and Ask Margin."
                                        : "Install Ollama to summarize meetings and chat 100% locally."))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Theme.muted)
                            }
                            Spacer()

                            if stats.connected {
                                Button {
                                    if let url = URL(string: "https://ollama.com/library") {
                                        NSWorkspace.shared.open(url)
                                    }
                                } label: {
                                    Label("Library", systemImage: "arrow.up.right")
                                }
                                .buttonStyle(SoftPillStyle())
                            } else if stats.installation.isInstalled {
                                Button {
                                    Task {
                                        await stats.startOllama()
                                        endpointDraft = Engines.endpointString
                                    }
                                } label: {
                                    Label(stats.startingOllama ? "Starting…" : "Start Ollama", systemImage: "play.fill")
                                }
                                .buttonStyle(ObsidianPillStyle())
                                .disabled(stats.startingOllama)
                            } else {
                                Button {
                                    if let url = URL(string: "https://ollama.com/download/mac") {
                                        NSWorkspace.shared.open(url)
                                    }
                                } label: {
                                    Label("Install Ollama", systemImage: "arrow.down.circle")
                                }
                                .buttonStyle(ObsidianPillStyle())
                            }
                        }

                        SettingsHardwareAdvisorBanner(
                            tierTitle: specs.tierTitle,
                            gpuBudget: specs.gpuBudgetLabel,
                            guidance: specs.intelligenceAdvisorNote,
                            accent: Theme.pillIndigo
                        )
                    }
                    .padding(14)

                    // Collapsible Endpoint row (auto-expanded only when offline or toggled)
                    SettingsCardDivider(inset: 0)
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) { showEndpointConfig.toggle() }
                    } label: {
                        HStack {
                            Text("Server endpoint")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.muted)
                            Text(Engines.endpointString)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Theme.subtle)
                            Spacer()
                            Image(systemName: (showEndpointConfig || !stats.connected) ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Theme.subtle)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if showEndpointConfig || !stats.connected {
                        HStack(spacing: 8) {
                            TextField(Engines.defaultEndpoint, text: $endpointDraft)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12, design: .monospaced))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Theme.sidebar, in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.border, lineWidth: 1))
                                .onSubmit { applyEndpoint() }
                            Button("Auto-detect") {
                                testingEndpoint = true
                                Task {
                                    _ = await stats.autoDetectEndpoint()
                                    endpointDraft = Engines.endpointString
                                    testingEndpoint = false
                                }
                            }
                            .buttonStyle(SoftPillStyle())
                            .disabled(testingEndpoint || stats.startingOllama)
                            Button(testingEndpoint ? "Testing…" : "Apply") { applyEndpoint() }
                                .buttonStyle(SoftPillStyle())
                                .disabled(testingEndpoint || stats.startingOllama)
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)

                        if !stats.setupStatus.isEmpty {
                            Text(stats.setupStatus)
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.muted)
                                .padding(.horizontal, 14)
                                .padding(.bottom, 10)
                        }
                    }
                }
            }

            // Search + Modality Filter
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.subtle)
                    TextField("Search or pull any tag (e.g. qwen3:14b)…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .onSubmit {
                            if !trimmed.isEmpty && stats.connected && !stats.pulling {
                                Task { await stats.install(trimmed) }
                            }
                        }
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.subtle)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7.5)
                .background(Theme.card, in: Capsule())
                .overlay(Capsule().stroke(Theme.borderStrong, lineWidth: 1))

                modalityPill("All", value: nil)
                modalityPill("Text", value: .text)
                modalityPill("Vision", value: .textAndImage)
            }

            if stats.pulling || stats.pullPaused || !stats.operation.isEmpty {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            if stats.pulling {
                                ProgressView().controlSize(.small)
                            } else if stats.pullPaused {
                                Image(systemName: "pause.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.orange)
                            }
                            Text(stats.operation)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Spacer()
                            if stats.pulling || stats.pullPaused {
                                SettingsDownloadControls(
                                    progress: stats.pullProgress,
                                    isPaused: stats.pullPaused,
                                    showPercent: false,
                                    onTogglePause: {
                                        if stats.pullPaused {
                                            stats.resumeOllamaDownload()
                                        } else {
                                            stats.pauseOllamaDownload()
                                        }
                                    },
                                    onCancel: {
                                        stats.cancelOllamaDownload()
                                    }
                                )
                            }
                        }
                        if let p = stats.pullProgress {
                            ProgressView(value: p)
                                .tint(stats.pullPaused ? Color.orange : Theme.live)
                        }
                    }
                    .padding(12)
                }
            }

            if !trimmed.isEmpty && !exactMatchExists && stats.connected {
                SettingsCard {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Pull \"\(trimmed)\" from Ollama")
                                .font(.system(size: 13, weight: .semibold))
                            Text("Download directly via local Ollama API")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Button {
                            stats.startOllamaDownload(trimmed)
                            query = ""
                        } label: {
                            Label("Pull tag", systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(ObsidianPillStyle())
                        .disabled(stats.pulling)
                    }
                    .padding(13)
                }
            }

            // Installed Models (Clean rows without repeated mascot icons)
            if !filteredInstalled.isEmpty {
                SettingsCard(title: "Installed locally", trailingHeader: "\(filteredInstalled.count)") {
                    ForEach(Array(filteredInstalled.enumerated()), id: \.element.id) { index, model in
                        let active = selectedOllamaModel == model.name
                        let loaded = stats.running.first { $0.name == model.name }
                        let catalogSpec = ModelCatalog.ollama.first { $0.id == model.name }
                        let modality = stats.modality(for: model.name)
                        let fit = catalogSpec.map { specs.fit(forOllama: $0) }

                        if index > 0 { SettingsCardDivider() }

                        HStack(spacing: 12) {
                            ModelProviderIcon(modelName: model.name, size: 30, active: active)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(model.name)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(Theme.ink)
                                    if let spec = catalogSpec {
                                        Text(spec.params)
                                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                                            .foregroundStyle(Theme.muted)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Theme.surface, in: Capsule())
                                    }
                                    ModalityBadge(modality: modality)
                                    if let fit { ModelFitBadge(fit: fit) }
                                    if loaded != nil {
                                        Text("In GPU")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Theme.live)
                                            .padding(.horizontal, 6.5).padding(.vertical, 2)
                                            .background(Theme.live.opacity(0.12), in: Capsule())
                                    }
                                }
                                if let spec = catalogSpec {
                                    Text(spec.tagline)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Theme.muted)
                                }
                                SettingsModelSpecsRow(
                                    ramLabel: loaded.map { "\(SettingsFormat.memoryBytes($0.size_vram ?? 0)) VRAM" }
                                        ?? catalogSpec.map { "~\(Int($0.vramGB)) GB RAM" },
                                    diskLabel: SettingsFormat.memoryBytes(model.size) + " disk",
                                    fit: fit ?? .great
                                )
                            }
                            Spacer(minLength: 8)

                            if loaded != nil {
                                SettingsOutlineAction("Unload") { Task { await stats.unload(model.name) } }
                            }
                            if active {
                                SettingsActivePill()
                            } else {
                                IconToolbarButton(icon: "trash", help: "Delete from Ollama") {
                                    Task { await stats.deleteOllama(model.name) }
                                }
                                .disabled(!store.canSwitchModels || stats.pulling)

                                SettingsOutlineAction("Select") { store.setEngine("ollamaModel", model.name) }
                                    .disabled(!store.canSwitchModels)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                }
            }

            // Available Catalog
            if !filteredCatalog.isEmpty {
                SettingsCard(title: "Recommended catalog for \(specs.memoryLabel)") {
                    ForEach(Array(filteredCatalog.enumerated()), id: \.element.id) { index, spec in
                        let isPullingThis = stats.pullingModel == spec.id
                        let fit = specs.fit(forOllama: spec)

                        if index > 0 { SettingsCardDivider() }

                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 12) {
                                ModelProviderIcon(modelName: spec.id, size: 30, active: fit == .recommended)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(spec.id)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(Theme.ink)
                                        Text(spec.params)
                                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                                            .foregroundStyle(Theme.muted)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Theme.surface, in: Capsule())
                                        ModalityBadge(modality: spec.modality)
                                        ModelFitBadge(fit: fit)
                                    }
                                    Text(spec.tagline)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Theme.muted)
                                    SettingsModelSpecsRow(
                                        ramLabel: "~\(Int(spec.vramGB)) GB RAM",
                                        diskLabel: "\(spec.diskLabel) disk",
                                        fit: fit
                                    )
                                }
                                Spacer(minLength: 8)

                                if isPullingThis {
                                    SettingsDownloadControls(
                                        progress: stats.pullProgress,
                                        isPaused: stats.pullPaused,
                                        onTogglePause: {
                                            if stats.pullPaused {
                                                stats.resumeOllamaDownload()
                                            } else {
                                                stats.pauseOllamaDownload()
                                            }
                                        },
                                        onCancel: {
                                            stats.cancelOllamaDownload()
                                        }
                                    )
                                } else if fit == .recommended {
                                    SettingsPrimaryAction("Download") { stats.startOllamaDownload(spec.id) }
                                        .disabled(!stats.connected || stats.pulling || stats.pullPaused || store.processingAI)
                                } else {
                                    SettingsOutlineAction("Download") { stats.startOllamaDownload(spec.id) }
                                        .disabled(!stats.connected || stats.pulling || stats.pullPaused || store.processingAI)
                                }
                            }
                            if isPullingThis, let p = stats.pullProgress {
                                ProgressView(value: p)
                                    .tint(stats.pullPaused ? Color.orange : Theme.live)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                }
            }
        }
    }

    private func modalityPill(_ label: String, value: ModelModality?) -> some View {
        let active = modalityFilter == value
        return Button { modalityFilter = value } label: {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(active ? Theme.obsidianFg : Theme.muted)
                .padding(.horizontal, 11)
                .padding(.vertical, 6.5)
                .background(active ? Theme.obsidian : Theme.card, in: Capsule())
                .overlay(Capsule().stroke(active ? Color.clear : Theme.border, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func applyEndpoint() {
        Engines.endpointString = endpointDraft
        endpointDraft = Engines.endpointString
        stats.setupStatus = ""
        testingEndpoint = true
        Task {
            await stats.refresh()
            if !stats.connected {
                stats.setupStatus = "Could not reach \(Engines.endpointString). Try Auto-detect."
            }
            testingEndpoint = false
        }
    }
}

struct SettingsHardwarePane: View {
    let store: NoteStore
    let stats: RuntimeViewModel
    let specs: HardwareSpecs
    let storage: SettingsStorageBreakdown

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Apple Silicon Hero Card
            SettingsCard {
                HStack(spacing: 12) {
                    SettingsIconBadge(icon: "cpu.fill", color: Theme.pillGreen, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(specs.gpuName) · \(specs.memoryLabel) Unified Memory")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text("\(SystemMetrics.coreCount) CPU cores · Metal acceleration active")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    SettingsThermalPill(thermal: stats.thermal)
                }
                .padding(14)
            }

            // Live GPU & CPU Charts
            HStack(alignment: .top, spacing: 12) {
                gpuChartCard
                cpuChartCard
            }

            // Unified Memory Card
            SettingsCard(
                title: "Unified memory",
                trailingHeader: stats.latest?.systemMemoryUsed.map {
                    "\(SettingsFormat.memoryBytes(Int64($0))) / \(SettingsFormat.memoryBytes(Int64(SystemMetrics.totalMemory)))"
                }
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    if let used = stats.latest?.systemMemoryUsed, SystemMetrics.totalMemory > 0 {
                        let fraction = min(1, Double(used) / Double(SystemMetrics.totalMemory))
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.track)
                                Capsule()
                                    .fill(fraction > 0.85 ? Color.orange : Theme.gpu)
                                    .frame(width: max(6, geo.size.width * fraction))
                            }
                        }
                        .frame(height: 7)
                    }
                    HStack(spacing: 14) {
                        statColumn("GPU in use", stats.latest?.gpuMemory.map { SettingsFormat.memoryBytes(Int64($0)) } ?? "—")
                        statColumn("GPU max", AppleGPU.recommendedMaxMemory > 0 ? SettingsFormat.memoryBytes(Int64(AppleGPU.recommendedMaxMemory)) : "—")
                        statColumn("Margin RAM", stats.latest.map { SettingsFormat.memoryBytes(Int64($0.appResident)) } ?? "—")
                        statColumn("Ollama VRAM", stats.connected ? SettingsFormat.memoryBytes(stats.totalOllamaVRAM) : "—")
                    }
                }
                .padding(14)
            }

            // Visual Storage Breakdown
            StorageBreakdownCard(storage: storage, libraryURL: store.library)

            // Loaded Models in GPU Memory
            if !stats.running.isEmpty {
                SettingsCard(title: "Loaded in GPU memory") {
                    ForEach(Array(stats.running.enumerated()), id: \.element.id) { index, m in
                        if index > 0 { SettingsCardDivider() }
                        HStack(spacing: 10) {
                            ModelProviderIcon(modelName: m.name, size: 26, active: true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(m.name).font(.system(size: 13, weight: .semibold))
                                Text("\(SettingsFormat.memoryBytes(m.size)) RAM · \(SettingsFormat.memoryBytes(m.size_vram ?? 0)) VRAM")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            SettingsOutlineAction("Unload") { Task { await stats.unload(m.name) } }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                }
            }
        }
    }

    private var gpuChartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Device GPU").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.muted)
                    Text(stats.latest?.gpu.map { String(format: "%.0f%%", $0) } ?? "—")
                        .font(.system(size: 23, weight: .semibold, design: .rounded)).monospacedDigit()
                }
                Spacer()
                if let ren = stats.latest?.renderer {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("Renderer").font(.system(size: 10)).foregroundStyle(Theme.subtle)
                        Text(String(format: "%.0f%%", ren))
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                }
            }
            Chart(stats.history) { s in
                if let gpu = s.gpu {
                    AreaMark(x: .value("Time", s.id), y: .value("GPU %", gpu))
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(Theme.gpu.opacity(0.15))
                    LineMark(x: .value("Time", s.id), y: .value("GPU %", gpu))
                        .interpolationMethod(.catmullRom)
                        .lineStyle(StrokeStyle(lineWidth: 1.75))
                        .foregroundStyle(Theme.gpu)
                }
            }
            .chartYScale(domain: 0...100)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(values: [0, 50, 100]) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.border)
                    AxisValueLabel().font(.system(size: 9)).foregroundStyle(Theme.subtle)
                }
            }
            .frame(height: 62)

            HStack {
                Text(AppleGPU.name).lineLimit(1)
                Spacer()
                if let gpuMem = stats.latest?.gpuMemory {
                    Text(SettingsFormat.memoryBytes(Int64(gpuMem)) + " in use").monospacedDigit()
                }
            }
            .font(.system(size: 10.5))
            .foregroundStyle(Theme.muted)
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }

    private var cpuChartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("System CPU").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.muted)
                    Text(stats.latest?.systemCPU.map { String(format: "%.0f%%", $0) } ?? "—")
                        .font(.system(size: 23, weight: .semibold, design: .rounded)).monospacedDigit()
                }
                Spacer()
                if let app = stats.latest?.appCPU {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("Margin").font(.system(size: 10)).foregroundStyle(Theme.subtle)
                        Text(String(format: "%.0f%%", app))
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                }
            }
            Chart(stats.history) { s in
                if let sys = s.systemCPU {
                    AreaMark(x: .value("Time", s.id), y: .value("CPU %", sys))
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(Theme.cpu.opacity(0.15))
                    LineMark(x: .value("Time", s.id), y: .value("CPU %", sys))
                        .interpolationMethod(.catmullRom)
                        .lineStyle(StrokeStyle(lineWidth: 1.75))
                        .foregroundStyle(Theme.cpu)
                }
            }
            .chartYScale(domain: 0...100)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(values: [0, 50, 100]) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.border)
                    AxisValueLabel().font(.system(size: 9)).foregroundStyle(Theme.subtle)
                }
            }
            .frame(height: 62)

            HStack {
                Text("\(SystemMetrics.coreCount) cores")
                Spacer()
                Text("App % = 100%/core")
            }
            .font(.system(size: 10.5))
            .foregroundStyle(Theme.muted)
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }

    private func statColumn(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10.5)).foregroundStyle(Theme.subtle)
            Text(value).font(.system(size: 12.5, weight: .semibold, design: .monospaced))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsAboutPane: View {
    var onOpenSetup: () -> Void

    private let shortcuts: [(keys: String, title: String)] = [
        ("⌘N", "New meeting note"),
        ("⌘⇧R", "Start / End recording"),
        ("⌘K", "Command Palette"),
        ("⌘1–5", "Switch document view"),
        ("⌘J", "Toggle Ask Margin"),
        ("⌘⇧U", "Usage Explorer"),
        ("⌘,", "Open Settings"),
        ("⌘B / ⌘I", "Bold / Italic selection"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Identity Hero
            SettingsCard {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Theme.surface)
                            .frame(width: 52, height: 52)
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Theme.borderStrong, lineWidth: 1)
                            )
                        MarginMarkView(size: 24, color: Theme.ink)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("Margin")
                                .font(.system(size: 17, weight: .bold))
                                .tracking(-0.3)
                            Text(SettingsFormat.appVersionString)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(Theme.muted)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Theme.surface, in: Capsule())
                        }
                        Text("100% local, open-source macOS meeting notebook for Apple Silicon.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                }
                .padding(16)

                SettingsCardDivider(inset: 0)

                HStack(spacing: 12) {
                    privacyBadge(icon: "lock.shield.fill", color: Theme.live, text: "Zero cloud uploads")
                    privacyBadge(icon: "cpu.fill", color: Theme.pillBlue, text: "Metal Whisper + Ollama")
                    privacyBadge(icon: "doc.text.fill", color: Theme.pillIndigo, text: "MIT License")
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
            }

            // Keyboard Shortcuts Grid
            SettingsCard(title: "Keyboard shortcuts") {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 10) {
                    ForEach(shortcuts, id: \.keys) { item in
                        HStack {
                            Text(item.title)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.ink)
                            Spacer()
                            Text(item.keys)
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.muted)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(Theme.border, lineWidth: 1)
                                )
                        }
                    }
                }
                .padding(14)
            }

            // Open Source & Links
            SettingsCard(title: "Open source & resources") {
                Button {
                    if let dest = URL(string: "https://github.com/Anass-23/margin") {
                        NSWorkspace.shared.open(dest)
                    }
                } label: {
                    HStack(spacing: 12) {
                        GitHubIcon(size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("GitHub Repository")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.ink)
                            Text("Source code, releases, and issue tracker")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.subtle)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                SettingsCardDivider()
                linkRow(
                    icon: "book.closed.fill",
                    color: Theme.pillBlue,
                    title: "Technical Documentation",
                    subtitle: "Real-time audio pipeline, Whisper VAD, and Ollama architecture",
                    url: "https://github.com/Anass-23/margin/tree/main/docs"
                )
                SettingsCardDivider()
                HStack(spacing: 12) {
                    SettingsIconBadge(icon: "wand.and.stars", color: Theme.pillIndigo, size: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Hardware Setup Wizard")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Text("Re-run initial Whisper & Ollama onboarding")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("Run Setup") { onOpenSetup() }
                        .buttonStyle(SoftPillStyle())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private func privacyBadge(icon: String, color: Color, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.ink.opacity(0.85))
        }
    }

    private func linkRow(icon: String, color: Color, title: String, subtitle: String, url: String) -> some View {
        Button {
            if let dest = URL(string: url) { NSWorkspace.shared.open(dest) }
        } label: {
            HStack(spacing: 12) {
                SettingsIconBadge(icon: icon, color: color, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.ink)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.subtle)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Shared Action Pills & Badges

struct SettingsModelSpecsRow: View {
    let ramLabel: String?
    let diskLabel: String
    let fit: ModelFit

    var body: some View {
        let ramTint: Color = fit == .heavy ? Theme.recordRed : Theme.subtle
        HStack(spacing: 10) {
            if let ramLabel {
                HStack(spacing: 4) {
                    Image(systemName: "memorychip")
                        .font(.system(size: 9.5, weight: .medium))
                    Text(ramLabel)
                        .font(.system(size: 10.5, weight: fit == .heavy ? .semibold : .regular, design: .monospaced))
                }
                .foregroundStyle(ramTint)
                .lineLimit(1)
            }
            HStack(spacing: 4) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 9.5, weight: .medium))
                Text(diskLabel)
                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
            }
            .foregroundStyle(Theme.subtle)
            .lineLimit(1)
        }
    }
}

struct SettingsThermalPill: View {
    let thermal: ProcessInfo.ThermalState

    var body: some View {
        let (label, color): (String, Color) = switch thermal {
        case .nominal: ("Nominal", Theme.live)
        case .fair: ("Fair", .yellow)
        case .serious: ("Serious", .orange)
        case .critical: ("Critical", Theme.recordRed)
        @unknown default: ("Thermal", Theme.muted)
        }
        HStack(spacing: 5) {
            Image(systemName: "thermometer.medium").font(.system(size: 10.5))
            Text(label).font(.system(size: 11.5, weight: .medium))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.10), in: Capsule())
        .overlay(Capsule().stroke(color.opacity(0.24), lineWidth: 1))
    }
}

struct SettingsActivePill: View {
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Theme.live).frame(width: 6, height: 6)
            Text("Active")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.ink)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5.5)
        .background(Theme.live.opacity(0.12), in: Capsule())
        .overlay(Capsule().stroke(Theme.live.opacity(0.30), lineWidth: 1))
    }
}

struct SettingsOutlineAction: View {
    let title: String
    let action: () -> Void
    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(Theme.card, in: Capsule())
                .overlay(Capsule().stroke(Theme.borderStrong, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct SettingsPrimaryAction: View {
    let title: String
    let action: () -> Void
    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.obsidianFg)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Theme.obsidian, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Tactile inline Pause / Resume + Stop controls for active Whisper and Ollama model downloads.
struct SettingsDownloadControls: View {
    let progress: Double?
    let isPaused: Bool
    var showPercent: Bool = true
    let onTogglePause: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if showPercent {
                let pctText = progress.map { "\(Int($0 * 100))%" } ?? "…"
                Text(isPaused ? "Paused · \(pctText)" : pctText)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isPaused ? Color.orange : Theme.live)
            }

            Button(action: onTogglePause) {
                Image(systemName: isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isPaused ? Theme.obsidianFg : Theme.ink)
                    .frame(width: 24, height: 24)
                    .background(isPaused ? Theme.obsidian : Theme.surface, in: Circle())
                    .overlay(Circle().stroke(isPaused ? Color.clear : Theme.borderStrong, lineWidth: 1))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(isPaused ? "Resume download" : "Pause download")
            .accessibilityLabel(isPaused ? "Resume download" : "Pause download")

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 24, height: 24)
                    .background(Theme.surface, in: Circle())
                    .overlay(Circle().stroke(Theme.borderStrong, lineWidth: 1))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Stop and cancel download")
            .accessibilityLabel("Stop download")
        }
    }
}

// MARK: - Shared Whisper .bin Import Helper

enum SettingsWhisperImporter {
    @MainActor
    static func handleImport(
        result: Result<URL, Error>,
        store: NoteStore,
        stats: RuntimeViewModel
    ) -> String? {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard url.lastPathComponent.hasPrefix("ggml-"), url.pathExtension == "bin" else {
                throw WhisperError.invalidModelFile(url.lastPathComponent)
            }
            try FileManager.default.createDirectory(at: Engines.imported, withIntermediateDirectories: true)
            let dest = Engines.imported.appending(path: url.lastPathComponent)
            if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
            try FileManager.default.copyItem(at: url, to: dest)
            stats.whisperRevision += 1
            store.setEngine("whisperModel", url.lastPathComponent)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
