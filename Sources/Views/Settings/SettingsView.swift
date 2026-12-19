import SwiftUI
import AppKit
import AVFoundation

/// Flagship Hybrid Settings — Persistent Tahoe Split-Sidebar anchored by an interactive Bento Overview home pane.
struct SettingsView: View {
    enum Destination: Hashable, Identifiable {
        case overview
        case pane(SettingsPane)

        var id: String {
            switch self {
            case .overview: return "overview"
            case .pane(let p): return p.rawValue
            }
        }

        var title: String {
            switch self {
            case .overview: return "Overview"
            case .pane(let p): return p.rawValue
            }
        }

        var subtitle: String {
            switch self {
            case .overview: return "Your 100% local AI stack, appearance, and Apple Silicon health at a glance"
            case .pane(let p): return p.subtitle
            }
        }

        var icon: String {
            switch self {
            case .overview: return "square.grid.2x2.fill"
            case .pane(let p): return p.icon
            }
        }

        var badgeColor: Color {
            switch self {
            case .overview: return Theme.rose
            case .pane(let p): return p.badgeColor
            }
        }

        static func from(_ tab: RuntimeTab) -> Destination {
            switch tab {
            case .general: return .overview
            case .system: return .pane(.hardware)
            case .whisper: return .pane(.speech)
            case .ollama: return .pane(.intelligence)
            }
        }
    }

    let store: NoteStore
    let stats: RuntimeViewModel
    var initialTab: RuntimeTab = .general
    var onOpenSetup: () -> Void = {}

    @AppStorage("appearance") private var appearanceRaw = AppAppearance.system.rawValue
    @AppStorage("playbackMode") private var playbackModeRaw = PlaybackMode.exact.rawValue
    @AppStorage("whisperModel") private var selectedWhisperModel = Engines.turbo
    @AppStorage("ollamaModel") private var selectedOllamaModel = "llama3.2:latest"
    @State private var selection: Destination
    @State private var specs = HardwareSpecs.current()
    @State private var storage = SettingsStorageBreakdown()
    @State private var micAuth = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var importing = false
    @State private var errorMessage = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        store: NoteStore,
        stats: RuntimeViewModel,
        initialTab: RuntimeTab = .general,
        onOpenSetup: @escaping () -> Void = {}
    ) {
        self.store = store
        self.stats = stats
        self.initialTab = initialTab
        self.onOpenSetup = onOpenSetup
        _selection = State(initialValue: Destination.from(initialTab))
    }

    private var needsLiveTelemetry: Bool {
        selection == .overview || selection == .pane(.hardware)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebarColumn
            Rectangle().fill(Theme.border).frame(width: 1)
            detailColumn
        }
        .frame(minWidth: 680, idealWidth: 860, minHeight: 420, idealHeight: 620)
        .background(Theme.sidebar)
        .onAppear {
            micAuth = AVCaptureDevice.authorizationStatus(for: .audio)
            stats.setDetailedMonitoring(needsLiveTelemetry)
        }
        .onChange(of: selection) { _, _ in
            stats.setDetailedMonitoring(needsLiveTelemetry)
        }
        .onDisappear {
            stats.setDetailedMonitoring(false)
        }
        .task {
            let meetingsURL = store.library
            let modelsURL = Engines.imported
            let scanned = await Task.detached(priority: .utility) {
                SettingsStorageBreakdown.scan(meetingsURL: meetingsURL, modelsURL: modelsURL)
            }.value
            storage = scanned
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { choice in
            errorMessage = SettingsWhisperImporter.handleImport(result: choice, store: store, stats: stats) ?? ""
        }
    }

    // MARK: - Persistent Left Tahoe Sidebar (Grouped Sections + Overview Home)

    private var sidebarColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    MarginMarkView(size: 16, color: Theme.ink)
                    Text("Settings")
                        .font(.system(size: 16, weight: .bold))
                        .tracking(-0.3)
                        .foregroundStyle(Theme.ink)
                    MarginBetaPill(isFull: false)
                }

                HStack(spacing: 5) {
                    Image(systemName: "cpu")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                    Text("\(specs.gpuName) · \(specs.memoryLabel)")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.surface, in: Capsule())
                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
            }
            .padding(.horizontal, 12)
            .padding(.top, 16)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    SettingsSidebarRow(
                        icon: Destination.overview.icon,
                        color: Destination.overview.badgeColor,
                        title: "Overview",
                        selected: selection == .overview,
                        trailingBadge: nil
                    ) {
                        select(.overview)
                    }

                    sidebarSection("WORKSPACE", panes: [.general, .audio])
                    sidebarSection("LOCAL AI", panes: [.speech, .intelligence])
                    sidebarSection("SYSTEM", panes: [.hardware, .about])
                }
                .padding(.horizontal, 8)
            }

            Spacer(minLength: 4)

            VStack(alignment: .leading, spacing: 8) {
                Rectangle().fill(Theme.border).frame(height: 1)

                HStack(spacing: 6) {
                    Circle()
                        .fill(stats.connected ? Theme.live : Theme.subtle.opacity(0.5))
                        .frame(width: 6, height: 6)
                    Text(stats.connected ? "Ollama online · 100% local" : "Ollama offline · Local")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
            }
            .padding(.bottom, 12)
        }
        .frame(width: 214)
        .background(Theme.sidebar)
    }

    private func sidebarSection(_ header: String, panes: [SettingsPane]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(header)
                .font(.system(size: 9.5, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(Theme.subtle)
                .padding(.horizontal, 10)
                .padding(.bottom, 1)

            ForEach(panes) { pane in
                SettingsSidebarRow(
                    icon: pane.icon,
                    color: pane.badgeColor,
                    title: pane.rawValue,
                    selected: selection == .pane(pane),
                    trailingBadge: sidebarBadge(for: pane)
                ) {
                    select(.pane(pane))
                }
            }
        }
    }

    private func sidebarBadge(for pane: SettingsPane) -> String? {
        switch pane {
        case .speech:
            if stats.whisperDownloadingID != nil {
                return stats.whisperDownloadPaused ? "Paused" : "\(Int(stats.whisperDownloadProgress * 100))%"
            }
            return nil
        case .intelligence:
            if stats.pullPaused { return "Paused" }
            if let p = stats.pullProgress, stats.pulling {
                return "\(Int(p * 100))%"
            }
            return stats.connected ? nil : "Off"
        default:
            return nil
        }
    }

    private func select(_ dest: Destination) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) {
            selection = dest
        }
    }

    // MARK: - Right Detail Column

    private var detailColumn: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                SettingsIconBadge(icon: selection.icon, color: selection.badgeColor, size: 28)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(selection.title)
                        .font(.system(size: 16, weight: .bold))
                        .tracking(-0.2)
                        .foregroundStyle(Theme.ink)
                    Text(selection.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(ObsidianPillStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(Theme.card)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 15) {
                    if !errorMessage.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(Theme.recordRed)
                            Text(errorMessage)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.recordRed)
                            Spacer()
                            Button { errorMessage = "" } label: {
                                Image(systemName: "xmark").font(.caption)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(11)
                        .background(Theme.recordRed.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    switch selection {
                    case .overview:
                        overviewBentoHome
                    case .pane(.general):
                        SettingsGeneralPane(store: store) {
                            dismiss()
                            onOpenSetup()
                        }
                    case .pane(.audio):
                        SettingsAudioPane(store: store)
                    case .pane(.speech):
                        SettingsSpeechPane(
                            store: store,
                            stats: stats,
                            specs: specs,
                            importing: $importing,
                            errorMessage: $errorMessage
                        )
                    case .pane(.intelligence):
                        SettingsIntelligencePane(
                            store: store,
                            stats: stats,
                            specs: specs
                        )
                    case .pane(.hardware):
                        SettingsHardwarePane(
                            store: store,
                            stats: stats,
                            specs: specs,
                            storage: storage
                        )
                    case .pane(.about):
                        SettingsAboutPane {
                            dismiss()
                            onOpenSetup()
                        }
                    }
                }
                .padding(20)
            }
            .background(Theme.canvas.opacity(0.45))
        }
    }

    // MARK: - Overview Bento Home

    private var activePairAdvisorText: String {
        let activeWhisper = ModelCatalog.whisper.first { $0.id == selectedWhisperModel }
        let activeOllama = ModelCatalog.ollama.first { $0.id == selectedOllamaModel }
        if let activeWhisper, let activeOllama {
            return specs.combinedPairExplanation(whisper: activeWhisper, ollama: activeOllama)
        }
        return specs.recommendationReason
    }

    private var overviewBentoHome: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Live Download Banner right on Overview when downloading or paused
            if let model = stats.pullingModel, (stats.pulling || stats.pullPaused) {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            ModelProviderIcon(modelName: model, size: 22, active: true)
                            Text(stats.operation.isEmpty ? "Downloading \(model)" : stats.operation)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Spacer()
                            SettingsDownloadControls(
                                progress: stats.pullProgress,
                                isPaused: stats.pullPaused,
                                showPercent: false,
                                onTogglePause: {
                                    if stats.pullPaused { stats.resumeOllamaDownload() } else { stats.pauseOllamaDownload() }
                                },
                                onCancel: { stats.cancelOllamaDownload() }
                            )
                        }
                        if let p = stats.pullProgress {
                            ProgressView(value: p).tint(stats.pullPaused ? Color.orange : Theme.live)
                        }
                    }
                    .padding(12)
                }
            } else if let whisperID = stats.whisperDownloadingID {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            WhisperIcon(size: 22)
                            Text(stats.whisperDownloadPaused ? "Paused Whisper \(Engines.name(whisperID))" : "Downloading Whisper \(Engines.name(whisperID))")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Spacer()
                            SettingsDownloadControls(
                                progress: stats.whisperDownloadProgress,
                                isPaused: stats.whisperDownloadPaused,
                                onTogglePause: {
                                    if stats.whisperDownloadPaused { stats.resumeWhisperDownload() } else { stats.pauseWhisperDownload() }
                                },
                                onCancel: { stats.cancelWhisperDownload() }
                            )
                        }
                        ProgressView(value: stats.whisperDownloadProgress)
                            .tint(stats.whisperDownloadPaused ? Color.orange : Theme.live)
                    }
                    .padding(12)
                }
            }

            // Hero Card: Active Local AI Stack + Hardware-Aware Recommendation Explanation
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Text("ACTIVE AI STACK")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(Theme.subtle)
                    Spacer()
                    HStack(spacing: 5) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.live)
                        Text("100% On-Device · Zero Cloud")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.muted)
                    }
                }

                HStack(spacing: 9) {
                    pipelineButton(
                        role: "Speech",
                        model: Engines.name(selectedWhisperModel),
                        status: stats.whisperDownloadingID != nil
                            ? (stats.whisperDownloadPaused ? "Paused" : "Downloading \(Int(stats.whisperDownloadProgress * 100))%")
                            : "Metal Whisper",
                        healthy: !stats.whisperDownloadPaused,
                        accent: Theme.rose
                    ) {
                        WhisperIcon(size: 26)
                    } action: {
                        select(.pane(.speech))
                    }

                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.subtle)

                    pipelineButton(
                        role: "Intelligence",
                        model: selectedOllamaModel,
                        status: stats.pullPaused
                            ? "Paused"
                            : (stats.connected ? "\(stats.installed.count) local models" : "Offline"),
                        healthy: stats.connected && !stats.pullPaused,
                        accent: Theme.pillIndigo
                    ) {
                        ModelProviderIcon(modelName: selectedOllamaModel, size: 26, active: true)
                    } action: {
                        select(.pane(.intelligence))
                    }
                }

                SettingsHardwareAdvisorBanner(
                    tierTitle: specs.tierTitle,
                    gpuBudget: specs.gpuBudgetLabel,
                    guidance: activePairAdvisorText,
                    accent: Theme.pillIndigo
                )
            }
            .padding(15)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Theme.border, lineWidth: 1))

            // Row 2: Inline Appearance + Live Apple Silicon Pulse
            HStack(alignment: .top, spacing: 13) {
                VStack(alignment: .leading, spacing: 11) {
                    HStack {
                        SettingsIconBadge(icon: "paintbrush.fill", color: Theme.pillBlue, size: 20)
                        Text("Appearance")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Button {
                            select(.pane(.general))
                        } label: {
                            HStack(spacing: 2.5) {
                                Text("General")
                                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.muted)
                        }
                        .buttonStyle(.plain)
                    }

                    AppearancePreviewSelector(selection: $appearanceRaw, compact: true)

                    HStack(spacing: 4) {
                        Text("Playback")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.subtle)
                        Spacer()
                        ForEach(PlaybackMode.allCases) { mode in
                            let active = playbackModeRaw == mode.rawValue
                            Button { playbackModeRaw = mode.rawValue } label: {
                                Text(mode.rawValue)
                                    .font(.system(size: 10, weight: .medium))
                                    .lineLimit(1)
                                    .foregroundStyle(active ? Theme.obsidianFg : Theme.muted)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .background(active ? Theme.obsidian : Theme.surface, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: 162, alignment: .topLeading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Theme.border, lineWidth: 1))

                let gpuFrac = (stats.latest?.gpu ?? 0) / 100.0
                let cpuFrac = (stats.latest?.systemCPU ?? 0) / 100.0
                let memFrac: Double = {
                    guard let used = stats.latest?.systemMemoryUsed, SystemMetrics.totalMemory > 0 else { return 0 }
                    return min(1, Double(used) / Double(SystemMetrics.totalMemory))
                }()

                SettingsTileButton { select(.pane(.hardware)) } content: {
                    VStack(alignment: .leading, spacing: 11) {
                        HStack {
                            SettingsIconBadge(icon: "cpu", color: Theme.pillGreen, size: 20)
                            Text("Apple Silicon")
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                            SettingsThermalPill(thermal: stats.thermal)
                        }

                        HStack(spacing: 14) {
                            compactRing(
                                title: "GPU",
                                value: stats.latest?.gpu.map { String(format: "%.0f%%", $0) } ?? "—",
                                fraction: gpuFrac,
                                color: Theme.gpu
                            )
                            compactRing(
                                title: "CPU",
                                value: stats.latest?.systemCPU.map { String(format: "%.0f%%", $0) } ?? "—",
                                fraction: cpuFrac,
                                color: Theme.cpu
                            )
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Memory")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(Theme.muted)
                                if let used = stats.latest?.systemMemoryUsed {
                                    Text("\(SettingsFormat.memoryBytes(Int64(used))) / \(specs.memoryLabel)")
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .lineLimit(1)
                                } else {
                                    Text("Sampling…")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.subtle)
                                }
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Theme.track)
                                        Capsule()
                                            .fill(memFrac > 0.85 ? Color.orange : Theme.gpu)
                                            .frame(width: max(4, geo.size.width * memFrac))
                                    }
                                }
                                .frame(height: 5)
                                Text("Live charts ›")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Theme.subtle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, minHeight: 162, alignment: .topLeading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Theme.border, lineWidth: 1))
                }
            }

            // Row 3: 3-Column Health Strip (Audio, Storage, Open Source)
            HStack(alignment: .top, spacing: 13) {
                SettingsTileButton { select(.pane(.audio)) } content: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            SettingsIconBadge(icon: "waveform", color: Theme.crimson, size: 22)
                            Spacer()
                            Circle()
                                .fill(micAuth == .authorized ? Theme.live : .orange)
                                .frame(width: 7, height: 7)
                        }
                        Text("Audio & Mic")
                            .font(.system(size: 13, weight: .semibold))
                        Text("\(store.recording.captureMode.shortLabel) · \(micAuth == .authorized ? "Mic ready" : "Check access")")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                    .padding(13)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
                }

                SettingsTileButton { select(.pane(.hardware)) } content: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            SettingsIconBadge(icon: "internaldrive.fill", color: Theme.pillAmber, size: 22)
                            Spacer()
                            if storage.scanned {
                                Text("~\(storage.estimatedHoursRemaining)h")
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                        Text("Storage")
                            .font(.system(size: 13, weight: .semibold))
                        Text(storage.scanned ? "\(SettingsFormat.bytes(storage.marginTotalBytes)) library · \(SettingsFormat.bytes(storage.freeBytes)) free" : "Scanning…")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                    .padding(13)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
                }

                SettingsTileButton { select(.pane(.about)) } content: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            GitHubIcon(size: 22)
                            Spacer()
                            Text("MIT")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.muted)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Theme.surface, in: Capsule())
                        }
                        Text("Open Source")
                            .font(.system(size: 13, weight: .semibold))
                        Text("\(SettingsFormat.appVersionString) · Shortcuts & Docs")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                    .padding(13)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
                }
            }
        }
    }

    private func pipelineButton<Icon: View>(
        role: String,
        model: String,
        status: String,
        healthy: Bool,
        accent: Color,
        @ViewBuilder icon: () -> Icon,
        action: @escaping () -> Void
    ) -> some View {
        let iconView = icon()
        return SettingsTileButton(cornerRadius: 11, action: action) {
            HStack(spacing: 10) {
                iconView
                VStack(alignment: .leading, spacing: 2) {
                    Text(role)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.muted)
                    Text(model)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Circle().fill(healthy ? Theme.live : .orange).frame(width: 5, height: 5)
                        Text(status)
                            .font(.system(size: 10))
                            .foregroundStyle(healthy ? Theme.muted : .orange)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.subtle)
            }
            .padding(10.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface.opacity(0.68), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(accent.opacity(0.22), lineWidth: 1))
        }
    }

    private func compactRing(title: String, value: String, fraction: Double, color: Color) -> some View {
        ZStack {
            Circle().stroke(Theme.track, lineWidth: 5.5)
            Circle()
                .trim(from: 0, to: min(1, max(0.02, fraction)))
                .stroke(color, style: StrokeStyle(lineWidth: 5.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.4), value: fraction)
            VStack(spacing: 0) {
                Text(value)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(title)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Theme.subtle)
            }
        }
        .frame(width: 56, height: 56)
    }
}

private struct SettingsSidebarRow: View {
    let icon: String
    let color: Color
    let title: String
    let selected: Bool
    let trailingBadge: String?
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                SettingsIconBadge(icon: icon, color: color, size: 21)
                Text(title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Theme.ink : Theme.ink.opacity(0.84))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let trailingBadge {
                    Text(trailingBadge)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.surface, in: Capsule())
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Theme.selected : (hovered ? Theme.hover : .clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovered = $0 }
    }
}

private struct SettingsTileButton<Content: View>: View {
    var cornerRadius: CGFloat = 15
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            content()
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(hovered ? Theme.borderStrong : .clear, lineWidth: 1.5)
                )
                .scaleEffect(hovered ? 1.006 : 1.0)
                .animation(.easeOut(duration: 0.14), value: hovered)
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
