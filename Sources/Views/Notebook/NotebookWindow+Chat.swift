import SwiftUI
import AppKit
import UniformTypeIdentifiers

private struct SmartAskPrompt: Identifiable {
    let id: String
    let icon: String
    let tint: Color
    let label: String
    let prompt: String
}

extension NotebookWindow {
    private var hasMeetingContext: Bool {
        !store.passages.isEmpty
            || !store.draft.writing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (store.report != nil && !(store.report?.isEmpty ?? true))
    }

    private var smartPrompts: [SmartAskPrompt] {
        var list: [SmartAskPrompt] = []

        // Dynamically tailor a prompt to the first open action-item owner in this meeting
        if let ownerItem = store.report?.actionItems.first(where: { !$0.completed && !$0.owner.isEmpty }) {
            let owner = ownerItem.owner
            list.append(SmartAskPrompt(
                id: "owner-\(owner)",
                icon: "person.fill",
                tint: OwnerBadgeColor.color(for: owner),
                label: "Brief @\(owner)",
                prompt: "Write a short, friendly message briefing \(owner) on their action items and deadlines from this meeting."
            ))
        }

        list.append(SmartAskPrompt(
            id: "team-update",
            icon: "number",
            tint: Theme.pillBlue,
            label: "Draft a team update",
            prompt: "Write a concise, scannable team update summarizing this meeting's outcomes and next steps for teammates who missed it."
        ))

        list.append(SmartAskPrompt(
            id: "risks",
            icon: "exclamationmark.triangle.fill",
            tint: Theme.pillAmber,
            label: "Any risks or pushback?",
            prompt: "Highlight any concerns, trade-offs, open risks, or pushback raised during this meeting."
        ))

        list.append(SmartAskPrompt(
            id: "quotes",
            icon: "quote.opening",
            tint: Theme.pillGreen,
            label: "Pull the best quotes",
            prompt: "Pull the 3 most important verbatim quotes from the transcript and explain why each matters."
        ))

        list.append(SmartAskPrompt(
            id: "next-agenda",
            icon: "calendar",
            tint: Theme.crimson,
            label: "Prep next agenda",
            prompt: "Draft a focused 4-point agenda for our follow-up meeting based on open questions and upcoming milestones."
        ))

        return Array(list.prefix(4))
    }

    // MARK: - Full-Canvas Ask Margin Experience

    var fullChatCanvas: some View {
        VStack(spacing: 0) {
            if store.answers.isEmpty {
                Spacer()
                VStack(spacing: 22) {
                    // Clean Margin icon tile
                    ZStack {
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .fill(Theme.card)
                            .frame(width: 54, height: 54)
                            .shadow(color: .black.opacity(0.07), radius: 10, y: 4)
                            .overlay(
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .stroke(Theme.border, lineWidth: 1)
                            )
                        MarginMarkView(size: 24)
                    }

                    VStack(spacing: 12) {
                        Text(hasMeetingContext ? "Ask about this meeting" : "Record or write a note first")
                            .font(.system(size: 22, weight: .bold))
                            .tracking(-0.4)
                            .foregroundStyle(Theme.ink)

                        if !stats.connected {
                            Button { runtimeTab = .ollama } label: {
                                HStack(spacing: 6) {
                                    Circle().fill(Theme.subtle.opacity(0.55)).frame(width: 6, height: 6)
                                    Text("Ollama is offline · Click to start")
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(Theme.muted)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Theme.surface, in: Capsule())
                                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        } else if hasMeetingContext {
                            meetingContextPills
                                .frame(maxWidth: 660)
                        }
                    }

                    VStack(spacing: 14) {
                        fullChatComposer
                            .frame(maxWidth: 660)

                        if hasMeetingContext {
                            FlowLayout(spacing: 8, alignment: .center) {
                                ForEach(smartPrompts) { item in
                                    Button {
                                        question = item.prompt
                                        submitQuestion()
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: item.icon)
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(item.tint)
                                            Text(item.label)
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(Theme.ink.opacity(0.88))
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(Theme.card, in: Capsule())
                                        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(store.processingAI || store.asking || !stats.connected)
                                }
                            }
                            .frame(maxWidth: 660)
                        }
                    }
                }
                .padding(.horizontal, 36)
                Spacer()
            } else {
                // Active conversation thread with inline citations & Save-to-Notes
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 26) {
                            if hasMeetingContext {
                                meetingContextPills
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .padding(.bottom, 4)
                            }

                            ForEach(store.answers) { item in
                                VStack(alignment: .leading, spacing: 14) {
                                    // User question bubble
                                    HStack {
                                        Spacer(minLength: 64)
                                        VStack(alignment: .trailing, spacing: 8) {
                                            if !item.images.isEmpty {
                                                chatImageRow(item.images, size: 78)
                                            }
                                            Text(item.question)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundStyle(Theme.ink)
                                                .padding(.horizontal, 15)
                                                .padding(.vertical, 10)
                                                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        }
                                    }

                                    // Assistant answer
                                    HStack(alignment: .top, spacing: 12) {
                                        ModelProviderIcon(modelName: selectedOllamaModel, size: 24, active: true)
                                            .padding(.top, 1)

                                        VStack(alignment: .leading, spacing: 10) {
                                            if let status = item.pendingStatus {
                                                HStack(spacing: 8) {
                                                    ProgressView().controlSize(.small)
                                                    Text(status)
                                                        .font(.system(size: 13.5))
                                                        .foregroundStyle(Theme.muted)
                                                    Button("Stop") { store.stopAsk() }
                                                        .font(.system(size: 11.5, weight: .medium))
                                                        .foregroundStyle(Theme.muted)
                                                        .padding(.horizontal, 9)
                                                        .padding(.vertical, 3.5)
                                                        .background(Theme.surface, in: Capsule())
                                                        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                                                        .buttonStyle(.plain)
                                                }
                                                .padding(.top, 2)
                                            } else {
                                                MarkdownText(item.text, fontSize: 14.5, isError: item.isError)

                                                if !item.citations.isEmpty {
                                                    CompactCitationsView(
                                                        citations: item.citations,
                                                        passages: store.passages,
                                                        playingPassageID: store.audioPlayer.playingPassageID,
                                                        compactPrefix: true,
                                                        onTogglePlay: { p in
                                                            if store.audioPlayer.playing && store.audioPlayer.playingPassageID == p.id {
                                                                store.audioPlayer.pause()
                                                            } else {
                                                                store.play(p)
                                                            }
                                                        }
                                                    )
                                                }

                                                if !item.isError && !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                                    answerActionsRow(for: item)
                                                }
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                .id(item.id)
                            }
                        }
                        .frame(maxWidth: 680, alignment: .leading)
                        .padding(.horizontal, 36)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .softTopScrollEdgeEffect()
                    .onChange(of: store.answers.last?.id) { _, last in
                        if let last { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }

                VStack(spacing: 10) {
                    if store.hasAudio && (store.audioPlayer.playing || store.audioPlayer.currentTime > 0) {
                        MeetingPlaybackBar(
                            player: store.audioPlayer,
                            onTogglePlay: { store.toggleFullPlayback() },
                            onSeek: { store.seekPlayback(to: $0) }
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    fullChatComposer
                        .frame(maxWidth: 680)
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 22)
                .padding(.top, 8)
            }
        }
    }

    // MARK: - Live Meeting Context Ribbon

    private var meetingContextPills: some View {
        let hasPrivateNotes = !store.draft.writing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return FlowLayout(spacing: 7, alignment: .center) {
            if !store.passages.isEmpty {
                Button {
                    showChat = false
                    store.viewMode = .transcript
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "waveform")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.crimson)
                        Text("\(store.passages.count) passages")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.ink.opacity(0.86))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.surface, in: Capsule())
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Open meeting transcript")
            }

            if let report = store.report, !report.isEmpty {
                Button {
                    showChat = false
                    store.viewMode = .summary
                } label: {
                    let countParts: String = {
                        var parts = [String]()
                        if !report.decisions.isEmpty { parts.append("\(report.decisions.count) decisions") }
                        if !report.actionItems.isEmpty { parts.append("\(report.actionItems.count) tasks") }
                        return parts.isEmpty ? "Summary" : "Summary · " + parts.joined(separator: " · ")
                    }()
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.rose)
                        Text(countParts)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.ink.opacity(0.86))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.surface, in: Capsule())
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Open meeting summary")
            }

            if hasPrivateNotes {
                Button {
                    includePrivateNotesInAsk.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: includePrivateNotesInAsk ? "lock.open.fill" : "lock.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(includePrivateNotesInAsk ? Theme.pillAmber : Theme.subtle)
                        Text(includePrivateNotesInAsk ? "Private notes included" : "Private notes excluded")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(includePrivateNotesInAsk ? Theme.ink.opacity(0.86) : Theme.subtle)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(includePrivateNotesInAsk ? Theme.surface : Theme.canvas, in: Capsule())
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Toggle whether your private notes are shared with local Ollama for this question")
            }
        }
    }

    // MARK: - Per-Answer Micro-Actions (Copy)

    private func answerActionsRow(for item: ChatTurn) -> some View {
        let isCopied = copiedAnswerID == item.id

        return HStack(spacing: 6) {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.text, forType: .string)
                copiedAnswerID = item.id
                Task {
                    try? await Task.sleep(for: .seconds(1.4))
                    if copiedAnswerID == item.id { copiedAnswerID = nil }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .medium))
                    Text(isCopied ? "Copied" : "Copy")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(isCopied ? Theme.pillGreen : Theme.muted)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Theme.surface, in: Capsule())
                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 2)
    }

    // MARK: - Composer

    private func pickChatImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "Attach"
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window) { response in
                guard response == .OK else { return }
                let urls = panel.urls
                Task { @MainActor in
                    pendingImages.append(contentsOf: urls)
                }
            }
        } else if panel.runModal() == .OK {
            pendingImages.append(contentsOf: panel.urls)
        }
    }

    var fullChatComposer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !pendingImages.isEmpty {
                stagedImageStrip
            }

            TextField(
                dictation.isListening ? "Listening with Whisper…" : "Ask anything about this meeting…",
                text: $question,
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .lineLimit(1...5)
            .onSubmit {
                if dictation.isListening {
                    dictation.finish()
                } else {
                    submitQuestion()
                }
            }

            if let errorMsg = dictation.errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.crimson)
                    Text(errorMsg)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if dictation.needsWhisperSetup {
                        Button("Settings") {
                            dictation.errorMessage = nil
                            runtimeTab = .whisper
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.crimson)
                        .buttonStyle(.plain)
                    }
                    Button {
                        dictation.errorMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Theme.subtle)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.border, lineWidth: 1))
            }

            HStack(spacing: 8) {
                if dictation.isListening {
                    // Live local Whisper dictation waveform bar
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Theme.crimson)
                            .frame(width: 7, height: 7)

                        HStack(alignment: .center, spacing: 2.5) {
                            ForEach(Array(dictation.levelHistory.enumerated()), id: \.offset) { _, bar in
                                Capsule()
                                    .fill(Theme.crimson.opacity(0.45 + Double(bar) * 0.55))
                                    .frame(width: 2.5, height: max(4, CGFloat(bar) * 16))
                            }
                        }
                        .frame(height: 16)
                        .animation(.easeOut(duration: 0.08), value: dictation.levelHistory)

                        Text(dictation.formattedElapsed)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.ink)

                        Text("· Whisper")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.subtle)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .background(Theme.crimson.opacity(0.08), in: Capsule())
                    .overlay(Capsule().stroke(Theme.crimson.opacity(0.24), lineWidth: 1))

                    Spacer()

                    Button { dictation.cancel(restoreOriginal: true) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 28)
                            .background(Theme.surface, in: Circle())
                            .overlay(Circle().stroke(Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Cancel dictation")
                    .accessibilityLabel("Cancel dictation")

                    Button { dictation.finish() } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(Theme.crimson, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Finish dictation")
                    .accessibilityLabel("Finish dictation")
                } else if dictation.isFinalizing {
                    HStack(spacing: 7) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Transcribing with Whisper…")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.muted)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .background(Theme.surface, in: Capsule())
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))

                    Spacer()

                    Button { dictation.cancel(restoreOriginal: true) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 28)
                            .background(Theme.surface, in: Circle())
                            .overlay(Circle().stroke(Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Cancel transcription")
                } else {
                    Button { pickChatImages() } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 28)
                            .background(Theme.surface, in: Circle())
                            .overlay(Circle().stroke(Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Attach image")
                    .accessibilityLabel("Attach image")

                    Spacer()

                    // Inline Ollama model selector pill with Ollama logo & live status dot
                    Button { showModelMenu.toggle() } label: {
                        HStack(spacing: 6) {
                            ModelProviderIcon(modelName: selectedOllamaModel, size: 15, active: true)
                            Text(selectedOllamaModel)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Circle()
                                .fill(stats.connected ? Theme.live : Theme.subtle.opacity(0.45))
                                .frame(width: 5.5, height: 5.5)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Theme.subtle)
                        }
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Theme.surface, in: Capsule())
                        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showModelMenu, arrowEdge: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("OLLAMA MODEL")
                                .font(.system(size: 10, weight: .semibold))
                                .tracking(0.6)
                                .foregroundStyle(Theme.subtle)
                                .padding(.horizontal, 10)
                                .padding(.top, 4)
                                .padding(.bottom, 2)

                            ForEach(Array(Set(stats.installed + [selectedOllamaModel])).sorted(), id: \.self) { model in
                                let isActive = model == selectedOllamaModel
                                let modality = stats.modality(for: model)
                                OllamaModelMenuRow(
                                    model: model,
                                    modality: modality,
                                    isActive: isActive,
                                    disabled: !store.canSwitchModels
                                ) {
                                    store.setEngine("ollamaModel", model)
                                    showModelMenu = false
                                }
                            }

                            Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 4)

                            MenuRow(icon: "gearshape", title: "Manage Ollama models…") {
                                showModelMenu = false
                                runtimeTab = .ollama
                            }
                        }
                        .padding(7)
                        .frame(width: 252)
                        .background(Theme.card)
                        .preferredColorScheme(appearance.colorScheme)
                    }

                    // Local Whisper voice dictation button
                    Button {
                        dictation.toggle(currentText: question) { updated in
                            question = updated
                        }
                    } label: {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 28)
                            .background(Theme.surface, in: Circle())
                            .overlay(Circle().stroke(Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.asking || store.processingAI)
                    .help("Dictate prompt with local Whisper (\(Engines.name(selectedWhisperModel)))")
                    .accessibilityLabel("Dictate prompt with local Whisper")

                    if store.asking {
                        Button { store.stopAsk() } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Theme.obsidianFg)
                                .frame(width: 28, height: 28)
                                .background(Theme.obsidian, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Stop generating")
                    } else {
                        Button { submitQuestion() } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Theme.obsidianFg)
                                .frame(width: 28, height: 28)
                                .background(
                                    canAsk ? Theme.obsidian : Theme.subtle.opacity(0.35),
                                    in: Circle()
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(!canAsk)
                    }
                }
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: dictation.state)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(dictation.isListening ? Theme.crimson.opacity(0.45) : Theme.borderStrong, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.06), radius: 14, y: 4)
    }
}

private struct OllamaModelMenuRow: View {
    let model: String
    let modality: ModelModality
    let isActive: Bool
    let disabled: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button {
            if !disabled { action() }
        } label: {
            HStack(spacing: 9) {
                ModelProviderIcon(modelName: model, size: 17, active: isActive)
                    .opacity(disabled ? 0.45 : 1.0)
                Text(model)
                    .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(disabled ? Theme.subtle : Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 10)
                Image(systemName: modality.icon)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(modality == .textAndImage ? Theme.muted : Theme.subtle)
                    .frame(width: 16)
                    .help(modality.rawValue)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .opacity(isActive ? 1 : 0)
                    .frame(width: 13)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(disabled ? .clear : (hovered ? Theme.hover : .clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .disabled(disabled)
        .onHover { hovered = $0 }
    }
}
