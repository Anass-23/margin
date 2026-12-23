import SwiftUI
import AppKit
import OSLog
import UniformTypeIdentifiers

struct NotebookWindow: View {
    @Bindable var store: NoteStore
    let stats: RuntimeViewModel
    let updateManager: UpdateManager
    @AppStorage("appearance") var appearanceRaw = AppAppearance.system.rawValue
    @AppStorage("playIntroOnLaunch") var playIntroOnLaunch = false
    @AppStorage("whisperModel") var selectedWhisperModel = Engines.turbo
    @AppStorage("ollamaModel") var selectedOllamaModel = "llama3.2:latest"
    @Environment(\.colorScheme) var systemScheme
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var showingIntro: Bool
    @State var columnVisibility: NavigationSplitViewVisibility = .all
    @State var showChat = false
    @State var showUsage = false
    @State var includePrivateNotesInAsk = true
    @State var copiedAnswerID: UUID?
    @State var adding = false
    @State var projectName = ""
    @State var inputs = false
    @State var showNoteMenu = false
    @State var showViewSwitcher = false
    @State var showShareMenu = false
    @State var showNewTemplateSheet = false
    @State var showMoveProjects = false
    @State var showModelMenu = false
    @State var showTemplateMenu = false
    @State var transcriptSearch = ""
    @State var transcriptSpeakerFilter: TranscriptSpeakerFilter = .all
    @State var showLiveCaptions = true
    @State var copiedTranscriptFeedback = false
    @State var actionFilter: ActionItemFilter = .all
    @State var newActionTask = ""
    @State var newActionOwner = ""
    @State var selectedEmailTone: EmailTone = .concise
    @State var runtimeTab: RuntimeTab?
    @State var showOnboarding = false
    @State var showPalette = false
    @State var question = ""
    @State var pendingImages = [URL]()
    @State var pickingNoteFiles = false
    @State var previewingNote = false
    @State var activeBlockID: UUID?
    @State var pendingFocusBlockID: UUID?
    @State var previewFileURL: URL?
    @State var editorController = NoteEditorController()
    @State var dictation = ComposerDictationController()
    @State var confirmingDelete = false
    @State var deletingMeetingURL: URL?
    @State var renamingProject: Project?
    @State var renameProjectText = ""
    @State var deletingProject: Project?
    @State var copiedFeedback = false
    @State private var windowSize = CGSize(width: 1140, height: 740)

    /// Ensures the launch intro plays at most once per app process launch (not when reopening a closed window from the menu bar).
    @MainActor private static var hasPlayedIntroThisProcess = false

    init(store: NoteStore, stats: RuntimeViewModel, updateManager: UpdateManager = UpdateManager()) {
        self.store = store
        self.stats = stats
        self.updateManager = updateManager
        let playEveryLaunch = UserDefaults.standard.bool(forKey: "playIntroOnLaunch")
        let isFirstLaunch = !UserDefaults.standard.bool(forKey: "hasSeenIntro")
        _showingIntro = State(initialValue: (playEveryLaunch || isFirstLaunch) && !Self.hasPlayedIntroThisProcess)
    }

    var appearance: AppAppearance {
        AppAppearance(rawValue: appearanceRaw) ?? .system
    }

    var isDarkActive: Bool {
        appearance == .dark || (appearance == .system && systemScheme == .dark)
    }

    func toggleAppearance() {
        appearanceRaw = isDarkActive ? AppAppearance.light.rawValue : AppAppearance.dark.rawValue
        syncWindowAppearance()
    }

    func syncWindowAppearance() {
        let target: NSAppearance?
        switch appearance {
        case .system:
            target = nil
        case .light:
            target = NSAppearance(named: .aqua)
        case .dark:
            target = NSAppearance(named: .darkAqua)
        }
        NSApp.appearance = target
        let applyToAppWindows = {
            for window in NSApp.windows {
                // Never mutate NSStatusBarWindow (MenuBarExtra) or floating popover/panel windows
                guard window.styleMask.contains(.titled), window.level == .normal else { continue }
                window.appearance = target
                window.titlebarSeparatorStyle = .none
                window.backgroundColor = Theme.canvasNSColor
                window.toolbar?.isVisible = !showingIntro
                window.invalidateShadow()
                window.viewsNeedDisplay = true
                window.toolbar?.validateVisibleItems()
                window.contentView?.superview?.needsDisplay = true
            }
        }
        applyToAppWindows()
        DispatchQueue.main.async {
            applyToAppWindows()
        }
    }

    func toggleRecordingShortcut() {
        guard !store.isBusy else { return }
        if store.recording.isRecording {
            Task { await store.stopRecording() }
        } else {
            let missingAppTarget = store.recording.captureMode == .appAndMic
                && store.recording.selection == nil
                && store.recording.detectedCall == nil
            guard !missingAppTarget else {
                inputs = true
                return
            }
            if store.hasAudio {
                Task { await store.continueRecording() }
            } else {
                Task { await store.startRecording() }
            }
        }
    }

    var body: some View {
        ZStack {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebar
                    .navigationSplitViewColumnWidth(min: 224, ideal: 252, max: 310)
                    .toolbar {
                        if !showingIntro {
                            ToolbarItem(placement: .primaryAction) {
                                Button {
                                    showUsage = false
                                    showChat = false
                                    dictation.cancel(restoreOriginal: false)
                                    store.select(nil)
                                } label: {
                                    Image(systemName: "square.and.pencil")
                                }
                                .help("New note (⌘N)")
                                .disabled(store.processingAI)
                            }
                        }
                    }
            } detail: {
                Group {
                    if showUsage {
                        UsageExplorerView(
                            store: store,
                            onSelectMeeting: { url in
                                store.select(url)
                                showUsage = false
                                showChat = false
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if showChat {
                        fullChatCanvas
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        mainCanvas
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .background(Theme.canvas.ignoresSafeArea())
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .toolbar(showingIntro ? .hidden : .visible, for: .windowToolbar)
                .toolbar {
                    if !showingIntro {
                        detailToolbar
                    }
                }
            }
            .navigationSplitViewStyle(.balanced)
            .background(Theme.canvas.ignoresSafeArea())

            if showPalette {
                CommandPalette(
                    store: store,
                    isPresented: $showPalette,
                    isDark: isDarkActive,
                    onOpenSettings: { tab in runtimeTab = tab },
                    onOpenSetup: { showOnboarding = true },
                    onOpenUsage: { showUsage = true },
                    onReplayIntro: { showingIntro = true },
                    onToggleInspector: { showUsage = false; showChat.toggle() },
                    onToggleAppearance: { toggleAppearance() }
                )
                .transition(.opacity)
                .zIndex(10)
            }

            if let fileURL = previewFileURL {
                FilePreviewOverlay(url: fileURL, onClose: { previewFileURL = nil })
                    .transition(.opacity)
                    .zIndex(30)
            }

            if let toast = stats.toast {
                VStack {
                    HStack {
                        Spacer()
                        HStack(spacing: 10) {
                            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(toast.isError ? Theme.recordRed : Theme.live)
                            Text(toast.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.ink)
                            if let key = toast.modelKey, let val = toast.modelValue, store.canSwitchModels {
                                Button("Use now") {
                                    store.setEngine(key, val)
                                    stats.toast = nil
                                }
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.obsidianFg)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Theme.obsidian, in: Capsule())
                                .buttonStyle(.plain)
                            }
                            Button { stats.toast = nil } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Theme.subtle)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss notification")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Theme.card, in: Capsule())
                        .overlay(Capsule().stroke(Theme.borderStrong, lineWidth: 1))
                        .shadow(color: .black.opacity(0.14), radius: 16, y: 6)
                    }
                    .padding(.top, 54)
                    .padding(.trailing, 20)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(20)
            }

            if showingIntro {
                FullWindowIntroOverlay {
                    Self.hasPlayedIntroThisProcess = true
                    UserDefaults.standard.set(true, forKey: "hasSeenIntro")
                    showingIntro = false
                    if !UserDefaults.standard.bool(forKey: "hasCompletedSetup") {
                        showOnboarding = true
                    }
                }
                .ignoresSafeArea()
                .zIndex(50)
            }
        }
        .background {
            // Global keyboard shortcuts: ⌘K (Command Palette), ⌘, (Settings), ⌘N (New note), ⌘⇧R (Record)
            Group {
                Button("") { showPalette.toggle() }
                    .keyboardShortcut("k", modifiers: .command)
                Button("") { runtimeTab = .general }
                    .keyboardShortcut(",", modifiers: .command)
                Button("") { if !store.processingAI { showUsage = false; store.select(nil) } }
                    .keyboardShortcut("n", modifiers: .command)
                Button("") { toggleRecordingShortcut() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("") { if !previewingNote { editorController.apply(.bold) } }
                    .keyboardShortcut("b", modifiers: .command)
                Button("") { if !previewingNote { editorController.apply(.italic) } }
                    .keyboardShortcut("i", modifiers: .command)
                Button("") { showUsage = false; showChat = false; store.viewMode = .summary }
                    .keyboardShortcut("1", modifiers: .command)
                Button("") { showUsage = false; showChat = false; store.viewMode = .emailFollowUp }
                    .keyboardShortcut("2", modifiers: .command)
                Button("") { showUsage = false; showChat = false; store.viewMode = .actionItems }
                    .keyboardShortcut("3", modifiers: .command)
                Button("") { showUsage = false; showChat = false; store.viewMode = .notes }
                    .keyboardShortcut("4", modifiers: .command)
                Button("") { showUsage = false; showChat = false; store.viewMode = .transcript }
                    .keyboardShortcut("5", modifiers: .command)
                Button("") { showUsage = false; showChat.toggle() }
                    .keyboardShortcut("j", modifiers: .command)
                Button("") { showChat = false; showUsage.toggle() }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(minWidth: 880, minHeight: 580)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { windowSize = $0 }
        .foregroundStyle(Theme.ink)
        .tint(Theme.obsidian)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: showChat)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showPalette)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: stats.toast)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: previewFileURL)
        .sheet(item: $runtimeTab) { selected in
            SettingsView(
                store: store,
                stats: stats,
                initialTab: selected,
                onOpenSetup: {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        showOnboarding = true
                    }
                }
            )
            .frame(
                width: min(860, max(680, windowSize.width - 40)),
                height: min(620, max(400, windowSize.height - 92))
            )
            .preferredColorScheme(appearance.colorScheme)
        }
        .sheet(isPresented: $showOnboarding) {
            OnboardingSheet(store: store, stats: stats)
                .frame(
                    width: min(600, max(520, windowSize.width - 40)),
                    height: min(660, max(400, windowSize.height - 92))
                )
                .preferredColorScheme(appearance.colorScheme)
        }
        .sheet(isPresented: $adding) {
            newProjectSheet
                .preferredColorScheme(appearance.colorScheme)
        }
        .sheet(item: $renamingProject) { project in
            renameProjectSheet(for: project)
                .preferredColorScheme(appearance.colorScheme)
        }
        .sheet(isPresented: $showNewTemplateSheet) {
            NewTemplateSheet(isPresented: $showNewTemplateSheet) { name, icon, guidance in
                store.createCustomTemplate(name: name, icon: icon, guidance: guidance)
            }
            .preferredColorScheme(appearance.colorScheme)
        }
        .fileImporter(isPresented: $pickingNoteFiles, allowedContentTypes: [.image, .pdf, .item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                store.addAttachments(urls, after: activeBlockID, cursorOffset: editorController.currentCursorOffset)
            case .failure(let error):
                AppLog.storage.error("Failed to import note attachments: \(error.localizedDescription, privacy: .public)")
                store.message = error.localizedDescription
            }
        }
        .onChange(of: appearanceRaw) { _, _ in
            syncWindowAppearance()
        }
        .onChange(of: showingIntro) { _, _ in
            syncWindowAppearance()
        }
        .onChange(of: store.folder) { _, _ in
            dictation.cancel(restoreOriginal: false)
            transcriptSearch = ""
            newActionTask = ""
            newActionOwner = ""
            actionFilter = .all
            copiedAnswerID = nil
        }
        .onChange(of: showChat) { _, active in
            if !active {
                dictation.cancel(restoreOriginal: false)
            }
        }
        .onChange(of: showUsage) { _, active in
            if active {
                dictation.cancel(restoreOriginal: false)
            }
        }
        .onAppear {
            syncWindowAppearance()
            if !showingIntro && !UserDefaults.standard.bool(forKey: "hasCompletedSetup") {
                showOnboarding = true
            }
        }
        .confirmationDialog("Move this meeting note to Trash?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { store.deleteCurrent() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The note, audio tracks, and cached transcripts will be moved to Trash.")
        }
        .confirmationDialog(
            "Move \"\(deletingMeetingURL.map { store.title($0) } ?? "meeting note")\" to Trash?",
            isPresented: Binding(
                get: { deletingMeetingURL != nil },
                set: { if !$0 { deletingMeetingURL = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Move to Trash", role: .destructive) {
                if let url = deletingMeetingURL {
                    store.deleteMeeting(url)
                    deletingMeetingURL = nil
                }
            }
            Button("Cancel", role: .cancel) { deletingMeetingURL = nil }
        } message: {
            Text("The note, audio tracks, and cached transcripts will be moved to Trash.")
        }
        .confirmationDialog(
            "Delete project \"\(deletingProject?.name ?? "")\"?",
            isPresented: Binding(
                get: { deletingProject != nil },
                set: { if !$0 { deletingProject = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Project", role: .destructive) {
                if let project = deletingProject {
                    store.deleteProject(project)
                    deletingProject = nil
                }
            }
            Button("Cancel", role: .cancel) { deletingProject = nil }
        } message: {
            Text("Its meeting notes will stay safe under All notes.")
        }
    }

    // MARK: - Native Unified Toolbar

    @ToolbarContentBuilder
    var detailToolbar: some ToolbarContent {
        if !showUsage {
            principalToolbarItem
        }

        if showChat && !showUsage {
            if !store.answers.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.clearChat()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(store.asking)
                    .help("Clear conversation")
                    .accessibilityLabel("Clear conversation")
                }
            }
        } else if !showUsage {
            // Apple HIG: joined Liquid Glass toolbar pill holds uniform icon-only actions
            ToolbarItemGroup(placement: .primaryAction) {
                if !store.isViewingActiveRecording {
                    Button { showViewSwitcher.toggle() } label: {
                        Image(systemName: "rectangle.stack")
                    }
                    .help("Templates & regenerate (\(store.activeTemplateName))")
                    .accessibilityLabel("Summary templates")
                    .accessibilityValue(store.activeTemplateName)
                    .popover(isPresented: $showViewSwitcher, arrowEdge: .bottom) {
                        DocumentViewPopover(
                            store: store,
                            isPresented: $showViewSwitcher,
                            showingNewTemplate: $showNewTemplateSheet
                        )
                        .preferredColorScheme(appearance.colorScheme)
                    }
                }

                Button { showShareMenu.toggle() } label: {
                    Image(systemName: copiedFeedback ? "checkmark" : "square.and.arrow.up")
                }
                .disabled(store.folder == nil && store.draft.writing.isEmpty && store.report == nil)
                .help("Share or export")
                .accessibilityLabel("Share or export")
                .popover(isPresented: $showShareMenu, arrowEdge: .bottom) {
                    shareActionsPopover
                        .preferredColorScheme(appearance.colorScheme)
                }

                Button {
                    showMoveProjects = false
                    showNoteMenu.toggle()
                } label: {
                    Image(systemName: "ellipsis")
                }
                .help("Note actions")
                .accessibilityLabel("Note actions")
                .popover(isPresented: $showNoteMenu, arrowEdge: .bottom) {
                    noteActionsPopover
                        .preferredColorScheme(appearance.colorScheme)
                }
            }

            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            #endif

            if updateManager.shouldShowToolbarButton {
                ToolbarItem(placement: .primaryAction) {
                    let blocked = store.recording.isRecording || store.recording.isBusyTransitioning
                    Button {
                        updateManager.triggerUpdateOrRestart()
                    } label: {
                        HStack(spacing: 5) {
                            Text(updateManager.toolbarButtonTitle)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 4)
                        .background(blocked ? Color.accentColor.opacity(0.45) : Color.accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(blocked)
                    .help(blocked
                          ? "Finish recording before restarting to install the update"
                          : "Install the downloaded Margin update and relaunch")
                }
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    showChat = true
                } label: {
                    HStack(spacing: 6) {
                        MarginMarkView(size: 11, color: Theme.ink)
                        Text("Ask Margin")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.ink)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
                .help("Ask Margin about this meeting (⌘J)")
            }
        }
    }

    @ToolbarContentBuilder
    private var principalToolbarItem: some ToolbarContent {
        if showChat {
            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .principal) {
                    chatBackToolbarContent
                }
            } else {
                ToolbarItem(placement: .principal) {
                    chatBackToolbarContent
                        .padding(.horizontal, 4)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Theme.borderStrong, lineWidth: 1))
                        .shadow(color: .black.opacity(0.07), radius: 8, y: 2)
                }
            }
        } else if !store.isViewingActiveRecording {
            ToolbarItem(placement: .principal) {
                Picker("Document view", selection: $store.viewMode) {
                    ForEach(MeetingViewMode.allCases) { mode in
                        Image(systemName: mode.icon)
                            .help("\(mode.rawValue) (\(mode.shortcutLabel))")
                            .accessibilityLabel(mode.rawValue)
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Switch meeting view (⌘1–⌘5)")
            }
        }
    }

    private var chatBackToolbarContent: some View {
        HStack(spacing: 9) {
            Button { showChat = false } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 10.5, weight: .semibold))
                    Text("Back to note").font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Theme.ink)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let currentTitle = store.folder.map(store.title) ?? (store.draft.title.isEmpty ? nil : store.draft.title) {
                Rectangle()
                    .fill(Theme.borderStrong)
                    .frame(width: 1, height: 13)

                Text(currentTitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 220)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
    }

    // MARK: - Main Canvas

    var mainCanvas: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                // Document scroll area
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        // Title + calm metadata row
                        VStack(alignment: .leading, spacing: 10) {
                            Text(store.draft.title.isEmpty ? "Untitled meeting" : store.draft.title + " ")
                                .font(.system(size: 30, weight: .bold))
                                .foregroundStyle(store.draft.title.isEmpty ? Theme.subtle.opacity(0.65) : .clear)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .overlay {
                                    TextEditor(
                                        text: Binding(
                                            get: { store.draft.title },
                                            set: { value in
                                                let clean = value.replacingOccurrences(of: "\n", with: " ")
                                                store.edit { $0.title = clean }
                                            }
                                        )
                                    )
                                    .font(.system(size: 30, weight: .bold))
                                    .foregroundStyle(Theme.ink)
                                    .scrollContentBackground(.hidden)
                                    .scrollDisabled(true)
                                    .padding(.horizontal, -5)
                                    .accessibilityLabel("Meeting title")
                                }

                            FlowLayout(spacing: 8) {
                                MetaChip(
                                    icon: "calendar",
                                    text: (store.folder.map(store.date) ?? .now).formatted(date: .abbreviated, time: .shortened),
                                    iconColor: Theme.pillCoral
                                )
                                if let proj = currentProject {
                                    MetaChip(
                                        icon: proj.resolvedIcon(active: true),
                                        text: proj.name,
                                        iconColor: proj.resolvedColor
                                    )
                                }
                                if store.isViewingActiveRecording {
                                    MetaChip(
                                        icon: store.recording.isPaused ? "pause.fill" : "waveform",
                                        text: store.recording.isPaused ? "Paused · \(audioDockLabel)" : "Recording · \(audioDockLabel)",
                                        iconColor: store.recording.isPaused ? .orange : Theme.recordRed
                                    )
                                } else if store.hasAudio {
                                    let durText = store.audioPlayer.duration > 0 ? store.audioPlayer.formattedDuration : "Audio"
                                    MetaChip(icon: "waveform", text: durText, iconColor: Theme.crimson)
                                }
                                if store.viewMode == .summary, let report = store.report, !report.isEmpty {
                                    MetaChip(icon: report.template.icon, text: report.displayTemplateName, iconColor: report.template.accentColor)
                                }
                            }
                        }

                        if store.isViewingActiveRecording {
                            if store.viewMode == .transcript {
                                transcriptBody
                            } else {
                                noteBody
                            }
                        } else {
                            switch store.viewMode {
                            case .summary:
                                summaryBody
                            case .emailFollowUp:
                                emailFollowUpBody
                            case .actionItems:
                                actionItemsBody
                            case .notes:
                                noteBody
                            case .transcript:
                                transcriptBody
                            }
                        }
                    }
                    .frame(maxWidth: 660, alignment: .leading)
                    .padding(.horizontal, 44)
                    .padding(.top, 26)
                    .padding(.bottom, 126)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .softTopScrollEdgeEffect()
            }

            // Soft bottom fade + floating dock
            VStack(spacing: 10) {
                audioStatusBanner

                if let progress = store.transcriptionProgress {
                    transcriptionProgressBar(progress)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if !store.message.isEmpty || store.isBusy {
                    HStack(spacing: 8) {
                        if store.isBusy { ProgressView().controlSize(.mini) }
                        if !store.message.isEmpty {
                            Text(store.message)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                    .shadow(color: .black.opacity(0.06), radius: 10, y: 3)
                }

                if store.isViewingActiveRecording && !store.recording.isPaused && store.viewMode != .transcript {
                    liveCaptionsOverlay
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                floatingDock
            }
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity)
            .background(
                LinearGradient(
                    colors: [Theme.canvas.opacity(0), Theme.canvas.opacity(0.88), Theme.canvas],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 112)
                .allowsHitTesting(false),
                alignment: .bottom
            )
        }
    }

    // MARK: - Transcription Progress Pill

    private func transcriptionProgressBar(_ progress: WhisperTranscriptionService.TranscriptionProgress) -> some View {
        let clamped = min(1.0, max(0.0, progress.fraction))
        let percent = Int((clamped * 100).rounded())

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.crimson)
                    .symbolEffect(.variableColor.iterative, isActive: clamped < 1.0)

                Text(progress.stage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)

                if let track = progress.track {
                    Text(shortSource(track))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.muted)
                }

                if let language = progress.languageDisplayName {
                    HStack(spacing: 3.5) {
                        Image(systemName: "globe")
                            .font(.system(size: 9.5, weight: .medium))
                        Text(language)
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(Theme.ink.opacity(0.85))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Theme.surface.opacity(0.9), in: Capsule())
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 0.75))
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }

                Spacer(minLength: 10)

                Text("\(percent)%")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.muted)
                    .contentTransition(.numericText())

                Button {
                    store.cancelProcessing()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 20, height: 20)
                        .background(Theme.surface.opacity(0.9), in: Circle())
                        .overlay(Circle().stroke(Theme.border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .help("Cancel transcription")
                .accessibilityLabel("Cancel transcription")
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Theme.border.opacity(0.7))
                    Capsule()
                        .fill(Theme.obsidian)
                        .frame(width: max(6, geo.size.width * clamped))
                        .animation(.easeOut(duration: 0.28), value: clamped)
                }
            }
            .frame(height: 3.5)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(width: 376)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Theme.borderStrong, lineWidth: 1))
        .shadow(color: .black.opacity(0.10), radius: 16, y: 6)
        .animation(.easeOut(duration: 0.2), value: progress.detectedLanguage)
    }

    // MARK: - Floating Live Captions Bar

    @ViewBuilder
    private var liveCaptionsOverlay: some View {
        if showLiveCaptions {
            let latest = store.passages.last
            let isMic = (latest?.source ?? "Microphone") == "Microphone"

            HStack(alignment: .center, spacing: 10) {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        store.viewMode = .transcript
                    }
                } label: {
                    HStack(alignment: .center, spacing: 9) {
                        if let latest {
                            HStack(spacing: 4.5) {
                                Image(systemName: isMic ? "mic.fill" : "waveform")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(isMic ? Theme.muted : Theme.pillIndigo)
                                Text(displaySpeaker(latest.source))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.ink)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Theme.surface.opacity(0.9), in: Capsule())
                            .overlay(Capsule().stroke(Theme.border, lineWidth: 0.75))

                            Text(latest.text)
                                .font(.system(size: 12.5))
                                .foregroundStyle(latest.isVolatile ? Theme.muted : Theme.ink.opacity(0.94))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Image(systemName: "waveform")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.subtle)
                            Text(store.recording.liveStatus.isEmpty ? "Listening for speech…" : store.recording.liveStatus)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Theme.subtle)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open full live Transcript (⌘5)")
                .accessibilityLabel("Open full live Transcript")

                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showLiveCaptions = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.subtle)
                        .frame(width: 20, height: 20)
                        .background(Theme.surface.opacity(0.9), in: Circle())
                        .overlay(Circle().stroke(Theme.border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .help("Hide live captions")
                .accessibilityLabel("Hide live captions")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(maxWidth: 520)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Theme.borderStrong, lineWidth: 1))
            .shadow(color: .black.opacity(0.08), radius: 14, y: 4)
            .animation(.easeOut(duration: 0.16), value: latest?.text)
        } else {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    showLiveCaptions = true
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Theme.live)
                        .frame(width: 5.5, height: 5.5)
                    Text("Live captions")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                .shadow(color: .black.opacity(0.05), radius: 8, y: 2)
            }
            .buttonStyle(.plain)
            .help("Show floating live captions")
        }
    }

    var shareActionsPopover: some View {
        let canExport = !(store.folder == nil && store.draft.writing.isEmpty && store.report == nil)
        let copyLabel: String = switch store.viewMode {
        case .summary: "Copy summary"
        case .emailFollowUp: "Copy follow-up email"
        case .actionItems: "Copy action items"
        case .notes, .transcript: "Copy as Markdown"
        }

        return VStack(alignment: .leading, spacing: 2) {
            MenuRow(icon: "doc.on.doc", title: copyLabel, disabled: !canExport) {
                showShareMenu = false
                copyText(store.copyTextForCurrentView())
            }

            if let email = store.report?.followUpEmail, !email.isEmpty {
                MenuRow(icon: "paperplane", title: "Open follow-up in Mail…") {
                    showShareMenu = false
                    store.openFollowUpInMail()
                }
            }

            Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 4)

            MenuRow(icon: "doc.text", title: "Export as Markdown…", disabled: !canExport) {
                showShareMenu = false
                store.saveMarkdownExport()
            }
        }
        .padding(7)
        .frame(width: 244)
        .background(Theme.card)
    }

    var toolbarMeetingTitle: String {
        let trimmed = store.draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let folder = store.folder { return store.title(folder) }
        return "New note"
    }

    var noteActionsPopover: some View {
        let canExport = !(store.folder == nil && store.draft.writing.isEmpty)
        return VStack(alignment: .leading, spacing: 2) {
            Text("EXPORT")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.subtle)
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 2)

            MenuRow(icon: "doc.text", title: "Export as Markdown…", disabled: !canExport) {
                showNoteMenu = false
                store.saveMarkdownExport()
            }
            MenuRow(icon: "doc.on.doc", title: "Copy as Markdown", disabled: !canExport) {
                showNoteMenu = false
                copyMarkdown()
            }
            MenuRow(icon: "folder", title: "Open recordings in Finder") {
                showNoteMenu = false
                NSWorkspace.shared.open(store.library)
            }
            if store.hasAudio {
                MenuRow(
                    icon: "mic.badge.plus",
                    title: "Continue recording",
                    iconColor: Theme.recordRed,
                    disabled: store.processingAI || store.recording.isRecording || store.recording.isBusyTransitioning
                ) {
                    showNoteMenu = false
                    Task { await store.continueRecording() }
                }
                MenuRow(
                    icon: "waveform.badge.magnifyingglass",
                    title: "Re-transcribe audio",
                    disabled: store.processingAI || store.isViewingActiveRecording
                ) {
                    showNoteMenu = false
                    store.startTranscription(force: true)
                }
            }

            Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 4)

            Text("ORGANIZE")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.subtle)
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .padding(.bottom, 2)

            MenuRow(
                icon: "folder.badge.plus",
                title: "Auto-file into a project",
                iconColor: Theme.pillIndigo,
                disabled: store.processingAI || store.passages.isEmpty
            ) {
                showNoteMenu = false
                Task { await store.projectFromNote() }
            }
            MenuRow(
                icon: "folder.badge.plus",
                title: "Move to project",
                trailingIcon: showMoveProjects ? "chevron.down" : "chevron.right",
                disabled: store.processingAI
            ) {
                withAnimation(.easeOut(duration: 0.15)) {
                    showMoveProjects.toggle()
                }
            }

            if showMoveProjects {
                VStack(alignment: .leading, spacing: 1) {
                    MenuRow(icon: "tray", title: "Unfiled", trailingIcon: store.draft.project == nil ? "checkmark" : nil) {
                        store.edit { $0.project = nil }
                        store.filter = nil
                        showNoteMenu = false
                    }
                    ForEach(store.projects) { project in
                        MenuRow(
                            icon: project.resolvedIcon(active: store.draft.project == project.id),
                            title: project.name,
                            iconColor: project.resolvedColor,
                            trailingIcon: store.draft.project == project.id ? "checkmark" : nil
                        ) {
                            store.edit { $0.project = project.id }
                            store.filter = project.id
                            showNoteMenu = false
                        }
                    }
                }
                .padding(.leading, 12)
                .padding(.vertical, 2)
            }

            Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 4)

            MenuRow(
                icon: "trash",
                title: "Move note to Trash",
                destructive: true,
                disabled: store.processingAI || store.folder == nil || store.isViewingActiveRecording
            ) {
                showNoteMenu = false
                confirmingDelete = true
            }
        }
        .padding(7)
        .frame(width: 258)
        .background(Theme.card)
    }

    var newProjectSheet: some View {
        ProjectEditorSheet(
            title: "New project",
            confirmTitle: "Create",
            onCancel: { adding = false },
            onSave: { name, description, colorID, icon, vocabulary in
                store.createProject(
                    name,
                    assign: false,
                    projectDescription: description,
                    colorID: colorID,
                    icon: icon,
                    vocabulary: vocabulary
                )
                adding = false
            }
        )
    }

    func renameProjectSheet(for project: Project) -> some View {
        ProjectEditorSheet(
            title: "Edit project",
            confirmTitle: "Save",
            initialName: project.name,
            initialDescription: project.projectDescription,
            initialColorID: project.colorID,
            initialIcon: project.icon,
            initialVocabulary: project.vocabulary,
            onCancel: { renamingProject = nil },
            onSave: { name, description, colorID, icon, vocabulary in
                store.updateProject(
                    project,
                    name: name,
                    projectDescription: description,
                    colorID: colorID,
                    icon: icon,
                    vocabulary: vocabulary
                )
                renamingProject = nil
            }
        )
    }

    // MARK: - Helpers

    var currentProject: Project? {
        store.draft.project.flatMap { id in store.projects.first { $0.id == id } }
    }

    var currentProjectName: String? {
        currentProject?.name
    }

    var stagedImageStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(pendingImages.enumerated()), id: \.offset) { idx, url in
                    ZStack(alignment: .topTrailing) {
                        if let img = AttachmentPreviewCache.image(for: url) {
                            Image(nsImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border, lineWidth: 1))
                        } else {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Theme.surface)
                                .frame(width: 48, height: 48)
                                .overlay(Image(systemName: "photo").foregroundStyle(Theme.subtle))
                        }
                        Button {
                            pendingImages.remove(at: idx)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.obsidianFg, Theme.obsidian)
                        }
                        .buttonStyle(.plain)
                        .offset(x: 4, y: -4)
                        .accessibilityLabel("Remove attached image")
                    }
                    .padding(.top, 4)
                    .padding(.trailing, 4)
                }
            }
        }
    }

    func chatImageRow(_ filenames: [String], size: CGFloat) -> some View {
        HStack(spacing: 6) {
            ForEach(filenames, id: \.self) { file in
                if let url = store.attachmentURL(file), let img = AttachmentPreviewCache.image(for: url) {
                    Button { previewFileURL = url } label: {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: size, height: size)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Preview image")
                }
            }
        }
    }

    var canAsk: Bool {
        let hasText = !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasInput = hasText || !pendingImages.isEmpty
        let ollamaAvailable = stats.connected || stats.installation.isInstalled
        return !store.processingAI && !store.asking && !dictation.isActive && hasInput && ollamaAvailable
    }

    func submitQuestion() {
        let q = question
        let imgs = pendingImages
        guard canAsk else { return }
        question = ""
        pendingImages = []
        store.startAsk(q, imageURLs: imgs, includePrivateNotes: includePrivateNotesInAsk, stats: stats)
    }

    func copyMarkdown() {
        copyText(store.exportMarkdown(includeTranscript: false))
    }

    func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedFeedback = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copiedFeedback = false
        }
    }

    func shortSource(_ source: String) -> String {
        source == "Microphone" ? "Mic" : source
    }

    func shortGB(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824
        return gb >= 10 ? String(format: "%.0fG", gb) : String(format: "%.1fG", gb)
    }
}
