import SwiftUI
import AppKit

extension NotebookWindow {
    var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Translucent pill search bar inside native Liquid Glass sidebar (fixed height prevents theme-switch layout jump)
            HStack(alignment: .center, spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.subtle)
                TextField("Search", text: $store.search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Search notes")
                if !store.search.isEmpty {
                    Button { store.search = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.subtle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                } else {
                    Button { showPalette = true } label: {
                        Text("⌘K")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.subtle)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(Theme.hover, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Open command palette (⌘K)")
                    .accessibilityLabel("Open command palette")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Theme.hover, in: Capsule())
            .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
            .disabled(store.processingAI)

            // Navigation & Notes
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        HoverRow(selected: !showUsage && store.filter == nil) {
                            showUsage = false
                            showChat = false
                            store.filter = nil
                            store.select(store.visibleFolders.first)
                        } content: {
                            HStack(spacing: 8) {
                                Image(systemName: "tray")
                                    .font(.system(size: 13))
                                    .foregroundStyle(!showUsage && store.filter == nil ? Theme.ink : Theme.muted)
                                    .frame(width: 16)
                                Text("All notes")
                                    .font(.system(size: 13, weight: !showUsage && store.filter == nil ? .medium : .regular))
                                Spacer()
                                Text("\(store.folders.count)")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Theme.subtle)
                                    .monospacedDigit()
                            }
                        }

                        HoverRow(selected: showUsage) {
                            showChat = false
                            showUsage = true
                        } content: {
                            HStack(spacing: 8) {
                                Image(systemName: "chart.bar")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(showUsage ? Theme.ink : Theme.muted)
                                    .frame(width: 16)
                                Text("Usage")
                                    .font(.system(size: 13, weight: showUsage ? .medium : .regular))
                                Spacer()
                                Text("Local")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(Theme.subtle)
                            }
                        }
                        .help("Usage explorer (⌘⇧U)")
                    }

                    // Projects
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            HStack(spacing: 5.5) {
                                Image(systemName: "folder")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("Projects")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .foregroundStyle(Theme.subtle)
                            Spacer()
                            Button { projectName = ""; adding = true } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.muted)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("New project")
                            .accessibilityLabel("New project")
                            .disabled(store.processingAI)
                        }
                        .padding(.horizontal, 9)

                        if store.projects.isEmpty {
                            Button { projectName = ""; adding = true } label: {
                                Text("Create a project…")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Theme.subtle)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                            .disabled(store.processingAI)
                        } else {
                            ForEach(store.projects) { project in
                                let active = !showUsage && store.filter == project.id
                                let count = store.meetingCount(in: project.id)
                                HoverRow(selected: active) {
                                    showUsage = false
                                    showChat = false
                                    store.filter = project.id
                                    store.select(store.visibleFolders.first)
                                } content: {
                                    let customTint = project.resolvedColor
                                    HStack(spacing: 8) {
                                        Image(systemName: project.resolvedIcon(active: active))
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(customTint ?? (active ? Theme.ink : Theme.muted))
                                            .frame(width: 16)
                                        Text(project.name)
                                            .font(.system(size: 13, weight: active ? .medium : .regular))
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        if count > 0 {
                                            Text("\(count)")
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundStyle(Theme.subtle)
                                        }
                                    }
                                }
                                .contextMenu {
                                    Button {
                                        renameProjectText = project.name
                                        renamingProject = project
                                    } label: {
                                        Label("Edit Project…", systemImage: "paintbrush")
                                    }
                                    .disabled(store.processingAI)
                                    Divider()
                                    Button(role: .destructive) {
                                        deletingProject = project
                                    } label: {
                                        Label("Delete Project", systemImage: "trash")
                                    }
                                    .disabled(store.processingAI)
                                }
                            }
                        }
                    }

                    // Meeting notes
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5.5) {
                            Image(systemName: "note.text")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Notes")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(Theme.subtle)
                        .padding(.horizontal, 9)

                        if store.visibleFolders.isEmpty {
                            Text(store.search.isEmpty ? "No meetings yet" : "No matching notes")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.subtle)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                        } else {
                            ForEach(store.visibleFolders, id: \.self) { url in
                                let active = !showUsage && store.folder == url
                                let isActivelyRecording = url == store.recording.activeRecordingFolder
                                HoverRow(selected: active) {
                                    showUsage = false
                                    showChat = false
                                    store.select(url)
                                } content: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 5) {
                                            if isActivelyRecording {
                                                Circle()
                                                    .fill(Theme.recordRed)
                                                    .frame(width: 6, height: 6)
                                            }
                                            Text(store.title(url))
                                                .font(.system(size: 13, weight: active ? .medium : .regular))
                                                .foregroundStyle(Theme.ink)
                                                .lineLimit(1)
                                        }
                                        Text(store.date(url).formatted(date: .abbreviated, time: .shortened))
                                            .font(.system(size: 11))
                                            .foregroundStyle(Theme.subtle)
                                    }
                                }
                                .contextMenu {
                                    if !store.projects.isEmpty {
                                        Menu {
                                            Button {
                                                store.assignMeeting(url, to: nil)
                                            } label: {
                                                Label("No Project", systemImage: "tray")
                                            }
                                            Divider()
                                            ForEach(store.projects) { project in
                                                Button {
                                                    store.assignMeeting(url, to: project.id)
                                                } label: {
                                                    if let coloredIcon = project.menuIconImage() {
                                                        Label {
                                                            Text(project.name)
                                                        } icon: {
                                                            Image(nsImage: coloredIcon)
                                                        }
                                                    } else {
                                                        Label(project.name, systemImage: project.resolvedIcon(active: true))
                                                    }
                                                }
                                            }
                                        } label: {
                                            Label("Move to Project", systemImage: "folder")
                                        }
                                        .disabled(store.processingAI)
                                        Divider()
                                    }
                                    Button(role: .destructive) {
                                        deletingMeetingURL = url
                                    } label: {
                                        Label("Move to Trash", systemImage: "trash")
                                    }
                                    .disabled(store.processingAI || isActivelyRecording)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .disabled(store.processingAI)

            runtimeCard
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 10)
    }

    var runtimeCard: some View {
        VStack(alignment: .leading, spacing: 2) {
            Rectangle().fill(Theme.border).frame(height: 1).padding(.bottom, 4)

            // Clean icon-only Theme & Settings actions right above model selectors
            HStack(spacing: 4) {
                IconToolbarButton(
                    icon: isDarkActive ? "sun.max" : "moon",
                    help: isDarkActive ? "Switch to Light theme" : "Switch to Dark theme"
                ) {
                    toggleAppearance()
                }
                IconToolbarButton(icon: "gearshape", help: "Settings (⌘,)") {
                    runtimeTab = .general
                }
                Spacer()
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 2)

            // Live background download progress row (with inline Pause / Resume & Stop controls)
            if let model = stats.pullingModel, (stats.pulling || stats.pullPaused) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Button { runtimeTab = .ollama } label: {
                            HStack(spacing: 6) {
                                if stats.pullPaused {
                                    Image(systemName: "pause.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.orange)
                                } else {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(stats.pullPaused ? "Paused \(model)" : "Pulling \(model)")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: 4)

                        if let p = stats.pullProgress {
                            Text("\(Int(p * 100))%")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(stats.pullPaused ? Color.orange : Theme.muted)
                        }

                        Button {
                            if stats.pullPaused { stats.resumeOllamaDownload() } else { stats.pauseOllamaDownload() }
                        } label: {
                            Image(systemName: stats.pullPaused ? "play.fill" : "pause.fill")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .frame(width: 18, height: 18)
                                .background(Theme.surface, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(stats.pullPaused ? "Resume download" : "Pause download")

                        Button { stats.cancelOllamaDownload() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                                .frame(width: 18, height: 18)
                                .background(Theme.surface, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Stop download")
                    }
                    if let p = stats.pullProgress {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.track)
                                Capsule()
                                    .fill(stats.pullPaused ? Color.orange : Theme.gpu)
                                    .frame(width: max(4, geo.size.width * p))
                            }
                        }
                        .frame(height: 3)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Theme.hover, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if let whisperID = stats.whisperDownloadingID {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Button { runtimeTab = .whisper } label: {
                            HStack(spacing: 6) {
                                if stats.whisperDownloadPaused {
                                    Image(systemName: "pause.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.orange)
                                } else {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(stats.whisperDownloadPaused ? "Paused \(Engines.name(whisperID))" : "Whisper \(Engines.name(whisperID))")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: 4)

                        Text("\(Int(stats.whisperDownloadProgress * 100))%")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(stats.whisperDownloadPaused ? Color.orange : Theme.muted)

                        Button {
                            if stats.whisperDownloadPaused { stats.resumeWhisperDownload() } else { stats.pauseWhisperDownload() }
                        } label: {
                            Image(systemName: stats.whisperDownloadPaused ? "play.fill" : "pause.fill")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .frame(width: 18, height: 18)
                                .background(Theme.surface, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(stats.whisperDownloadPaused ? "Resume download" : "Pause download")

                        Button { stats.cancelWhisperDownload() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                                .frame(width: 18, height: 18)
                                .background(Theme.surface, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Stop download")
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.track)
                            Capsule()
                                .fill(stats.whisperDownloadPaused ? Color.orange : Theme.gpu)
                                .frame(width: max(4, geo.size.width * stats.whisperDownloadProgress))
                        }
                    }
                    .frame(height: 3)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Theme.hover, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Active model quick-switchers (quiet, native sidebar rows)
            HoverRow(selected: false) { runtimeTab = .whisper } content: {
                HStack(spacing: 8) {
                    WhisperIcon(size: 16, inverted: true)
                    Text(Engines.name(selectedWhisperModel))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Spacer()
                    Text("Speech")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.subtle)
                }
            }
            .accessibilityLabel("Whisper speech model")
            .accessibilityValue(Engines.name(selectedWhisperModel))

            HoverRow(selected: false) { runtimeTab = .ollama } content: {
                HStack(spacing: 8) {
                    ModelProviderIcon(modelName: selectedOllamaModel, size: 16, active: true)
                    Text(selectedOllamaModel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Spacer()
                    Circle()
                        .fill(stats.connected ? Theme.live : Theme.subtle.opacity(0.4))
                        .frame(width: 5.5, height: 5.5)
                }
            }
            .accessibilityLabel("Ollama language model")
            .accessibilityValue("\(selectedOllamaModel), \(stats.connected ? "connected" : "offline")")

            // Quiet hardware telemetry footer (no candy bars, subtle monochrome sparkline)
            HoverRow(selected: false) { runtimeTab = .system } content: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("GPU")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.subtle)
                        Text(stats.latest?.gpu.map { String(format: "%.0f%%", $0) } ?? "—")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .monospacedDigit()

                        Spacer()

                        MicroSparkline(values: stats.history.suffix(18).compactMap(\.gpu))
                            .frame(width: 44, height: 12)

                        if stats.thermal == .serious || stats.thermal == .critical {
                            Image(systemName: "thermometer.high")
                                .font(.system(size: 10))
                                .foregroundStyle(.orange)
                        }
                    }

                    HStack(spacing: 0) {
                        let cpu = stats.latest?.systemCPU.map { String(format: "%.0f%%", $0) } ?? "—"
                        let ram = stats.latest?.systemMemoryUsed.map { "\(shortGB($0))/\(shortGB(ProcessInfo.processInfo.physicalMemory))" } ?? "—"
                        Text("CPU \(cpu)  ·  \(ram)")
                        if stats.totalOllamaVRAM > 0 {
                            Text("  ·  \(shortGB(UInt64(stats.totalOllamaVRAM))) GPU")
                        }
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.subtle)
                    .monospacedDigit()
                    .lineLimit(1)
                }
            }
        }
        .padding(.top, 2)
    }
}
