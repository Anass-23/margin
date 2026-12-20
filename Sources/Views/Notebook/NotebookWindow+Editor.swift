import SwiftUI
import AppKit

/// Dedicated leaf meter view observing `AudioMeterModel` at ~16 Hz so parent windows/editors never re-evaluate on audio ticks.
struct RecordingDockMeterView: View {
    let meters: AudioMeterModel
    let session: RecordingSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                TimelineView(.periodic(from: .now, by: 0.25)) { clock in
                    meterRow(at: clock.date, reducedMotion: true)
                }
            } else {
                TimelineView(.periodic(from: .now, by: 0.2)) { clock in
                    meterRow(at: clock.date, reducedMotion: false)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(meterAccessibilityLabel)
        .accessibilityValue(meterAccessibilityValue)
    }

    @ViewBuilder
    private func meterRow(at now: Date, reducedMotion: Bool) -> some View {
        if session.isPaused {
            let elapsed = session.pausedElapsed ?? 0
            HStack(spacing: 10) {
                Text(AudioPlayerController.formatTime(elapsed))
                    .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.muted)
                    .monospacedDigit()
                    .fixedSize()

                Text("Paused")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.12), in: Capsule())
            }
            .padding(.leading, 8)
            .help("Recording paused. Click Resume when ready to continue.")
        } else {
            let startedAt = session.startedAt ?? now
            let staleMic = now.timeIntervalSince(meters.lastMicBuffer) > 1.2
            let waiting = now.timeIntervalSince(startedAt) < 2.0
            let micLevelValue = staleMic ? Float(0) : meters.micLevel
            let callLevelValue = (session.capturesCallTrack && meters.callReceiving) ? meters.callLevel : Float(0)
            let combinedLevel = max(micLevelValue, callLevelValue)

            HStack(spacing: 10) {
                Text(startedAt, style: .timer)
                    .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                    .monospacedDigit()
                    .fixedSize()

                // Single clean 7-bar live equalizer (reacts to both mic & call audio)
                if reducedMotion {
                    steppedCapsuleMeter(level: combinedLevel, color: Theme.live)
                } else {
                    equalizerBars(level: combinedLevel, color: Theme.live, barCount: 7)
                }

                if session.isSuspendedForSleep || session.micHealth == .suspendedForSleep {
                    Text("Paused")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.orange)
                } else if session.micHealth == .rebuilding || session.tapHealth == .rebuilding {
                    Text("Switching route…")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.muted)
                } else if session.micHealth == .muted {
                    Text("Muted")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.orange)
                } else if session.micHealth == .permissionDenied {
                    Text("Mic off")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.orange)
                } else if case .silentHardware = session.micHealth {
                    Text("No signal")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.orange)
                } else if staleMic && !waiting && !meters.callReceiving {
                    Text("No audio")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.orange)
                }
            }
            .padding(.leading, 8)
            .help(session.activeMicName.isEmpty ? "Recording audio" : "Recording with \(session.activeMicName)")
        }
    }

    private var meterAccessibilityLabel: String {
        let mic = session.activeMicName.isEmpty ? "System default microphone" : session.activeMicName
        return "Recording microphone: \(mic)"
    }

    private var meterAccessibilityValue: String {
        if session.isSuspendedForSleep || session.micHealth == .suspendedForSleep {
            return "Paused for Mac sleep"
        }
        switch session.micHealth {
        case .permissionDenied:
            return "Microphone access is off"
        case .muted:
            return "Microphone is muted"
        case .silentHardware(let micName):
            return "No audio signal from \(micName)"
        case .rebuilding:
            return "Switching audio route"
        case .suspendedForSleep:
            return "Paused for Mac sleep"
        case .healthy:
            if session.tapHealth == .rebuilding {
                return "Switching audio route"
            }
            return session.capturesCallTrack ? "Capturing microphone and call audio" : "Capturing microphone audio"
        }
    }

    private func equalizerBars(level: Float, color: Color, barCount: Int) -> some View {
        let weights: [Float] = barCount == 5
            ? [0.5, 0.9, 1.0, 0.8, 0.45]
            : [0.45, 0.75, 1.0, 0.85, 1.0, 0.7, 0.4]
        let active = level > 0.03
        return HStack(spacing: 2.5) {
            ForEach(0..<weights.count, id: \.self) { i in
                let h = active ? max(4, CGFloat(level * weights[i] * 18)) : 4
                Capsule()
                    .fill(active ? color : Theme.subtle.opacity(0.35))
                    .frame(width: 3, height: h)
                    .animation(.easeOut(duration: 0.1), value: level)
            }
        }
        .frame(height: 18)
    }

    /// Calm 4 Hz static stepped capsule meter rendered when `accessibilityReduceMotion` is enabled.
    private func steppedCapsuleMeter(level: Float, color: Color) -> some View {
        let clamped = min(1, max(0, level))
        let activeSteps = clamped <= 0.03 ? 0 : max(1, min(4, Int(ceil(clamped * 4.0))))
        return HStack(spacing: 3) {
            ForEach(0..<4, id: \.self) { step in
                Capsule()
                    .fill(step < activeSteps ? color : Theme.subtle.opacity(0.32))
                    .frame(width: 6, height: 6)
            }
        }
        .frame(height: 18)
        .transaction { $0.animation = nil }
    }
}

extension NotebookWindow {
    var noteEditor: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Clean formatting & insert toolbar
            noteEditorToolbar

            // Interleaved document blocks with hover gap inserters & live drop lines
            VStack(alignment: .leading, spacing: 0) {
                if !previewingNote, let first = store.draft.blocks.first, !first.isText {
                    BlockGapZone(
                        allowAddText: true,
                        onAddText: {
                            pendingFocusBlockID = store.insertTextBlock(at: 0)
                        },
                        onDropFiles: { urls in
                            store.addAttachments(urls, at: 0)
                        }
                    )
                }

                ForEach(Array(store.draft.blocks.enumerated()), id: \.element.id) { index, block in
                    Group {
                        switch block {
                        case .text(let id, let content):
                            if previewingNote {
                                if !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    MarkdownText(
                                        content,
                                        fontSize: 15,
                                        onToggleChecklist: { lineIdx in toggleChecklistLine(blockID: id, lineIndex: lineIdx) }
                                    )
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                                }
                            } else {
                                let isFirst = index == 0
                                let isOnly = store.draft.blocks.count == 1
                                let placeholder = isFirst
                                    ? "Write your notes here… (⌘V to paste images, or drag & drop files)"
                                    : (index == store.draft.blocks.count - 1 ? "Continue writing…" : "")
                                TextBlockView(
                                    text: content,
                                    onCommit: { newValue in
                                        store.edit { details in
                                            if let idx = details.blocks.firstIndex(where: { $0.id == id }) {
                                                details.blocks[idx] = .text(id: id, content: newValue)
                                            }
                                        }
                                    },
                                    placeholder: placeholder,
                                    minHeight: isOnly ? 160 : 38,
                                    controller: editorController,
                                    shouldAutoFocus: pendingFocusBlockID == id,
                                    onDidAutoFocus: {
                                        if pendingFocusBlockID == id { pendingFocusBlockID = nil }
                                    },
                                    onFocus: { activeBlockID = id },
                                    onPasteImage: { image, offset in
                                        store.insertPastedImage(image, after: id, cursorOffset: offset)
                                    },
                                    onDropFiles: { urls, offset in
                                        store.addAttachments(urls, after: id, cursorOffset: offset)
                                    },
                                    onDeleteBackwardAtStart: {
                                        if let target = store.handleBackspaceAtStart(of: id) {
                                            pendingFocusBlockID = target
                                        }
                                    },
                                    onDeleteForwardAtEnd: {
                                        if let target = store.handleForwardDeleteAtEnd(of: id) {
                                            pendingFocusBlockID = target
                                        }
                                    }
                                )
                            }

                        case .table(let table):
                            EditableTableCard(
                                table: Binding(
                                    get: {
                                        if let match = store.draft.blocks.first(where: { $0.id == table.id }),
                                           case .table(let current) = match { return current }
                                        return table
                                    },
                                    set: { updated in
                                        store.edit { details in
                                            if let idx = details.blocks.firstIndex(where: { $0.id == table.id }) {
                                                details.blocks[idx] = .table(updated)
                                            }
                                        }
                                    }
                                ),
                                canMoveUp: index > 0,
                                canMoveDown: index < store.draft.blocks.count - 1,
                                onMoveUp: { store.moveBlock(id: table.id, offset: -1) },
                                onMoveDown: { store.moveBlock(id: table.id, offset: 1) },
                                onDelete: { store.removeBlock(id: table.id) }
                            )

                        case .code(let snippet):
                            if previewingNote {
                                ReadOnlyCodeCard(code: snippet.code, languageTag: snippet.language)
                            } else {
                                CodeBlockCard(
                                    snippet: snippet,
                                    onCommit: { updated in
                                        store.edit { details in
                                            if let idx = details.blocks.firstIndex(where: { $0.id == snippet.id }) {
                                                details.blocks[idx] = .code(updated)
                                            }
                                        }
                                    },
                                    canMoveUp: index > 0,
                                    canMoveDown: index < store.draft.blocks.count - 1,
                                    onMoveUp: { store.moveBlock(id: snippet.id, offset: -1) },
                                    onMoveDown: { store.moveBlock(id: snippet.id, offset: 1) },
                                    onDelete: { store.removeBlock(id: snippet.id) }
                                )
                            }

                        case .file(let id, let filename):
                            if let url = store.attachmentURL(filename) {
                                if store.isImageAttachment(filename), let img = AttachmentPreviewCache.image(for: url) {
                                    InlineImageBlock(
                                        image: img,
                                        filename: filename,
                                        canMoveUp: index > 0,
                                        canMoveDown: index < store.draft.blocks.count - 1,
                                        onExpand: { previewFileURL = url },
                                        onMoveUp: { store.moveBlock(id: id, offset: -1) },
                                        onMoveDown: { store.moveBlock(id: id, offset: 1) },
                                        onDelete: { store.removeBlock(id: id) }
                                    )
                                } else {
                                    NoteFileRow(
                                        filename: filename,
                                        url: url,
                                        isPDF: store.isPDFAttachment(filename),
                                        sizeLabel: store.attachmentSize(filename),
                                        onPreview: { previewFileURL = url },
                                        onOpenExternal: { NSWorkspace.shared.open(url) },
                                        onDelete: { store.removeBlock(id: id) }
                                    )
                                }
                            }
                        }
                    }

                    // Gap zone after each block: shows "+ Add text" on hover between non-text blocks,
                    // and a crisp live green drop line when dragging a file over any gap!
                    if !previewingNote {
                        let nextIsNonText = (index + 1 < store.draft.blocks.count) && !store.draft.blocks[index + 1].isText
                        let isLastNonText = (index == store.draft.blocks.count - 1) && !block.isText
                        let showTextInserter = (!block.isText && nextIsNonText) || isLastNonText
                        BlockGapZone(
                            allowAddText: showTextInserter,
                            onAddText: {
                                pendingFocusBlockID = store.insertTextBlock(at: index + 1)
                            },
                            onDropFiles: { urls in
                                store.addAttachments(urls, at: index + 1)
                            }
                        )
                    } else if index < store.draft.blocks.count - 1 {
                        Spacer().frame(height: 14)
                    }
                }
            }
        }
    }

    private var canPreviewNote: Bool {
        !store.draft.writing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || store.draft.blocks.contains(where: { !$0.isText })
    }

    var noteEditorToolbar: some View {
        ViewThatFits(in: .horizontal) {
            noteToolbarRow(showInsertLabels: true)
            noteToolbarRow(showInsertLabels: false)
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 1) {
                        noteToolbarControls(showInsertLabels: false)
                    }
                }
                if canPreviewNote {
                    previewToggleButton
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(Theme.sidebar.opacity(0.75), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border, lineWidth: 1))
    }

    private func noteToolbarRow(showInsertLabels: Bool) -> some View {
        HStack(spacing: 1) {
            noteToolbarControls(showInsertLabels: showInsertLabels)
            Spacer(minLength: 6)
            if canPreviewNote {
                previewToggleButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func noteToolbarControls(showInsertLabels: Bool) -> some View {
        if !previewingNote {
            formatTextButton("H1", help: "Heading 1") { editorController.apply(.h1) }
            formatTextButton("H2", help: "Heading 2") { editorController.apply(.h2) }
            formatDivider
            formatIconButton("bold", help: "Bold (⌘B)") { editorController.apply(.bold) }
            formatIconButton("italic", help: "Italic (⌘I)") { editorController.apply(.italic) }
            formatIconButton("chevron.left.forwardslash.chevron.right", help: "Inline code") { editorController.apply(.code) }
            formatDivider
            formatIconButton("list.bullet", help: "Bullet list") { editorController.apply(.bullet) }
            formatIconButton("list.number", help: "Numbered list") { editorController.apply(.numbered) }
            formatIconButton("checklist", help: "Checklist") { editorController.apply(.checklist) }
            formatIconButton("text.quote", help: "Quote") { editorController.apply(.quote) }
            formatDivider
        }

        insertToolbarButton(
            icon: "curlybraces",
            label: "Code",
            showLabel: showInsertLabels,
            help: "Insert syntax-highlighted code snippet",
            accessibilityLabel: "Insert code snippet"
        ) {
            store.insertCode(after: activeBlockID, cursorOffset: editorController.currentCursorOffset)
        }

        insertToolbarButton(
            icon: "tablecells",
            label: "Table",
            showLabel: showInsertLabels,
            help: "Insert table right below your current paragraph",
            accessibilityLabel: "Insert table"
        ) {
            store.insertTable(after: activeBlockID, cursorOffset: editorController.currentCursorOffset)
        }

        insertToolbarButton(
            icon: "paperclip",
            label: "File",
            showLabel: showInsertLabels,
            help: "Insert image, PDF, or file (you can also paste ⌘V or drag & drop)",
            accessibilityLabel: "Attach image, PDF, or file"
        ) {
            pickingNoteFiles = true
        }
    }

    private func insertToolbarButton(
        icon: String,
        label: String,
        showLabel: Bool,
        help: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if showLabel {
                    HStack(spacing: 4) {
                        Image(systemName: icon)
                            .font(.system(size: 11, weight: .medium))
                        Text(label)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 24, height: 24)
                }
            }
            .foregroundStyle(Theme.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(accessibilityLabel)
    }

    private var previewToggleButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                previewingNote.toggle()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: previewingNote ? "pencil" : "eye")
                    .font(.system(size: 10.5, weight: .medium))
                Text(previewingNote ? "Edit" : "Preview")
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(previewingNote ? Theme.ink : Theme.muted)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(previewingNote ? Theme.selected : Theme.surface, in: Capsule())
            .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(previewingNote ? "Switch to editor" : "Preview formatted Markdown & checklists")
        .accessibilityLabel(previewingNote ? "Switch to editor" : "Preview formatted Markdown")
        .accessibilityAddTraits(previewingNote ? .isSelected : [])
    }

    var formatDivider: some View {
        Rectangle()
            .fill(Theme.border)
            .frame(width: 1, height: 14)
            .padding(.horizontal, 3)
    }

    func formatIconButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.muted)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    func formatTextButton(_ label: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(Theme.muted)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    func toggleChecklistLine(blockID: UUID, lineIndex: Int) {
        store.edit { details in
            guard let bIdx = details.blocks.firstIndex(where: { $0.id == blockID }),
                  case .text(let id, let content) = details.blocks[bIdx] else { return }
            var lines = content.components(separatedBy: .newlines)
            guard lines.indices.contains(lineIndex) else { return }
            let line = lines[lineIndex]
            if let range = line.range(of: "- [ ] ") {
                lines[lineIndex].replaceSubrange(range, with: "- [x] ")
            } else if let range = line.range(of: "- [x] ") {
                lines[lineIndex].replaceSubrange(range, with: "- [ ] ")
            } else if let range = line.range(of: "- [X] ") {
                lines[lineIndex].replaceSubrange(range, with: "- [ ] ")
            }
            details.blocks[bIdx] = .text(id: id, content: lines.joined(separator: "\n"))
        }
    }

    private var effectiveMicHealthBannerState: MicHealth {
        if store.recording.isSuspendedForSleep {
            return .suspendedForSleep
        }
        return store.recording.micHealth
    }

    private var hasActiveAudioStatusBanner: Bool {
        if store.recording.isRecording {
            if store.recording.isPaused {
                return !(store.recording.lowDiskWarning ?? "").isEmpty
            }
            if let diskWarning = store.recording.lowDiskWarning, !diskWarning.isEmpty { return true }
            switch effectiveMicHealthBannerState {
            case .permissionDenied, .muted, .silentHardware, .suspendedForSleep:
                return true
            case .healthy, .rebuilding:
                break
            }
            if case .permissionSuspected = store.recording.tapHealth { return true }
            return false
        }
        return store.recoveredRecordingBanner != nil || store.recording.activeCallBanner != nil
    }

    @ViewBuilder
    var audioStatusBanner: some View {
        if hasActiveAudioStatusBanner {
            VStack(spacing: 8) {
                if store.recording.isRecording {
                    if let diskWarning = store.recording.lowDiskWarning, !diskWarning.isEmpty {
                        warningBannerPill(
                            icon: "exclamationmark.triangle.fill",
                            text: diskWarning
                        )
                    }

                    if !store.recording.isPaused {
                        switch effectiveMicHealthBannerState {
                        case .permissionDenied:
                            warningBannerPill(
                                icon: "mic.slash.fill",
                                text: "Microphone access is off. Allow Margin in System Settings.",
                                actionTitle: "Open Settings",
                                action: { store.recording.openMicrophoneSettings() }
                            )
                        case .muted:
                            warningBannerPill(
                                icon: "mic.slash.fill",
                                text: "Microphone is muted in macOS / AirPods. Unmute to capture your voice."
                            )
                        case .silentHardware(let micName):
                            warningBannerPill(
                                icon: "exclamationmark.triangle.fill",
                                text: "No audio signal from \(micName). Check mute switch or input device."
                            )
                        case .suspendedForSleep:
                            warningBannerPill(
                                icon: "moon.zzz.fill",
                                text: "Recording paused for Mac sleep. Resuming audio…"
                            )
                        case .healthy, .rebuilding:
                            EmptyView()
                        }

                        if case .permissionSuspected(let warning) = store.recording.tapHealth {
                            warningBannerPill(
                                icon: "exclamationmark.triangle.fill",
                                text: warning,
                                actionTitle: "Open Settings",
                                action: { store.recording.openSystemAudioSettings() }
                            )
                        }
                    }
                } else {
                    if let recoveredBanner = store.recoveredRecordingBanner {
                        HStack(spacing: 10) {
                            Image(systemName: "waveform.badge.exclamationmark")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.orange)
                            Text(recoveredBanner)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(2)
                            if store.hasAudio {
                                Button("Resume") {
                                    Task { await store.continueRecording() }
                                }
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4.5)
                                .background(Theme.recordRed, in: Capsule())
                                .buttonStyle(.plain)
                                .disabled(store.isBusy)
                                .accessibilityLabel("Resume recovered recording")
                            }
                            if store.hasAudio && store.passages.isEmpty {
                                Button("Transcribe") {
                                    store.dismissRecoveredBanner()
                                    Task { await store.process(withNotes: false) }
                                }
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.obsidianFg)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4.5)
                                .background(Theme.obsidian, in: Capsule())
                                .buttonStyle(.plain)
                                .disabled(store.isBusy)
                                .accessibilityLabel("Transcribe recovered recording")
                            }
                            Button {
                                store.dismissRecoveredBanner()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Theme.subtle)
                                    .frame(width: 18, height: 18)
                            }
                            .buttonStyle(.plain)
                            .help("Dismiss")
                            .accessibilityLabel("Dismiss recovered recording notice")
                        }
                        .padding(.leading, 14)
                        .padding(.trailing, 8)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.orange.opacity(0.4), lineWidth: 1))
                        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                    }

                    if let call = store.recording.activeCallBanner {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(Theme.live)
                                .frame(width: 7, height: 7)
                            Text("\(call.displayLabel) call active")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Button {
                                Task { await store.recordDetectedCall(call) }
                            } label: {
                                HStack(spacing: 5) {
                                    Circle().fill(Theme.recordRed).frame(width: 6.5, height: 6.5)
                                    Text("Record call")
                                }
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.obsidianFg)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4.5)
                                .background(Theme.obsidian, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Record \(call.displayLabel) call")
                            Button {
                                store.recording.dismissCallBanner(for: call.pid)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Theme.subtle)
                                    .frame(width: 18, height: 18)
                            }
                            .buttonStyle(.plain)
                            .help("Dismiss")
                            .accessibilityLabel("Dismiss call banner")
                        }
                        .padding(.leading, 13)
                        .padding(.trailing, 8)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Theme.borderStrong, lineWidth: 1))
                        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
        }
    }

    private func warningBannerPill(
        icon: String,
        text: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(.orange)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.obsidianFg)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Theme.obsidian, in: Capsule())
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.orange.opacity(0.42), lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    var floatingDock: some View {
        if store.recording.isRecording {
            HStack(spacing: 8) {
                RecordingDockMeterView(
                    meters: store.recording.meters,
                    session: store.recording
                )

                if !store.isViewingActiveRecording, let recFolder = store.recording.activeRecordingFolder {
                    Button("Live note") {
                        store.select(recFolder)
                    }
                    .buttonStyle(SoftPillStyle())
                    .accessibilityLabel("Return to live recording note")
                }

                if store.recording.isPaused {
                    Rectangle()
                        .fill(Theme.border)
                        .frame(width: 1, height: 16)

                    Button {
                        inputs.toggle()
                        store.recording.refreshDevices()
                        store.recording.refreshCallDetection()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: store.recording.captureMode.icon)
                                .font(.system(size: 11.5))
                            Text(audioDockLabel)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8.5))
                                .foregroundStyle(Theme.subtle)
                        }
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Change audio mode or microphone before resuming")
                    .accessibilityLabel("Audio input while paused")
                    .accessibilityValue(audioDockLabel)
                    .popover(isPresented: $inputs, arrowEdge: .top) {
                        AudioInputPopover(session: store.recording)
                            .preferredColorScheme(appearance.colorScheme)
                    }

                    Button {
                        Task { await store.resumeRecording() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Resume")
                        }
                    }
                    .buttonStyle(AccentPillStyle(color: Theme.recordRed))
                    .disabled(store.recording.captureMode == .appAndMic && store.recording.selection == nil && store.recording.detectedCall == nil)
                    .help("Resume recording")
                    .accessibilityLabel("Resume recording")
                } else {
                    Button {
                        Task { await store.pauseRecording() }
                    } label: {
                        Image(systemName: "pause.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .frame(width: 30, height: 30)
                            .background(Theme.surface, in: Circle())
                            .overlay(Circle().stroke(Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Pause recording (e.g. for a break)")
                    .accessibilityLabel("Pause recording")
                }

                Button("End") { Task { await store.stopRecording() } }
                    .buttonStyle(ObsidianPillStyle())
                    .accessibilityLabel("End recording")
                    .accessibilityHint("Shortcut Command Shift R")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(Theme.card, in: Capsule())
            .overlay(Capsule().stroke(Theme.borderStrong, lineWidth: 1))
            .shadow(color: .black.opacity(0.14), radius: 18, y: 6)
            .disabled(store.isBusy)
        } else if store.hasAudio {
            MeetingPlaybackBar(
                player: store.audioPlayer,
                onTogglePlay: { store.toggleFullPlayback() },
                onSeek: { store.seekPlayback(to: $0) },
                recordingSession: store.recording,
                onContinueRecording: store.processingAI ? nil : {
                    Task { await store.continueRecording() }
                }
            )
            .disabled(store.recording.isBusyTransitioning)
        } else {
            HStack(spacing: 8) {
                Button {
                    inputs.toggle()
                    store.recording.refreshDevices()
                    store.recording.refreshCallDetection()
                } label: {
                    HStack(spacing: 6) {
                        if store.recording.captureMode != .micOnly, store.recording.detectedCall != nil {
                            Circle()
                                .fill(Theme.live)
                                .frame(width: 6.5, height: 6.5)
                        } else {
                            Image(systemName: store.recording.captureMode.icon)
                                .font(.system(size: 12))
                        }
                        Text(audioDockLabel)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9))
                            .foregroundStyle(Theme.subtle)
                    }
                    .foregroundStyle(Theme.ink)
                    .padding(.leading, 8)
                    .padding(.trailing, 4)
                    .padding(.vertical, 6)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Audio input")
                .accessibilityValue(audioDockLabel)
                .popover(isPresented: $inputs, arrowEdge: .top) {
                    AudioInputPopover(session: store.recording)
                        .preferredColorScheme(appearance.colorScheme)
                }

                Rectangle()
                    .fill(Theme.border)
                    .frame(width: 1, height: 16)

                Button { Task { await store.startRecording() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("Record")
                    }
                }
                .buttonStyle(AccentPillStyle(color: Theme.recordRed))
                .disabled(store.recording.captureMode == .appAndMic && store.recording.selection == nil && store.recording.detectedCall == nil)
                .accessibilityLabel("Start recording")
                .accessibilityHint("Shortcut Command Shift R")
            }
            .padding(.leading, 6)
            .padding(.trailing, 7)
            .padding(.vertical, 6)
            .background(Theme.card, in: Capsule())
            .overlay(Capsule().stroke(Theme.borderStrong, lineWidth: 1))
            .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
            .disabled(store.isBusy)
        }
    }

    var audioDockLabel: String {
        switch store.recording.captureMode {
        case .micOnly:
            return "Solo"
        case .systemAndMic:
            if let call = store.recording.detectedCall {
                return "Meeting · \(call.displayLabel)"
            }
            return "Meeting"
        case .appAndMic:
            if let pid = store.recording.selection, let app = store.recording.apps.first(where: { $0.pid == pid }) {
                return "Focused · \(app.name)"
            }
            if let call = store.recording.detectedCall {
                return "Focused · \(call.displayLabel)"
            }
            return "Focused"
        }
    }
}
