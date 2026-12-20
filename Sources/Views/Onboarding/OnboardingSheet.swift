import SwiftUI

struct OnboardingSheet: View {
    let store: NoteStore
    let stats: RuntimeViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var specs = HardwareSpecs.current()
    @State private var selectedWhisper: WhisperModelSpec
    @State private var selectedOllama: OllamaModelSpec
    @State private var showWhisperPicker = false
    @State private var showOllamaPicker = false
    @State private var settingUp = false
    @State private var setupTask: Task<Void, Never>?
    @State private var statusText = ""
    @State private var errorText = ""

    init(store: NoteStore, stats: RuntimeViewModel) {
        self.store = store
        self.stats = stats
        let detected = HardwareSpecs.current()
        _specs = State(initialValue: detected)
        _selectedWhisper = State(initialValue: detected.recommendedWhisper)
        _selectedOllama = State(initialValue: detected.recommendedOllama)
    }

    private var whisperReady: Bool { selectedWhisper.isInstalled }
    private var ollamaReady: Bool { stats.installed.contains(selectedOllama.id) }
    private var combinedVRAM: Double { selectedWhisper.vramGB + selectedOllama.vramGB }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    // Header
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            HStack(spacing: 5) {
                                Image(systemName: "cpu")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("HARDWARE SETUP")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .tracking(0.8)
                            }
                            .foregroundStyle(Theme.muted)

                            Text("\(specs.tierTitle) · \(specs.gpuBudgetLabel)")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(Theme.ink.opacity(0.85))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Theme.card, in: Capsule())
                                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                        }

                        Text("Configured for your Mac")
                            .font(.system(size: 25, weight: .bold))
                            .tracking(-0.5)

                        Text(specs.recommendationReason)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                            .lineSpacing(3)
                    }

                    // Hardware specs grid
                    HStack(spacing: 10) {
                        specTile("Chip / GPU", specs.gpuName, icon: "cpu")
                        specTile("Unified Memory", specs.memoryLabel, icon: "memorychip")
                        specTile("CPU Cores", "\(specs.cpuCores) cores", icon: "square.grid.2x2")
                        specTile("Free Storage", "\(Int(specs.freeDiskGB)) GB", icon: "internaldrive")
                    }

                    // Recommended model pair with live explanations
                    VStack(spacing: 10) {
                        // Whisper card
                        VStack(alignment: .leading, spacing: 9) {
                            HStack(spacing: 12) {
                                WhisperIcon(size: 36)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text("Whisper · Speech")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(Theme.subtle)
                                        ModelFitBadge(fit: specs.fit(forWhisper: selectedWhisper))
                                    }
                                    Button { showWhisperPicker.toggle() } label: {
                                        HStack(spacing: 5) {
                                            Text(selectedWhisper.label)
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundStyle(Theme.ink)
                                            Image(systemName: "chevron.up.chevron.down")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(Theme.subtle)
                                        }
                                        .padding(.vertical, 2)
                                    }
                                    .buttonStyle(.plain)
                                    .popover(isPresented: $showWhisperPicker, arrowEdge: .bottom) {
                                        whisperPickerPopover
                                    }

                                    SettingsModelSpecsRow(
                                        ramLabel: "~\(Int(selectedWhisper.vramGB)) GB VRAM",
                                        diskLabel: "\(selectedWhisper.diskLabel) disk",
                                        fit: specs.fit(forWhisper: selectedWhisper)
                                    )
                                }
                                Spacer()
                                statusPill(ready: whisperReady, readyText: "Installed", pendingText: "Download")
                            }

                            Text(specs.explanation(forWhisper: selectedWhisper))
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.muted)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .padding(14)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))

                        // Ollama card
                        VStack(alignment: .leading, spacing: 9) {
                            HStack(spacing: 12) {
                                ModelProviderIcon(modelName: selectedOllama.id, size: 36, active: true)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text("Ollama · Notes & Ask")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(Theme.subtle)
                                        ModelFitBadge(fit: specs.fit(forOllama: selectedOllama))
                                        ModalityBadge(modality: selectedOllama.modality)
                                    }
                                    Button { showOllamaPicker.toggle() } label: {
                                        HStack(spacing: 5) {
                                            Text(selectedOllama.id)
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundStyle(Theme.ink)
                                            Image(systemName: "chevron.up.chevron.down")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(Theme.subtle)
                                        }
                                        .padding(.vertical, 2)
                                    }
                                    .buttonStyle(.plain)
                                    .popover(isPresented: $showOllamaPicker, arrowEdge: .bottom) {
                                        ollamaPickerPopover
                                    }

                                    SettingsModelSpecsRow(
                                        ramLabel: "~\(Int(selectedOllama.vramGB)) GB RAM",
                                        diskLabel: "\(selectedOllama.diskLabel) disk",
                                        fit: specs.fit(forOllama: selectedOllama)
                                    )
                                }
                                Spacer()
                                if !stats.connected {
                                    if stats.installation.isInstalled {
                                        Button(stats.startingOllama ? "Starting…" : "Start") {
                                            Task { await stats.startOllama() }
                                        }
                                        .buttonStyle(SoftPillStyle())
                                        .disabled(stats.startingOllama)
                                    } else {
                                        Button("Install") {
                                            if let url = URL(string: "https://ollama.com/download/mac") {
                                                NSWorkspace.shared.open(url)
                                            }
                                        }
                                        .buttonStyle(SoftPillStyle())
                                    }
                                } else {
                                    statusPill(ready: ollamaReady, readyText: "Installed", pendingText: "Download")
                                }
                            }

                            Text(specs.explanation(forOllama: selectedOllama))
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.muted)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .padding(14)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))
                    }

                    // Combined memory budget bar with dynamic explanation
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Estimated combined memory")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.muted)
                            Spacer()
                            Text("~\(Int(combinedVRAM)) GB of \(specs.memoryLabel)")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.ink)
                        }
                        let ratio = min(1, combinedVRAM / max(1, specs.memoryGB))
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.track)
                                Capsule()
                                    .fill(ratio > 0.75 ? Color.orange : Theme.gpu)
                                    .frame(width: max(8, geo.size.width * ratio))
                            }
                        }
                        .frame(height: 6)

                        Text(specs.combinedPairExplanation(whisper: selectedWhisper, ollama: selectedOllama))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)

                        Text("You can switch or download any Whisper or Ollama model anytime in Settings (⌘,).")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.subtle)
                    }
                    .padding(14)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))

                    // Live download progress if active
                    if isDownloading {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(activeProgressLabel)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                Button("Stop") {
                                    cancelSetup()
                                }
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.recordRed)
                                .buttonStyle(.plain)
                                .help("Cancel active download")
                            }
                            if let p = activeProgressFraction {
                                ProgressView(value: p).tint(Theme.live)
                            }
                        }
                        .padding(12)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
                    }

                    if !errorText.isEmpty {
                        Text(errorText)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.recordRed)
                    }
                }
                .padding(24)
            }
            .background(Theme.sidebar)

            // Footer actions
            HStack {
                Button(isDownloading ? "Continue in background" : "Skip for now") {
                    UserDefaults.standard.set(true, forKey: "hasCompletedSetup")
                    dismiss()
                }
                .buttonStyle(SoftPillStyle())

                Spacer()

                Button(primaryActionLabel) {
                    setupTask = Task { await runSetup() }
                }
                .buttonStyle(ObsidianPillStyle())
                .disabled(isDownloading)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .background(Theme.card)
            .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
        }
        .frame(minWidth: 520, idealWidth: 600, minHeight: 420, idealHeight: 660)
        .task { await stats.refresh() }
    }

    private var isDownloading: Bool {
        settingUp || stats.whisperDownloadingID != nil || stats.pulling
    }

    private func cancelSetup() {
        setupTask?.cancel()
        setupTask = nil
        if stats.whisperDownloadingID != nil {
            stats.cancelWhisperDownload()
        }
        if stats.pulling || stats.pullPaused {
            stats.cancelOllamaDownload()
        }
        settingUp = false
        statusText = ""
        errorText = ""
    }

    private var primaryActionLabel: String {
        if settingUp { return "Setting up…" }
        let needsWhisper = !whisperReady
        let needsOllama = stats.connected && !ollamaReady
        if needsWhisper || needsOllama { return "Download & set up" }
        return "Use recommended setup"
    }

    private var activeProgressLabel: String {
        if let id = stats.whisperDownloadingID {
            let pct = Int(stats.whisperDownloadProgress * 100)
            return "Downloading Whisper \(Engines.name(id)) · \(pct)%"
        }
        if stats.pulling && !stats.operation.isEmpty {
            return stats.operation
        }
        return statusText.isEmpty ? "Configuring models…" : statusText
    }

    private var activeProgressFraction: Double? {
        if stats.whisperDownloadingID != nil { return stats.whisperDownloadProgress }
        if stats.pulling { return stats.pullProgress }
        return nil
    }

    private func runSetup() async {
        settingUp = true
        errorText = ""
        defer { settingUp = false }

        do {
            if !whisperReady {
                statusText = "Downloading Whisper \(selectedWhisper.label)…"
                try await stats.downloadWhisper(selectedWhisper)
            }
            store.setEngine("whisperModel", selectedWhisper.id)

            if stats.connected {
                if !ollamaReady {
                    statusText = "Pulling Ollama \(selectedOllama.id)…"
                    await stats.install(selectedOllama.id)
                    if !stats.installed.contains(selectedOllama.id) && !stats.operation.isEmpty {
                        errorText = stats.operation
                        return
                    }
                }
                store.setEngine("ollamaModel", selectedOllama.id)
            } else if let fallback = stats.installed.first {
                store.setEngine("ollamaModel", fallback)
            }

            UserDefaults.standard.set(true, forKey: "hasCompletedSetup")
            dismiss()
        } catch is CancellationError {
            // User intentionally stopped the download
        } catch {
            if !Task.isCancelled {
                errorText = error.localizedDescription
            }
        }
    }

    private var whisperPickerPopover: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("CHOOSE WHISPER MODEL")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.subtle)
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 4)

            ForEach(ModelCatalog.whisper) { item in
                let isSelected = item.id == selectedWhisper.id
                let fit = specs.fit(forWhisper: item)
                HoverRow(selected: isSelected) {
                    selectedWhisper = item
                    showWhisperPicker = false
                } content: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.label)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.ink)
                                ModelFitBadge(fit: fit)
                                if item.isInstalled {
                                    Text("Installed")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(Theme.live)
                                }
                            }
                            Text(item.tagline)
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 12)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("~\(Int(item.vramGB)) GB RAM")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(Theme.ink)
                            Text(item.diskLabel)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(Theme.subtle)
                        }
                        .fixedSize()
                        Image(systemName: "checkmark")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isSelected ? Theme.ink : .clear)
                            .frame(width: 14)
                    }
                }
            }
        }
        .padding(8)
        .frame(width: 460)
        .background(Theme.card)
    }

    private var ollamaPickerPopover: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("CHOOSE OLLAMA MODEL")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.subtle)
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 4)

            let sortedModels = ModelCatalog.ollama.sorted { lhs, rhs in
                let lRank = specs.fit(forOllama: lhs).sortRank
                let rRank = specs.fit(forOllama: rhs).sortRank
                if lRank != rRank { return lRank < rRank }
                return lhs.vramGB > rhs.vramGB
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(sortedModels) { item in
                        let isSelected = item.id == selectedOllama.id
                        let installed = stats.installed.contains(item.id)
                        let fit = specs.fit(forOllama: item)
                        HoverRow(selected: isSelected) {
                            selectedOllama = item
                            showOllamaPicker = false
                        } content: {
                            HStack(spacing: 10) {
                                ModelProviderIcon(modelName: item.id, size: 26, active: isSelected)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(item.id)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(Theme.ink)
                                        ModalityBadge(modality: item.modality)
                                        ModelFitBadge(fit: fit)
                                        if installed {
                                            Text("Installed")
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(Theme.live)
                                        }
                                    }
                                    Text(item.tagline)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.muted)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 12)
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("~\(Int(item.vramGB)) GB RAM")
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .foregroundStyle(Theme.ink)
                                    Text(item.diskLabel)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(Theme.subtle)
                                }
                                .fixedSize()
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(isSelected ? Theme.ink : .clear)
                                    .frame(width: 14)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 380)
        }
        .padding(8)
        .frame(width: 540)
        .background(Theme.card)
    }

    private func specTile(_ label: String, _ value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 10)).foregroundStyle(Theme.subtle)
                Text(label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.subtle)
            }
            Text(value)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
    }

    private func statusPill(ready: Bool, readyText: String, pendingText: String, warning: Bool = false) -> some View {
        Text(ready ? readyText : pendingText)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(ready ? Theme.live : (warning ? .orange : Theme.muted))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                (ready ? Theme.live : (warning ? Color.orange : Theme.subtle)).opacity(0.10),
                in: Capsule()
            )
    }
}
