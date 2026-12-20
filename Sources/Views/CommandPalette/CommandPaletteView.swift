import SwiftUI

struct CommandPalette: View {
    let store: NoteStore
    @Binding var isPresented: Bool
    var isDark: Bool
    var onOpenSettings: (RuntimeTab) -> Void
    var onOpenSetup: () -> Void
    var onOpenUsage: () -> Void
    var onReplayIntro: () -> Void
    var onToggleInspector: () -> Void
    var onToggleAppearance: () -> Void

    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var hoveredID: String?
    @FocusState private var focused: Bool

    private var items: [PaletteItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)

        var commands: [PaletteItem] = [
            PaletteItem(id: "cmd-new", title: "New meeting note", section: "Commands", kind: .command(icon: "square.and.pencil", shortcut: "⌘N")) {
                if !store.processingAI {
                    store.select(nil)
                }
            },
            PaletteItem(
                id: "cmd-record",
                title: store.recording.isRecording
                    ? "End recording"
                    : (store.hasAudio ? "Continue recording" : "Start recording"),
                section: "Commands",
                kind: .command(
                    icon: store.recording.isRecording ? "stop.circle" : (store.hasAudio ? "mic.badge.plus" : "record.circle"),
                    shortcut: "⌘⇧R"
                )
            ) {
                guard !store.isBusy else { return }
                if store.recording.isRecording {
                    Task { await store.stopRecording() }
                } else if store.hasAudio {
                    Task { await store.continueRecording() }
                } else {
                    Task { await store.startRecording() }
                }
            },
        ]

        if store.recording.isRecording {
            commands.insert(
                PaletteItem(
                    id: "cmd-pause-resume",
                    title: store.recording.isPaused ? "Resume recording" : "Pause recording",
                    section: "Commands",
                    kind: .command(icon: store.recording.isPaused ? "play.circle" : "pause.circle", shortcut: nil)
                ) {
                    guard !store.isBusy else { return }
                    Task { await store.togglePauseRecording() }
                },
                at: 1
            )
        }

        commands.append(contentsOf: [
            PaletteItem(id: "cmd-ollama", title: "Ollama setup & models", section: "Settings", kind: .ollama) {
                onOpenSettings(.ollama)
            },
            PaletteItem(id: "cmd-whisper", title: "Whisper speech models", section: "Settings", kind: .whisper) {
                onOpenSettings(.whisper)
            },
            PaletteItem(id: "cmd-system", title: "Settings & GPU monitor", section: "Settings", kind: .command(icon: "gearshape", shortcut: "⌘,")) {
                onOpenSettings(.system)
            },
            PaletteItem(id: "cmd-wizard", title: "Hardware setup wizard", section: "Settings", kind: .command(icon: "wand.and.stars", shortcut: nil)) {
                onOpenSetup()
            },
            PaletteItem(id: "cmd-theme", title: isDark ? "Switch to Light theme" : "Switch to Dark theme", section: "Settings", kind: .command(icon: isDark ? "sun.max" : "moon", shortcut: nil)) {
                onToggleAppearance()
            },
            PaletteItem(id: "cmd-ask", title: "Ask Margin about meeting", section: "Commands", kind: .command(icon: "bubble.left.and.text.bubble.right", shortcut: "⌘J")) {
                onToggleInspector()
            },
            PaletteItem(id: "cmd-intro", title: "Replay opening animation", section: "Commands", kind: .command(icon: "party.popper", shortcut: nil)) {
                onReplayIntro()
            },
            PaletteItem(id: "cmd-usage", title: "Open Usage Explorer", section: "Views", kind: .command(icon: "chart.bar", shortcut: "⌘⇧U")) {
                onOpenUsage()
            },
            PaletteItem(id: "cmd-view-summary", title: "View Summary", section: "Views", kind: .command(icon: "doc.text", shortcut: "⌘1")) {
                store.viewMode = .summary
            },
            PaletteItem(id: "cmd-view-email", title: "View Email follow up", section: "Views", kind: .command(icon: "envelope", shortcut: "⌘2")) {
                store.viewMode = .emailFollowUp
            },
            PaletteItem(id: "cmd-view-actions", title: "View Action items", section: "Views", kind: .command(icon: "checklist", shortcut: "⌘3")) {
                store.viewMode = .actionItems
            },
            PaletteItem(id: "cmd-view-notes", title: "View Private Notes", section: "Views", kind: .command(icon: "square.and.pencil", shortcut: "⌘4")) {
                store.viewMode = .notes
            },
            PaletteItem(id: "cmd-view-transcript", title: "View Transcript", section: "Views", kind: .command(icon: "waveform", shortcut: "⌘5")) {
                store.viewMode = .transcript
            },
            PaletteItem(id: "cmd-export", title: "Export current note as Markdown", section: "Commands", kind: .command(icon: "square.and.arrow.up", shortcut: nil)) {
                store.saveMarkdownExport()
            },
        ])

        if !q.isEmpty {
            commands = commands.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.section.localizedCaseInsensitiveContains(q) }
        }

        let matchingNotes: [PaletteItem] = store.folders.compactMap { url in
            let title = store.title(url)
            let writing = store.details[url]?.writing ?? ""
            let dateText = store.date(url).formatted(date: .abbreviated, time: .shortened)
            if !q.isEmpty {
                let matchesTitle = title.localizedCaseInsensitiveContains(q)
                let matchesWriting = writing.localizedCaseInsensitiveContains(q)
                if !matchesTitle && !matchesWriting {
                    // Check cached transcript text lightly
                    let tURL = Engines.transcriptFile(url)
                    if let data = try? Data(contentsOf: tURL),
                       let raw = String(data: data, encoding: .utf8),
                       raw.localizedCaseInsensitiveContains(q) {
                        // matched transcript
                    } else {
                        return nil
                    }
                }
            }
            return PaletteItem(
                id: "note-" + url.path,
                title: title,
                section: "Notes",
                kind: .note(subtitle: dateText)
            ) {
                store.select(url)
            }
        }

        let limitedNotes = Array(matchingNotes.prefix(q.isEmpty ? 6 : 12))
        return q.isEmpty ? (commands + limitedNotes) : (limitedNotes + commands)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.22)
                .ignoresSafeArea()
                .onTapGesture { isPresented = false }

            VStack(spacing: 0) {
                // Search input
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.muted)

                    TextField("Search notes, transcripts, or commands…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused($focused)
                        .onSubmit { runSelected() }

                    Text("ESC")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.subtle)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 5))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                Rectangle().fill(Theme.border).frame(height: 1)

                // Results list
                let list = items
                if list.isEmpty {
                    VStack(spacing: 6) {
                        Text("No results for \"\(query)\"")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(Theme.muted)
                        Text("Try searching for a note title, keyword, or command.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.subtle)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                                    let isSelected = index == selectedIndex
                                    let isHovered = hoveredID == item.id
                                    Button {
                                        run(item)
                                    } label: {
                                        HStack(spacing: 10) {
                                            itemIcon(item.kind)
                                                .frame(width: 20, height: 20)

                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(item.title)
                                                    .font(.system(size: 13.5, weight: isSelected ? .medium : .regular))
                                                    .foregroundStyle(Theme.ink)
                                                    .lineLimit(1)
                                                if case .note(let subtitle) = item.kind {
                                                    Text(subtitle)
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(Theme.subtle)
                                                }
                                            }

                                            Spacer()

                                            if case .command(_, let shortcut) = item.kind, let shortcut {
                                                Text(shortcut)
                                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                                    .foregroundStyle(Theme.subtle)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 5))
                                            } else {
                                                Text(item.section)
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(Theme.subtle)
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8)
                                                .fill(isSelected ? Theme.selected : (isHovered ? Theme.hover : .clear))
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                                    .id(item.id)
                                    .onHover { hovering in
                                        hoveredID = hovering ? item.id : (hoveredID == item.id ? nil : hoveredID)
                                    }
                                }
                            }
                            .padding(8)
                        }
                        .frame(maxHeight: 340)
                        .onChange(of: selectedIndex) { _, idx in
                            if list.indices.contains(idx) {
                                proxy.scrollTo(list[idx].id)
                            }
                        }
                    }
                }
            }
            .frame(width: 540)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.borderStrong, lineWidth: 1))
            .shadow(color: .black.opacity(0.28), radius: 32, y: 12)
            .padding(.top, 78)
        }
        .onAppear {
            selectedIndex = 0
            focused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.downArrow) {
            let count = items.count
            if count > 0 { selectedIndex = (selectedIndex + 1) % count }
            return .handled
        }
        .onKeyPress(.upArrow) {
            let count = items.count
            if count > 0 { selectedIndex = (selectedIndex - 1 + count) % count }
            return .handled
        }
        .onKeyPress(.escape) {
            isPresented = false
            return .handled
        }
    }

    @ViewBuilder
    private func itemIcon(_ kind: PaletteItem.Kind) -> some View {
        switch kind {
        case .command(let icon, _):
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.muted)
        case .whisper:
            WhisperIcon(size: 16, inverted: true)
        case .ollama:
            OllamaIcon(size: 16, inverted: true)
        case .note:
            Image(systemName: "doc.text")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.muted)
        }
    }

    private func runSelected() {
        let list = items
        guard list.indices.contains(selectedIndex) else { return }
        run(list[selectedIndex])
    }

    private func run(_ item: PaletteItem) {
        isPresented = false
        item.action()
    }
}
