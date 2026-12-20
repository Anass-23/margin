import SwiftUI
import AppKit

enum ActionItemFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case open = "Open"
    case done = "Done"
    var id: String { rawValue }
}

extension NotebookWindow {
    // MARK: - Notes View (Private Notes Only — Clean & Focused)

    var noteBody: some View {
        VStack(alignment: .leading, spacing: 22) {
            noteEditor

            if !store.unplacedAttachments.isEmpty {
                let imageFiles = store.unplacedAttachments.filter { store.isImageAttachment($0) }
                let pdfFiles = store.unplacedAttachments.filter { store.isPDFAttachment($0) }
                let otherFiles = store.unplacedAttachments.filter { !store.isImageAttachment($0) && !store.isPDFAttachment($0) }

                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        HStack(spacing: 6) {
                            Image(systemName: "paperclip")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.muted)
                            Text("Files & images")
                                .font(.system(size: 15, weight: .semibold))
                        }
                        Spacer()
                        Text("\(store.unplacedAttachments.count)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.subtle)
                            .monospacedDigit()
                    }

                    if !imageFiles.isEmpty {
                        FlowLayout(spacing: 10) {
                            ForEach(imageFiles, id: \.self) { file in
                                if let url = store.attachmentURL(file), let img = AttachmentPreviewCache.image(for: url) {
                                    ZStack(alignment: .topTrailing) {
                                        Button { previewFileURL = url } label: {
                                            Image(nsImage: img)
                                                .resizable()
                                                .aspectRatio(contentMode: .fill)
                                                .frame(width: 120, height: 86)
                                                .clipShape(RoundedRectangle(cornerRadius: 9))
                                                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border, lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                        .help("Preview \(file)")
                                        .accessibilityLabel("Preview image \(file)")

                                        Button { store.removeAttachment(file) } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.system(size: 14))
                                                .foregroundStyle(Theme.obsidianFg, Theme.obsidian)
                                        }
                                        .buttonStyle(.plain)
                                        .offset(x: 4, y: -4)
                                        .help("Remove image")
                                        .accessibilityLabel("Remove image \(file)")
                                    }
                                    .padding(.top, 4)
                                    .padding(.trailing, 4)
                                }
                            }
                        }
                    }

                    if !pdfFiles.isEmpty || !otherFiles.isEmpty {
                        VStack(spacing: 8) {
                            ForEach(pdfFiles + otherFiles, id: \.self) { file in
                                if let url = store.attachmentURL(file) {
                                    NoteFileRow(
                                        filename: file,
                                        url: url,
                                        isPDF: store.isPDFAttachment(file),
                                        sizeLabel: store.attachmentSize(file),
                                        onPreview: { previewFileURL = url },
                                        onOpenExternal: { NSWorkspace.shared.open(url) },
                                        onDelete: { store.removeAttachment(file) }
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(.top, 12)
                .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
            }
        }
    }

    // MARK: - Summary View (Editorial Native Layout)

    @ViewBuilder
    var summaryBody: some View {
        if let report = store.report, !report.isEmpty {
            VStack(alignment: .leading, spacing: 26) {
                // Executive overview paragraph
                if !report.summary.isEmpty {
                    Text(report.summary)
                        .font(.system(size: 14.5))
                        .lineSpacing(5.5)
                        .foregroundStyle(Theme.ink.opacity(0.90))
                        .textSelection(.enabled)
                }

                // Decisions (clean editorial bullet list)
                if !report.decisions.isEmpty {
                    VStack(alignment: .leading, spacing: 11) {
                        HStack(spacing: 7) {
                            Capsule()
                                .fill(Theme.rose)
                                .frame(width: 4, height: 14)
                            Text("Decisions")
                                .font(.system(size: 15.5, weight: .semibold))
                                .tracking(-0.2)
                                .foregroundStyle(Theme.ink)
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(report.decisions) { d in
                                HStack(alignment: .top, spacing: 10) {
                                    Circle()
                                        .fill(decisionDotColor(d.status))
                                        .frame(width: 5, height: 5)
                                        .padding(.top, 8)

                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                                            Text(d.title)
                                                .font(.system(size: 14.5))
                                                .foregroundStyle(Theme.ink.opacity(0.92))
                                                .lineSpacing(3.5)
                                                .textSelection(.enabled)

                                            if d.status != .accepted {
                                                decisionBadge(d.status)
                                            }
                                        }

                                        if !d.rationale.isEmpty {
                                            Text(d.rationale)
                                                .font(.system(size: 13))
                                                .foregroundStyle(Theme.muted)
                                                .lineSpacing(3)
                                                .textSelection(.enabled)
                                        }

                                        if let idx = d.passage, store.passages.indices.contains(idx) {
                                            passageChip(store.passages[idx], quote: d.quote)
                                                .padding(.top, 2)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                }

                // Action items (interactive check circles + colored @Owner mentions)
                if !report.actionItems.isEmpty {
                    VStack(alignment: .leading, spacing: 11) {
                        HStack(alignment: .center) {
                            HStack(spacing: 7) {
                                Capsule()
                                    .fill(Theme.pillGreen)
                                    .frame(width: 4, height: 14)
                                Text("Action items")
                                    .font(.system(size: 15.5, weight: .semibold))
                                    .tracking(-0.2)
                                    .foregroundStyle(Theme.ink)
                            }
                            Spacer()
                            Button {
                                store.viewMode = .actionItems
                            } label: {
                                HStack(spacing: 3) {
                                    let doneCount = report.actionItems.filter(\.completed).count
                                    Text(doneCount > 0 ? "\(doneCount)/\(report.actionItems.count) done" : "Manage")
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 9, weight: .semibold))
                                }
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.subtle)
                            }
                            .buttonStyle(.plain)
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(report.actionItems) { item in
                                actionItemRow(item, allowDelete: false)
                            }
                        }
                    }
                }

                // Open questions
                if !report.openQuestions.isEmpty {
                    VStack(alignment: .leading, spacing: 11) {
                        HStack(spacing: 7) {
                            Capsule()
                                .fill(Theme.pillAmber)
                                .frame(width: 4, height: 14)
                            Text("Open questions")
                                .font(.system(size: 15.5, weight: .semibold))
                                .tracking(-0.2)
                                .foregroundStyle(Theme.ink)
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(report.openQuestions) { q in
                                HStack(alignment: .top, spacing: 9) {
                                    Image(systemName: "questionmark.circle")
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(Theme.subtle)
                                        .padding(.top, 2.5)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(q.question)
                                            .font(.system(size: 14))
                                            .foregroundStyle(Theme.ink.opacity(0.92))
                                            .lineSpacing(3)
                                            .textSelection(.enabled)
                                        if !q.context.isEmpty {
                                            Text(q.context)
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(Theme.muted)
                                                .textSelection(.enabled)
                                        }
                                        if let idx = q.passage, store.passages.indices.contains(idx) {
                                            passageChip(store.passages[idx], quote: q.context)
                                                .padding(.top, 2)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                }

                // Mentioned tools & references
                if !report.references.isEmpty {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("References")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.muted)

                        FlowLayout(spacing: 6) {
                            ForEach(report.references, id: \.self) { ref in
                                let tint = OwnerBadgeColor.color(for: ref)
                                Text(ref)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(tint)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(tint.opacity(0.10), in: Capsule())
                                    .overlay(Capsule().stroke(tint.opacity(0.22), lineWidth: 1))
                            }
                        }
                    }
                }
            }
        } else {
            emptyAIView(
                icon: "doc.text.fill",
                accent: Theme.rose,
                title: "Turn the chatter into a crisp summary",
                subtitle: "Decisions, action items, and takeaways, cooked up 100% locally on your Mac.",
                primaryTitle: "Build summary",
                primaryIcon: "bolt.fill",
                showTemplatePicker: true
            ) {
                Task { await store.process(withNotes: true) }
            }
        }
    }

    // MARK: - Action Items View (Dedicated Focus Workspace)

    var actionItemsBody: some View {
        let items = store.report?.actionItems ?? []
        let doneCount = items.filter(\.completed).count
        let filtered: [ActionItem] = switch actionFilter {
        case .all: items
        case .open: items.filter { !$0.completed }
        case .done: items.filter(\.completed)
        }

        return VStack(alignment: .leading, spacing: 20) {
            if !items.isEmpty {
                // Calm progress & filter bar
                HStack(spacing: 10) {
                    HStack(spacing: 2) {
                        ForEach(ActionItemFilter.allCases) { option in
                            let selected = actionFilter == option
                            Button {
                                actionFilter = option
                            } label: {
                                Text(option.rawValue)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(selected ? Theme.ink : Theme.muted)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4.5)
                                    .background(selected ? Theme.card : .clear, in: Capsule())
                                    .shadow(color: selected ? .black.opacity(0.06) : .clear, radius: 2, y: 1)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(Theme.surface, in: Capsule())
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))

                    Spacer()

                    Text("\(doneCount)/\(items.count) completed")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.subtle)
                        .monospacedDigit()

                    Button {
                        copyText(store.exportActionItemsMarkdown())
                    } label: {
                        Label(copiedFeedback ? "Copied" : "Copy list", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(SoftPillStyle())
                }

                // Progress line (GPU-scaled so checking items never triggers ScrollView re-layout)
                let frac = items.isEmpty ? 0 : CGFloat(doneCount) / CGFloat(items.count)
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.track)
                    Capsule()
                        .fill(Theme.live)
                        .scaleEffect(x: frac, y: 1, anchor: .leading)
                        .opacity(frac > 0 ? 1 : 0)
                        .animation(.easeOut(duration: 0.2), value: doneCount)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 3)
                .clipShape(Capsule())

                if filtered.isEmpty {
                    Text(actionFilter == .open ? "All action items are completed." : "No completed action items yet.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.subtle)
                        .padding(.vertical, 8)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(filtered) { item in
                            actionItemRow(item, allowDelete: true)
                        }
                    }
                }
            } else if store.report == nil {
                emptyAIView(
                    icon: "checklist",
                    accent: Theme.pillGreen,
                    title: "Catch every \"I'll handle that\"",
                    subtitle: "Pull commitments, owners, and due dates straight from your call and notes.",
                    primaryTitle: "Pull action items",
                    primaryIcon: "checklist",
                    showTemplatePicker: false
                ) {
                    Task {
                        await store.process(withNotes: true)
                        store.viewMode = .actionItems
                    }
                }
            } else {
                Text("No action items were detected in this meeting. Add one below.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.subtle)
                    .padding(.vertical, 4)
            }

            // Inline quick-add action item bar
            HStack(spacing: 8) {
                Image(systemName: "plus.circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.subtle)

                TextField("Add an action item…", text: $newActionTask)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .onSubmit { commitNewActionItem() }

                TextField("@owner", text: $newActionOwner)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 96)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.card, in: Capsule())
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                    .onSubmit { commitNewActionItem() }

                if !newActionTask.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Add") { commitNewActionItem() }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.obsidianFg)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(Theme.obsidian, in: Capsule())
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Theme.surface.opacity(0.65), in: Capsule())
            .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
        }
    }

    func commitNewActionItem() {
        let task = newActionTask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { return }
        let owner = newActionOwner
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        store.addActionItem(task: task, owner: owner)
        newActionTask = ""
        newActionOwner = ""
    }

    // MARK: - Email Follow Up View

    @ViewBuilder
    var emailFollowUpBody: some View {
        if let email = store.report?.followUpEmail, !email.isEmpty {
            VStack(alignment: .leading, spacing: 18) {
                // Clean tone & action strip
                HStack(spacing: 8) {
                    HStack(spacing: 2) {
                        ForEach(EmailTone.allCases) { tone in
                            let selected = email.tone == tone
                            Button {
                                selectedEmailTone = tone
                                Task { await store.generateFollowUpEmail(tone: tone) }
                            } label: {
                                Text(tone.rawValue)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(selected ? Theme.ink : Theme.muted)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4.5)
                                    .background(selected ? Theme.card : .clear, in: Capsule())
                                    .shadow(color: selected ? .black.opacity(0.06) : .clear, radius: 2, y: 1)
                            }
                            .buttonStyle(.plain)
                            .disabled(store.processingAI)
                        }
                    }
                    .padding(3)
                    .background(Theme.surface, in: Capsule())
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))

                    Spacer()

                    Button {
                        copyText(store.exportFollowUpEmailText())
                    } label: {
                        Label(copiedFeedback ? "Copied" : "Copy email", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(SoftPillStyle())

                    Button {
                        store.openFollowUpInMail()
                    } label: {
                        Label("Open in Mail", systemImage: "paperplane.fill")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(AccentPillStyle(color: Theme.pillBlue))
                }

                // Native editable email compose sheet
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        Text("Subject")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.subtle)
                            .frame(width: 52, alignment: .leading)

                        TextField(
                            "Follow-up subject",
                            text: Binding(
                                get: { store.report?.followUpEmail?.subject ?? "" },
                                set: { store.updateFollowUpEmail(subject: $0) }
                            )
                        )
                        .textFieldStyle(.plain)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)

                    Rectangle()
                        .fill(Theme.border)
                        .frame(height: 1)

                    TextEditor(
                        text: Binding(
                            get: { store.report?.followUpEmail?.body ?? "" },
                            set: { store.updateFollowUpEmail(body: $0) }
                        )
                    )
                    .font(.system(size: 14))
                    .lineSpacing(4.5)
                    .foregroundStyle(Theme.ink.opacity(0.92))
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .frame(minHeight: 340)
                }
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.border, lineWidth: 1))
            }
        } else {
            VStack(alignment: .leading, spacing: 18) {
                PlayfulEmptyBadge(icon: "envelope.fill", color: Theme.pillBlue)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Skip the blank-email stare")
                        .font(.system(size: 18, weight: .semibold))
                        .tracking(-0.3)
                    Text("Draft a clean, ready-to-send recap with decisions and next steps while keeping private notes locked away.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.muted)
                        .lineSpacing(3.5)
                }

                HStack(spacing: 10) {
                    HStack(spacing: 2) {
                        ForEach(EmailTone.allCases) { tone in
                            let selected = selectedEmailTone == tone
                            Button {
                                selectedEmailTone = tone
                            } label: {
                                Text(tone.rawValue)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(selected ? Theme.ink : Theme.muted)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5.5)
                                    .background(selected ? Theme.card : .clear, in: Capsule())
                                    .shadow(color: selected ? .black.opacity(0.06) : .clear, radius: 2, y: 1)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(Theme.surface, in: Capsule())
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))

                    Button {
                        Task { await store.generateFollowUpEmail(tone: selectedEmailTone) }
                    } label: {
                        Label("Draft follow-up", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(AccentPillStyle(color: Theme.pillBlue))
                    .disabled(store.processingAI || !canSynthesizeCurrentMeeting)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
        }
    }

    // MARK: - Transcript View (Editorial Turns + Speaker Filter + Search Highlighting)

    var transcriptBody: some View {
        let query = transcriptSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasMic = store.passages.contains { $0.source == "Microphone" }
        let hasCall = store.passages.contains { $0.source != "Microphone" }
        let showSpeakerFilter = hasMic && hasCall
        let effectiveFilter: TranscriptSpeakerFilter = showSpeakerFilter ? transcriptSpeakerFilter : .all

        let displayedPassages: [Passage] = store.passages.filter { p in
            let matchesSpeaker: Bool = switch effectiveFilter {
            case .all: true
            case .you: p.source == "Microphone"
            case .call: p.source != "Microphone"
            }
            guard matchesSpeaker else { return false }
            guard !query.isEmpty else { return true }
            return p.text.localizedCaseInsensitiveContains(query)
                || displaySpeaker(p.source).localizedCaseInsensitiveContains(query)
        }
        let turns = TranscriptTurnGroup.group(displayedPassages)

        return VStack(alignment: .leading, spacing: 18) {
            if store.passages.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    PlayfulEmptyBadge(
                        icon: "waveform",
                        color: store.isViewingActiveRecording ? Theme.live : Theme.crimson
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        Text(store.isViewingActiveRecording
                             ? (store.recording.liveStatus.isEmpty ? "Listening for speech…" : store.recording.liveStatus)
                             : (store.hasAudio ? "Ready when you are" : "No recording yet"))
                            .font(.system(size: 18, weight: .semibold))
                            .tracking(-0.3)
                        Text(store.isViewingActiveRecording
                            ? "Live passages from local Whisper (\(Engines.name(selectedWhisperModel))) will stream here as you speak."
                            : (store.hasAudio
                                ? "Run local Whisper for a speaker-labeled transcript you can search, click, and play back, or press play below right now."
                                : "Hit Record on the bottom bar to capture your call and get a timestamped local transcript."))
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.muted)
                            .lineSpacing(3.5)
                    }
                    if store.hasAudio && !store.isViewingActiveRecording {
                        Button {
                            store.startTranscription(force: false)
                        } label: {
                            Label("Transcribe recording", systemImage: "waveform")
                        }
                        .buttonStyle(AccentPillStyle(color: Theme.crimson))
                        .disabled(store.processingAI)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
            } else {
                // Unified editorial control bar
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.subtle)
                        TextField("Search transcript…", text: $transcriptSearch)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                        if !transcriptSearch.isEmpty {
                            Button { transcriptSearch = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Theme.subtle)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6.5)
                    .frame(maxWidth: 230)
                    .background(Theme.surface, in: Capsule())
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))

                    if showSpeakerFilter {
                        HStack(spacing: 2) {
                            ForEach(TranscriptSpeakerFilter.allCases) { option in
                                let active = effectiveFilter == option
                                Button {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        transcriptSpeakerFilter = option
                                    }
                                } label: {
                                    Text(option.label)
                                        .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? Theme.ink : Theme.muted)
                                        .padding(.horizontal, 9.5)
                                        .padding(.vertical, 4.5)
                                        .background(active ? Theme.card : Color.clear, in: Capsule())
                                        .shadow(color: active ? .black.opacity(0.06) : .clear, radius: 2, y: 0.5)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(2.5)
                        .background(Theme.surface, in: Capsule())
                        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                    }

                    Spacer(minLength: 6)

                    if !query.isEmpty || effectiveFilter != .all {
                        Text("\(displayedPassages.count) of \(store.passages.count)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.subtle)
                            .monospacedDigit()
                    }

                    Button {
                        let formatted = displayedPassages.map { p in
                            "\(displaySpeaker(p.source)) [\(p.stamp)]\n\(p.text)"
                        }.joined(separator: "\n\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(formatted, forType: .string)
                        withAnimation(.easeOut(duration: 0.15)) {
                            copiedTranscriptFeedback = true
                        }
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.5))
                            withAnimation(.easeOut(duration: 0.15)) {
                                copiedTranscriptFeedback = false
                            }
                        }
                    } label: {
                        Label(
                            copiedTranscriptFeedback ? "Copied" : "Copy",
                            systemImage: copiedTranscriptFeedback ? "checkmark" : "doc.on.doc"
                        )
                        .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(SoftPillStyle())
                    .disabled(displayedPassages.isEmpty)
                    .help("Copy visible transcript")

                    if store.isViewingActiveRecording {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Theme.live)
                                .frame(width: 6, height: 6)
                            Text("Live")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.live)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Theme.live.opacity(0.12), in: Capsule())
                    } else if store.hasAudio {
                        Button {
                            store.startTranscription(force: true)
                        } label: {
                            Label("Re-transcribe", systemImage: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(SoftPillStyle())
                        .disabled(store.processingAI)
                        .help("Run a full offline Whisper pass for higher accuracy")
                    }
                }
                .padding(.bottom, 2)

                if displayedPassages.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(query.isEmpty ? "No passages for this speaker." : "No passages match \"\(query)\".")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(Theme.muted)
                        Button("Clear filters") {
                            transcriptSearch = ""
                            transcriptSpeakerFilter = .all
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.ink)
                    }
                    .padding(.vertical, 16)
                } else {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(turns) { turn in
                            let isMic = turn.source == "Microphone"
                            VStack(alignment: .leading, spacing: 6) {
                                // Editorial speaker header
                                HStack(spacing: 8) {
                                    Image(systemName: isMic ? "mic.fill" : "waveform")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(isMic ? Theme.muted : Theme.pillIndigo)
                                        .frame(width: 22, height: 22)
                                        .background(
                                            isMic ? Theme.surface : Theme.pillIndigo.opacity(0.12),
                                            in: Circle()
                                        )
                                        .overlay(
                                            Circle()
                                                .stroke(isMic ? Theme.border : Theme.pillIndigo.opacity(0.22), lineWidth: 1)
                                        )

                                    Text(displaySpeaker(turn.source))
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(Theme.ink)

                                    Text(turn.firstStamp)
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(Theme.subtle)

                                    if turn.passages.contains(where: \.isVolatile) {
                                        Text("Live")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(Theme.live)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(Theme.live.opacity(0.12), in: Capsule())
                                    }

                                    Spacer(minLength: 0)
                                }

                                // Grouped passages under this speaker turn
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(turn.passages) { p in
                                        TranscriptPassageRow(
                                            passage: p,
                                            speakerLabel: displaySpeaker(p.source),
                                            searchQuery: query,
                                            showTimestampInline: turn.passages.count > 1,
                                            player: store.audioPlayer,
                                            canPlay: store.hasAudio
                                        ) {
                                            if store.audioPlayer.playing && store.audioPlayer.playingPassageID == p.id {
                                                store.audioPlayer.pause()
                                            } else {
                                                store.playFromPassage(p)
                                            }
                                        }
                                    }
                                }
                                .padding(.leading, 26)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Shared Editorial Components

    func actionItemRow(_ item: ActionItem, allowDelete: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button { store.toggleActionItem(id: item.id) } label: {
                Image(systemName: item.completed ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(item.completed ? Theme.live : Theme.subtle)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.top, 1.5)
            .accessibilityLabel("Action item: \(item.task)")
            .accessibilityValue(item.completed ? "Completed" : "Incomplete")

            VStack(alignment: .leading, spacing: 5) {
                // Inline colored @Owner + task text (matching reference screenshot)
                Group {
                    if !item.owner.isEmpty {
                        let ownerPart = Text("@\(item.owner) ")
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(item.completed ? Theme.subtle : OwnerBadgeColor.color(for: item.owner))
                        let taskPart = Text(item.task)
                            .font(.system(size: 14.5))
                            .foregroundStyle(item.completed ? Theme.subtle : Theme.ink.opacity(0.92))
                        Text("\(ownerPart)\(taskPart)")
                    } else {
                        Text(item.task)
                            .font(.system(size: 14.5))
                            .foregroundStyle(item.completed ? Theme.subtle : Theme.ink.opacity(0.92))
                    }
                }
                .strikethrough(item.completed, color: Theme.subtle)
                .lineSpacing(3.5)
                .textSelection(.enabled)

                if !item.dueDate.isEmpty || (item.passage != nil && store.passages.indices.contains(item.passage!)) {
                    HStack(spacing: 6) {
                        if !item.dueDate.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: "calendar")
                                    .font(.system(size: 9.5))
                                Text(item.dueDate)
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(Theme.muted)
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 2.5)
                            .background(Theme.surface, in: Capsule())
                        }
                        if let idx = item.passage, store.passages.indices.contains(idx) {
                            passageChip(store.passages[idx], quote: item.quote)
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            if allowDelete {
                Button {
                    store.removeActionItem(id: item.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.subtle)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove action item")
                .accessibilityLabel("Remove action item")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(Theme.hover.opacity(item.completed ? 0.35 : 0), in: RoundedRectangle(cornerRadius: 8))
    }

    func emptyAIView(
        icon: String,
        accent: Color,
        title: String,
        subtitle: String,
        primaryTitle: String,
        primaryIcon: String,
        showTemplatePicker: Bool,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            PlayfulEmptyBadge(icon: icon, color: accent)

            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 18, weight: .semibold))
                    .tracking(-0.3)
                Text(subtitle)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(3.5)
            }

            HStack(spacing: 10) {
                Button(action: action) {
                    Label(primaryTitle, systemImage: primaryIcon)
                }
                .buttonStyle(AccentPillStyle(color: accent))
                .disabled(store.processingAI || !canSynthesizeCurrentMeeting)

                if showTemplatePicker {
                    Button { showTemplateMenu.toggle() } label: {
                        HStack(spacing: 5.5) {
                            Image(systemName: store.activeTemplateIcon)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(store.selectedTemplate.accentColor)
                            Text(store.activeTemplateName)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.ink)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8.5))
                                .foregroundStyle(Theme.subtle)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8.5)
                        .background(Theme.card, in: Capsule())
                        .overlay(Capsule().stroke(Theme.borderStrong, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showTemplateMenu, arrowEdge: .bottom) {
                        templatePickerPopover(regenerateOnPick: false)
                    }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }

    var canSynthesizeCurrentMeeting: Bool {
        store.hasAudio
            || !store.passages.isEmpty
            || !store.draft.writing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func templatePickerPopover(regenerateOnPick: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("TEMPLATE")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.subtle)
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 2)

            ForEach(MeetingTemplate.allCases) { tpl in
                let active = store.activeCustomTemplateID == nil && store.selectedTemplate == tpl
                MenuRow(
                    icon: tpl.icon,
                    title: tpl.rawValue,
                    trailingIcon: active ? "checkmark" : nil
                ) {
                    store.activeCustomTemplateID = nil
                    store.selectedTemplate = tpl
                    showTemplateMenu = false
                    if regenerateOnPick {
                        Task { await store.process(withNotes: true, template: tpl) }
                    }
                }
            }

            if !store.customTemplates.isEmpty {
                Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 4)
                ForEach(store.customTemplates) { custom in
                    let active = store.activeCustomTemplateID == custom.id
                    MenuRow(
                        icon: custom.icon,
                        title: custom.name,
                        trailingIcon: active ? "checkmark" : nil
                    ) {
                        store.activeCustomTemplateID = custom.id
                        showTemplateMenu = false
                        if regenerateOnPick {
                            Task { await store.process(withNotes: true) }
                        }
                    }
                }
            }

            Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 4)

            MenuRow(icon: "plus", title: "New template…") {
                showTemplateMenu = false
                showNewTemplateSheet = true
            }
        }
        .padding(6)
        .frame(width: 210)
        .background(Theme.card)
        .preferredColorScheme(appearance.colorScheme)
    }

    func decisionDotColor(_ status: DecisionStatus) -> Color {
        switch status {
        case .accepted: return Theme.ink.opacity(0.65)
        case .proposed: return Theme.muted
        case .deferred: return .orange
        }
    }

    func decisionBadge(_ status: DecisionStatus) -> some View {
        let color: Color = switch status {
        case .accepted: Theme.live
        case .proposed: Theme.muted
        case .deferred: .orange
        }
        return Text(status.label)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
            .fixedSize()
    }

    func displaySpeaker(_ source: String) -> String {
        source == "Microphone" ? "You" : source
    }

    func speakerTint(_ source: String) -> Color {
        source == "Microphone"
            ? Color(red: 0.30, green: 0.72, blue: 0.42)
            : Color(red: 0.28, green: 0.62, blue: 0.96)
    }

    func passageChip(_ p: Passage, quote: String) -> some View {
        PassageCitationChip(
            passage: p,
            speakerLabel: displaySpeaker(p.source),
            quote: quote,
            player: store.audioPlayer
        ) {
            if store.audioPlayer.playing && store.audioPlayer.playingPassageID == p.id {
                store.audioPlayer.pause()
            } else {
                store.play(p)
            }
        }
    }
}

private struct PassageCitationChip: View {
    let passage: Passage
    let speakerLabel: String
    let quote: String
    let player: AudioPlayerController
    let onTap: () -> Void

    private var isPlaying: Bool {
        player.playing && player.playingPassageID == passage.id
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 7.5))
                Text("\(speakerLabel) · \(passage.stamp)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            }
            .foregroundStyle(isPlaying ? Theme.obsidianFg : Theme.muted)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(isPlaying ? Theme.obsidian : Theme.surface, in: Capsule())
            .overlay(Capsule().stroke(isPlaying ? Color.clear : Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(quote.isEmpty ? passage.text : quote)
        .accessibilityLabel(isPlaying ? "Pause citation playback at \(passage.stamp)" : "Play citation from \(speakerLabel) at \(passage.stamp)")
        .accessibilityValue(isPlaying ? "Playing" : "Paused")
    }
}

enum TranscriptSpeakerFilter: String, CaseIterable, Identifiable {
    case all
    case you
    case call

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "All"
        case .you: return "You"
        case .call: return "Call"
        }
    }
}

/// Groups consecutive passages from the same speaker into calm, readable conversation turns.
struct TranscriptTurnGroup: Identifiable {
    let id: String
    let source: String
    let passages: [Passage]

    var firstStamp: String {
        passages.first?.stamp ?? "0:00"
    }

    static func group(_ passages: [Passage], maxGapSeconds: Double = 14.0) -> [TranscriptTurnGroup] {
        var groups = [TranscriptTurnGroup]()
        for passage in passages {
            if let last = groups.last,
               last.source == passage.source,
               let prevEnd = last.passages.last?.endSeconds,
               (passage.seconds - prevEnd) <= maxGapSeconds {
                groups[groups.count - 1] = TranscriptTurnGroup(
                    id: last.id,
                    source: last.source,
                    passages: last.passages + [passage]
                )
            } else {
                groups.append(TranscriptTurnGroup(id: passage.id, source: passage.source, passages: [passage]))
            }
        }
        return groups
    }
}

/// Dedicated leaf row for transcript passages so only the active passage highlights on playback ticks.
private struct TranscriptPassageRow: View {
    let passage: Passage
    let speakerLabel: String
    let searchQuery: String
    let showTimestampInline: Bool
    let player: AudioPlayerController
    let canPlay: Bool
    let onTogglePlay: () -> Void

    @State private var hovered = false
    @State private var copied = false

    private var isActive: Bool {
        player.playingPassageID == passage.id
    }

    private var isPlayingHere: Bool {
        player.playing && isActive
    }

    private var highlightedText: AttributedString {
        var attr = AttributedString(passage.text)
        guard !searchQuery.isEmpty else { return attr }
        var searchStart = attr.startIndex
        while searchStart < attr.endIndex,
              let range = attr[searchStart..<attr.endIndex].range(of: searchQuery, options: [.caseInsensitive, .diacriticInsensitive]) {
            attr[range].backgroundColor = Color.orange.opacity(0.24)
            attr[range].foregroundColor = Theme.ink
            searchStart = range.upperBound
        }
        return attr
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(highlightedText)
                .font(.system(size: 14.5))
                .foregroundStyle(passage.isVolatile ? Theme.muted : Theme.ink.opacity(0.92))
                .lineSpacing(4.5)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                if hovered || copied {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(passage.text, forType: .string)
                        withAnimation(.easeOut(duration: 0.14)) { copied = true }
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.2))
                            withAnimation(.easeOut(duration: 0.14)) { copied = false }
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(copied ? Theme.live : Theme.muted)
                            .frame(width: 24, height: 22)
                            .background(Theme.card, in: Capsule())
                            .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Copy passage")
                    .accessibilityLabel("Copy passage")
                }

                if canPlay && (hovered || isActive || showTimestampInline) {
                    Button(action: onTogglePlay) {
                        HStack(spacing: 4) {
                            Image(systemName: isPlayingHere ? "pause.fill" : "play.fill")
                                .font(.system(size: 7.5))
                            Text(passage.stamp)
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                        }
                        .foregroundStyle(isPlayingHere ? Theme.obsidianFg : (hovered || isActive ? Theme.ink : Theme.subtle))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            isPlayingHere ? Theme.obsidian : (hovered || isActive ? Theme.card : Color.clear),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .stroke(isPlayingHere ? Color.clear : (hovered || isActive ? Theme.border : Color.clear), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(isPlayingHere ? "Pause playback" : "Play from \(passage.stamp)")
                    .accessibilityLabel(isPlayingHere ? "Pause playback at \(passage.stamp)" : "Play \(speakerLabel) at \(passage.stamp)")
                    .accessibilityValue(isPlayingHere ? "Playing" : "Paused")
                }
            }
            .padding(.top, 1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isActive ? Theme.surface : (hovered ? Theme.hover.opacity(0.85) : Color.clear))
        )
        .overlay(alignment: .leading) {
            if isActive {
                Capsule()
                    .fill(Theme.obsidian)
                    .frame(width: 2.5)
                    .padding(.vertical, 6)
                    .padding(.leading, 1)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                hovered = hovering
            }
        }
    }
}
