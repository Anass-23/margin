import AppKit
import Foundation
import Observation
import OSLog
import UniformTypeIdentifiers

extension Notification.Name {
    static let marginFlushPendingEdits = Notification.Name("MarginFlushPendingEdits")
}

/// Focused `@Observable` store managing projects, meeting notes, atomic `Meeting.json` persistence,
/// document block mutations, and local AI workflows, composed with `RecordingSession` and `AudioPlayerController`.
@MainActor
@Observable
final class NoteStore {
    let library: URL
    let recording: RecordingSession
    let audioPlayer = AudioPlayerController()

    var projects = [Project]()
    var filter: UUID?
    var search = ""
    var folders = [URL]()
    var details = [URL: MeetingDetails]()
    var folder: URL?
    var draft = MeetingDetails()
    var passages = [Passage]()
    var report: MeetingReport?
    var selectedTemplate: MeetingTemplate = .general
    var customTemplates = [CustomTemplate]()
    var activeCustomTemplateID: UUID?
    var answers = [ChatTurn]()
    var attachments = [String]()
    var viewMode: MeetingViewMode = .notes
    var processingAI = false
    var transcriptionProgress: WhisperTranscriptionService.TranscriptionProgress?
    var asking = false
    var message = ""
    var recoveredRecordingBanner: String?

    @ObservationIgnored var saveTask: Task<Void, Never>?
    @ObservationIgnored var reportSaveTask: Task<Void, Never>?
    @ObservationIgnored var processingTask: Task<Void, Never>?
    @ObservationIgnored var askTask: Task<Void, Never>?
    @ObservationIgnored var activeAskTurnID: UUID?

    /// Legacy compatibility shim synced with `viewMode`.
    var tab: String {
        get { viewMode.rawValue }
        set {
            if let mode = MeetingViewMode(rawValue: newValue) {
                viewMode = mode
            } else if newValue == "Transcript" {
                viewMode = .transcript
            } else {
                viewMode = .notes
            }
        }
    }

    var projectsFile: URL {
        library.deletingLastPathComponent().appending(path: "Projects.json")
    }

    var templatesFile: URL {
        library.deletingLastPathComponent().appending(path: "Templates.json")
    }

    var activeCustomTemplate: CustomTemplate? {
        guard let id = activeCustomTemplateID else { return nil }
        return customTemplates.first { $0.id == id }
    }

    var activeTemplateName: String {
        activeCustomTemplate?.name ?? selectedTemplate.rawValue
    }

    var activeTemplateIcon: String {
        activeCustomTemplate?.icon ?? selectedTemplate.icon
    }

    var activeProject: Project? {
        draft.project.flatMap { id in projects.first { $0.id == id } }
    }

    var activeProjectContext: String? {
        VocabularyPromptBuilder.ollamaProjectContextSection(
            projectName: activeProject?.name,
            projectDescription: activeProject?.projectDescription
        )
    }

    var activeVocabulary: [String] {
        VocabularyPromptBuilder.merge(
            project: activeProject?.vocabulary ?? [],
            global: VocabularyPromptBuilder.globalTerms,
            notes: combinedUserNotesText()
        )
    }

    var activeWhisperPrompt: String {
        VocabularyPromptBuilder.whisperInitialPrompt(
            project: activeProject?.vocabulary ?? [],
            global: VocabularyPromptBuilder.globalTerms,
            meetingTitle: draft.title,
            notes: combinedUserNotesText()
        )
    }

    var isViewingActiveRecording: Bool {
        folder != nil && folder == recording.activeRecordingFolder
    }

    var canSwitchModels: Bool {
        !processingAI && !recording.isRecording && !recording.isBusyTransitioning
    }

    var isBusy: Bool {
        processingAI || recording.isBusyTransitioning
    }

    var visibleFolders: [URL] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return folders.filter { url in
            if let filter, details[url]?.project != filter { return false }
            guard !query.isEmpty else { return true }
            if title(url).localizedCaseInsensitiveContains(query) { return true }
            if let writing = details[url]?.writing, writing.localizedCaseInsensitiveContains(query) { return true }
            return false
        }
    }

    func hasAudio(in dir: URL) -> Bool {
        ["Microphone", "Call"].contains {
            WhisperTranscriptionService.shared.audioURL(in: dir, track: $0) != nil
        }
    }

    var hasAudio: Bool {
        guard let folder else { return false }
        return hasAudio(in: folder)
    }

    init(
        library: URL = URL.applicationSupportDirectory.appending(path: "Margin/Meetings"),
        startMonitoring: Bool = true
    ) {
        var startupError: String?
        do {
            try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        } catch {
            startupError = error.localizedDescription
        }
        let canonicalLibrary = library.resolvingSymlinksInPath().standardizedFileURL
        self.library = canonicalLibrary
        self.recording = RecordingSession(autoStartMonitoring: startMonitoring)
        wireRecordingCallbacks()

        if let startupError {
            message = startupError
            return
        }

        do {
            let recovered = AudioTrackWriter.recoverInterruptedRecordings(in: canonicalLibrary)
                .map { $0.resolvingSymlinksInPath().standardizedFileURL }
            if FileManager.default.fileExists(atPath: projectsFile.path) {
                projects = try JSONDecoder().decode([Project].self, from: Data(contentsOf: projectsFile))
            }
            if FileManager.default.fileExists(atPath: templatesFile.path) {
                customTemplates = (try? JSONDecoder().decode([CustomTemplate].self, from: Data(contentsOf: templatesFile))) ?? []
            }
            let entries = try FileManager.default.contentsOfDirectory(
                at: canonicalLibrary,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: .skipsHiddenFiles
            )
            folders = entries
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .map { $0.resolvingSymlinksInPath().standardizedFileURL }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
            for url in folders {
                let file = url.appending(path: "Meeting.json")
                if FileManager.default.fileExists(atPath: file.path) {
                    details[url] = try JSONDecoder().decode(MeetingDetails.self, from: Data(contentsOf: file))
                }
            }
            if !recovered.isEmpty {
                recoveredRecordingBanner = "Recovered audio from an interrupted recording. Click Transcribe when ready."
                AppLog.lifecycle.notice("Recovered \(recovered.count, privacy: .public) interrupted recording(s) on launch")
                let initialSelection = recovered.first(where: { folders.contains($0) }) ?? recovered.first ?? folders.first
                select(initialSelection)
            } else {
                select(folders.first)
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func wireRecordingCallbacks() {
        recording.onLivePassagesUpdated = { [weak self] recFolder, snapshot in
            guard let self, self.folder == recFolder else { return }
            self.passages = snapshot
        }
        recording.onUnexpectedStop = { [weak self] reason in
            await self?.stopRecording(reason)
        }
        recording.onStatusMessage = { [weak self] status in
            self?.message = status
        }
    }

    // MARK: - Selection, Persistence & Projects

    func date(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .now
    }

    func title(_ url: URL) -> String {
        if let text = details[url]?.title, !text.isEmpty { return text }
        return "Meeting · " + date(url).formatted(date: .abbreviated, time: .shortened)
    }

    func select(_ url: URL?) {
        guard !processingAI else { return }
        flushSave()
        flushReportSave()
        audioPlayer.stop()
        folder = url
        draft = url.flatMap { details[$0] } ?? MeetingDetails(project: filter)
        passages = []
        report = nil
        answers = []
        attachments = []
        viewMode = .notes
        message = ""
        guard let url else {
            audioPlayer.prepare(folder: nil)
            return
        }

        do {
            if url == recording.activeRecordingFolder {
                passages = recording.livePassages
            } else if let transcript = Engines.existingTranscriptFile(url) {
                passages = try JSONDecoder().decode([Passage].self, from: Data(contentsOf: transcript))
            }

            if let reportFile = Engines.existingReportFile(url) {
                let loaded = try JSONDecoder().decode(MeetingReport.self, from: Data(contentsOf: reportFile))
                report = loaded
                selectedTemplate = loaded.template
                if let customName = loaded.customTemplateName,
                   let match = customTemplates.first(where: { $0.name == customName }) {
                    activeCustomTemplateID = match.id
                } else {
                    activeCustomTemplateID = nil
                }
                if !loaded.isEmpty && url != recording.activeRecordingFolder {
                    viewMode = .summary
                }
            }

            let chatFile = url.appending(path: "Chat.json")
            if FileManager.default.fileExists(atPath: chatFile.path) {
                answers = try JSONDecoder().decode([ChatTurn].self, from: Data(contentsOf: chatFile))
            }

            let attachDir = url.appending(path: "Attachments")
            if let files = try? FileManager.default.contentsOfDirectory(atPath: attachDir.path) {
                attachments = files.filter { !$0.hasPrefix(".") }.sorted()
            }
        } catch {
            message = error.localizedDescription
        }

        audioPlayer.prepare(folder: url)
    }

    func setEngine(_ key: String, _ value: String) {
        guard canSwitchModels else { return }
        UserDefaults.standard.set(value, forKey: key)
        if key == "whisperModel" {
            Task { await WhisperEngine.shared.evict() }
        }
        select(folder)
    }

    @discardableResult
    func save() throws -> URL {
        saveTask?.cancel()
        saveTask = nil
        let rawURL = folder ?? library.appending(
            path: Date.now.formatted(.iso8601).replacingOccurrences(of: ":", with: "-") + "-" + UUID().uuidString.prefix(6),
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: rawURL, withIntermediateDirectories: true)
        let url = rawURL.resolvingSymlinksInPath().standardizedFileURL
        try JSONEncoder().encode(draft).write(to: url.appending(path: "Meeting.json"), options: .atomic)
        details[url] = draft
        if folder == nil {
            folder = url
            folders.insert(url, at: 0)
        }
        return url
    }

    func flushSave() {
        guard saveTask != nil else { return }
        do {
            try save()
        } catch {
            AppLog.storage.error("Failed to flush meeting save: \(error.localizedDescription, privacy: .public)")
            message = error.localizedDescription
        }
    }

    func dismissRecoveredBanner() {
        recoveredRecordingBanner = nil
    }

    /// Synchronously flushes any buffered editor blocks and `Meeting.json`, stops playback/AI tasks,
    /// and finalizes any active recording session cleanly for `⌘Q` termination without starting Whisper.
    func stopAndFinalizeForTermination() async {
        NotificationCenter.default.post(name: .marginFlushPendingEdits, object: nil)
        flushSave()
        flushReportSave()
        audioPlayer.stop()
        if asking || askTask != nil {
            askTask?.cancel()
            askTask = nil
            activeAskTurnID = nil
            asking = false
            processingAI = false
        }
        if recording.isRecording || recording.isBusyTransitioning {
            AppLog.lifecycle.notice("Stopping and finalizing active recording for app termination")
        }
        await recording.stopForTermination()
        flushSave()
    }

    func edit(_ change: (inout MeetingDetails) -> Void) {
        change(&draft)
        draft.syncDerived()
        if let folder {
            details[folder] = draft
        }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            do {
                try self.save()
            } catch {
                self.message = error.localizedDescription
            }
        }
    }

    func createProject(
        _ text: String,
        assign: Bool,
        projectDescription: String = "",
        colorID: String? = nil,
        icon: String? = nil,
        vocabulary: [String] = []
    ) {
        guard !processingAI else { return }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let cleanDescription = projectDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanVocabulary = VocabularyPromptBuilder.deduplicate(vocabulary)
        do {
            let project = projects.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
                ?? Project(
                    id: UUID(),
                    name: name,
                    projectDescription: cleanDescription,
                    colorID: colorID,
                    icon: icon,
                    vocabulary: cleanVocabulary
                )
            if !projects.contains(where: { $0.id == project.id }) {
                let next = projects + [project]
                try FileManager.default.createDirectory(at: projectsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(next).write(to: projectsFile, options: .atomic)
                projects = next
            }
            if assign {
                edit { $0.project = project.id }
                filter = project.id
            } else {
                filter = project.id
                select(visibleFolders.first)
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func renameProject(_ project: Project, to newName: String) {
        updateProject(
            project,
            name: newName,
            projectDescription: project.projectDescription,
            colorID: project.colorID,
            icon: project.icon,
            vocabulary: project.vocabulary
        )
    }

    func updateProject(
        _ project: Project,
        name newName: String,
        projectDescription: String? = nil,
        colorID: String?,
        icon: String?,
        vocabulary: [String]? = nil
    ) {
        guard !processingAI else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !projects.contains(where: { $0.id != project.id && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) else {
            message = "A project named \"\(trimmed)\" already exists."
            return
        }
        let resolvedDescription = projectDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? project.projectDescription
        let resolvedVocabulary = vocabulary.map(VocabularyPromptBuilder.deduplicate) ?? project.vocabulary
        do {
            let next = projects.map {
                $0.id == project.id
                    ? Project(
                        id: $0.id,
                        name: trimmed,
                        projectDescription: resolvedDescription,
                        colorID: colorID,
                        icon: icon,
                        vocabulary: resolvedVocabulary
                    )
                    : $0
            }
            try JSONEncoder().encode(next).write(to: projectsFile, options: .atomic)
            projects = next
        } catch {
            message = error.localizedDescription
        }
    }

    func deleteProject(_ project: Project) {
        guard !processingAI else { return }
        do {
            let next = projects.filter { $0.id != project.id }
            try JSONEncoder().encode(next).write(to: projectsFile, options: .atomic)
            projects = next

            // Safely unassign meetings belonging to this project back to All notes
            for url in folders {
                if var item = details[url], item.project == project.id {
                    item.project = nil
                    details[url] = item
                    try JSONEncoder().encode(item).write(to: url.appending(path: "Meeting.json"), options: .atomic)
                }
            }
            if draft.project == project.id {
                draft.project = nil
            }
            if filter == project.id {
                filter = nil
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func assignMeeting(_ url: URL, to projectID: UUID?) {
        guard !processingAI else { return }
        if url == folder {
            edit { $0.project = projectID }
            return
        }
        do {
            var item = details[url] ?? MeetingDetails()
            item.project = projectID
            details[url] = item
            try JSONEncoder().encode(item).write(to: url.appending(path: "Meeting.json"), options: .atomic)
        } catch {
            message = error.localizedDescription
        }
    }

    func meetingCount(in projectID: UUID) -> Int {
        folders.filter { details[$0]?.project == projectID }.count
    }

    func deleteCurrent() {
        guard let current = folder else { return }
        deleteMeeting(current)
    }

    func deleteMeeting(_ target: URL) {
        guard !processingAI, target != recording.activeRecordingFolder else { return }
        let wasSelected = (target == folder)
        if wasSelected {
            saveTask?.cancel()
            saveTask = nil
            audioPlayer.stop()
        }
        do {
            try FileManager.default.trashItem(at: target, resultingItemURL: nil)
            folders.removeAll { $0 == target }
            details.removeValue(forKey: target)
            if wasSelected {
                select(visibleFolders.first)
            }
        } catch {
            message = error.localizedDescription
        }
    }

    // MARK: - Recording & Playback Orchestration

    func startRecording() async {
        guard !recording.isRecording, !recording.isBusyTransitioning, !processingAI, !hasAudio else { return }
        dismissRecoveredBanner()
        audioPlayer.stop()
        do {
            let dir = try save()
            tab = "Notes"
            passages = []
            message = ""
            try await recording.start(in: dir, initialPrompt: activeWhisperPrompt)
        } catch {
            message = error.localizedDescription
        }
    }

    func pauseRecording() async {
        guard recording.isRecording, !recording.isPaused else { return }
        await recording.pause()
    }

    func resumeRecording() async {
        guard recording.isPaused else { return }
        if recording.didChangeCaptureConfigWhilePaused,
           let recFolder = recording.activeRecordingFolder {
            // Mode, target app, or microphone changed while paused: cleanly finalize and reopen
            // in append mode so the new capture configuration (e.g. Solo -> Meeting) aligns seamlessly.
            await stopRecording()
            if folder != recFolder {
                select(recFolder)
            }
            await continueRecording()
            return
        }
        await recording.resume()
    }

    func togglePauseRecording() async {
        if recording.isPaused {
            await resumeRecording()
        } else if recording.isRecording {
            await pauseRecording()
        }
    }

    /// Reopens an existing finalized or crash-recovered meeting and appends new audio seamlessly.
    func continueRecording() async {
        guard !recording.isRecording, !recording.isBusyTransitioning, !processingAI,
              let dir = folder, hasAudio(in: dir) else { return }
        dismissRecoveredBanner()
        audioPlayer.stop()
        do {
            _ = try save()
            message = ""
            try await recording.start(
                in: dir,
                initialPrompt: activeWhisperPrompt,
                append: true,
                existingPassages: passages
            )
        } catch {
            message = error.localizedDescription
        }
    }

    func stopRecording(_ reason: String = "") async {
        guard recording.isRecording else { return }
        let (recFolder, issues, capturedLive) = await recording.stop(reason: reason)
        guard let recFolder else { return }

        if issues.isEmpty {
            if !capturedLive.isEmpty {
                let savedFile = Engines.transcriptFile(recFolder)
                try? JSONEncoder().encode(capturedLive).write(to: savedFile, options: .atomic)
                if folder == recFolder {
                    passages = capturedLive
                }
            }
            message = ""
        } else {
            message = issues.joined(separator: " · ")
        }

        if folder == recFolder {
            audioPlayer.prepare(folder: recFolder, forceReload: true)
        }
    }

    /// One-click instant interception of an active call detected by CoreAudio HAL.
    func recordDetectedCall(_ call: DetectedCall) async {
        guard !recording.isRecording, !recording.isBusyTransitioning, !processingAI else { return }
        if hasAudio {
            select(nil)
        }
        if recording.captureMode == .micOnly {
            recording.captureMode = .systemAndMic
        } else if recording.captureMode == .appAndMic {
            await recording.loadApps()
            if recording.apps.contains(where: { $0.pid == call.pid }) {
                recording.selection = call.pid
            } else {
                recording.captureMode = .systemAndMic
            }
        }
        await startRecording()
    }

    func play(_ passage: Passage) {
        if let err = audioPlayer.play(passage, in: folder, passages: passages) {
            message = err
        } else if folder != nil {
            message = ""
        }
    }

    func playFromPassage(_ passage: Passage) {
        if let err = audioPlayer.playFromPassage(passage, in: folder, passages: passages) {
            message = err
        } else if folder != nil {
            message = ""
        }
    }

    func toggleFullPlayback() {
        if let err = audioPlayer.togglePlayPause(in: folder, passages: passages) {
            message = err
        } else if folder != nil {
            message = ""
        }
    }

    func seekPlayback(to time: TimeInterval) {
        audioPlayer.seek(to: time, in: folder, passages: passages)
    }

    func stopPlayback() {
        audioPlayer.stop()
    }

    // MARK: - Custom Templates

    func createCustomTemplate(name: String, icon: String, guidance: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGuidance = guidance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedGuidance.isEmpty else { return }

        let template = CustomTemplate(name: trimmedName, icon: icon, guidance: trimmedGuidance)
        let next = customTemplates + [template]
        do {
            try FileManager.default.createDirectory(at: templatesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: templatesFile, options: .atomic)
            customTemplates = next
            activeCustomTemplateID = template.id
        } catch {
            message = error.localizedDescription
        }
    }

    func deleteCustomTemplate(id: UUID) {
        let next = customTemplates.filter { $0.id != id }
        do {
            try JSONEncoder().encode(next).write(to: templatesFile, options: .atomic)
            customTemplates = next
            if activeCustomTemplateID == id {
                activeCustomTemplateID = nil
            }
        } catch {
            message = error.localizedDescription
        }
    }

    // MARK: - AI Synthesis, Action Items, Follow-up Email & Streaming Q&A

    private func persistReport(_ current: MeetingReport, in targetFolder: URL) {
        do {
            try JSONEncoder().encode(current).write(to: Engines.reportFile(targetFolder), options: .atomic)
        } catch {
            AppLog.storage.error("Failed to save meeting report: \(error.localizedDescription, privacy: .public)")
            message = error.localizedDescription
        }
    }

    func flushReportSave() {
        guard reportSaveTask != nil else { return }
        reportSaveTask?.cancel()
        reportSaveTask = nil
        if let current = report, let folder {
            persistReport(current, in: folder)
        }
    }

    func toggleActionItem(id: UUID) {
        guard var current = report, let folder,
              let idx = current.actionItems.firstIndex(where: { $0.id == id }) else { return }
        current.actionItems[idx].completed.toggle()
        report = current
        persistReport(current, in: folder)
    }

    func addActionItem(task: String, owner: String = "", dueDate: String = "") {
        let trimmedTask = task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTask.isEmpty else { return }
        let dir: URL
        if let existing = folder {
            dir = existing
        } else {
            do { dir = try save() } catch {
                message = error.localizedDescription
                return
            }
        }
        var current = report ?? MeetingReport(template: selectedTemplate, customTemplateName: activeCustomTemplate?.name)
        current.actionItems.append(ActionItem(
            task: trimmedTask,
            owner: owner.trimmingCharacters(in: .whitespacesAndNewlines),
            dueDate: dueDate.trimmingCharacters(in: .whitespacesAndNewlines)
        ))
        report = current
        persistReport(current, in: dir)
    }

    func removeActionItem(id: UUID) {
        guard var current = report, let folder else { return }
        current.actionItems.removeAll { $0.id == id }
        report = current
        persistReport(current, in: folder)
    }

    func updateFollowUpEmail(subject: String? = nil, body: String? = nil) {
        guard let folder else { return }
        var current = report ?? MeetingReport(template: selectedTemplate, customTemplateName: activeCustomTemplate?.name)
        var email = current.followUpEmail ?? FollowUpEmail()
        if let subject { email.subject = subject }
        if let body { email.body = body }
        current.followUpEmail = email
        report = current

        reportSaveTask?.cancel()
        let snapshot = current
        reportSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            self.persistReport(snapshot, in: folder)
            self.reportSaveTask = nil
        }
    }

    func generateFollowUpEmail(tone: EmailTone = .concise) async {
        guard !processingAI, !recording.isBusyTransitioning, !isViewingActiveRecording else { return }
        dismissRecoveredBanner()
        flushSave()

        let dir: URL
        if let existing = folder {
            dir = existing
        } else {
            do { dir = try save() } catch {
                message = error.localizedDescription
                return
            }
        }

        processingAI = true
        transcriptionProgress = nil
        defer {
            processingAI = false
            transcriptionProgress = nil
            processingTask = nil
        }

        do {
            if hasAudio(in: dir) && passages.isEmpty {
                let willDecode = !FileManager.default.fileExists(atPath: Engines.transcriptFile(dir).path)
                if willDecode {
                    transcriptionProgress = WhisperTranscriptionService.TranscriptionProgress(
                        fraction: 0.02,
                        track: nil,
                        stage: "Preparing Whisper \(Engines.name(Engines.whisper))…",
                        detectedLanguage: nil
                    )
                }
                passages = try await WhisperTranscriptionService.shared.transcribe(
                    folder: dir,
                    force: false,
                    initialPrompt: activeWhisperPrompt,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.processingAI else { return }
                            self.transcriptionProgress = progress
                        }
                    }
                )
                transcriptionProgress = nil
            }

            let userNotesText = combinedUserNotesText()
            guard !passages.isEmpty || !userNotesText.isEmpty || (report != nil && !(report?.isEmpty ?? true)) else {
                message = "Record audio or write notes first."
                return
            }

            message = "Drafting \(tone.rawValue.lowercased()) follow-up email with \(Engines.ollama)…"
            let email = try await MeetingAIService.shared.generateFollowUpEmail(
                passages: passages,
                userNotes: userNotesText,
                report: report,
                title: draft.title.isEmpty ? title(dir) : draft.title,
                meetingDate: date(dir),
                tone: tone,
                projectContext: activeProjectContext,
                vocabulary: activeVocabulary
            )

            var current = report ?? MeetingReport(template: selectedTemplate, customTemplateName: activeCustomTemplate?.name)
            current.followUpEmail = email
            report = current
            persistReport(current, in: dir)
            viewMode = .emailFollowUp
            message = ""
        } catch is CancellationError {
            message = ""
        } catch {
            message = error.localizedDescription
        }
    }

    func openFollowUpInMail() {
        guard let email = report?.followUpEmail, !email.isEmpty else { return }
        var components = URLComponents()
        components.scheme = "mailto"
        components.queryItems = [
            URLQueryItem(name: "subject", value: email.subject),
            URLQueryItem(name: "body", value: email.body)
        ]
        if let url = components.url {
            NSWorkspace.shared.open(url)
        }
    }

    private func combinedUserNotesText() -> String {
        draft.blocks.compactMap { block -> String? in
            switch block {
            case .text(_, let t):
                let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            case .table(let t):
                return t.markdown()
            case .code(let c) where !c.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                return c.markdown()
            default:
                return nil
            }
        }.joined(separator: "\n\n")
    }

    func startTranscription(force: Bool) {
        guard !processingAI, !recording.isBusyTransitioning, !isViewingActiveRecording else { return }
        processingTask?.cancel()
        processingTask = Task { [weak self] in
            await self?.process(withNotes: false, forceRetranscribe: force)
        }
    }

    func cancelProcessing() {
        processingTask?.cancel()
        processingTask = nil
        transcriptionProgress = nil
        message = ""
    }

    func process(withNotes: Bool, template: MeetingTemplate? = nil, forceRetranscribe: Bool = false) async {
        guard !processingAI, !recording.isBusyTransitioning, !isViewingActiveRecording else { return }
        dismissRecoveredBanner()
        let chosenTemplate = template ?? selectedTemplate
        selectedTemplate = chosenTemplate
        flushSave()

        let dir: URL
        if let existing = folder {
            dir = existing
        } else {
            do {
                dir = try save()
            } catch {
                message = error.localizedDescription
                return
            }
        }

        processingAI = true
        transcriptionProgress = nil
        defer {
            processingAI = false
            transcriptionProgress = nil
            processingTask = nil
        }

        do {
            if hasAudio(in: dir) {
                if !withNotes { tab = "Transcript" }
                let willDecode = forceRetranscribe || !FileManager.default.fileExists(atPath: Engines.transcriptFile(dir).path)
                if willDecode {
                    message = ""
                    transcriptionProgress = WhisperTranscriptionService.TranscriptionProgress(
                        fraction: 0.02,
                        track: nil,
                        stage: "Preparing Whisper \(Engines.name(Engines.whisper))…",
                        detectedLanguage: nil
                    )
                }
                passages = try await WhisperTranscriptionService.shared.transcribe(
                    folder: dir,
                    force: forceRetranscribe,
                    initialPrompt: activeWhisperPrompt,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.processingAI else { return }
                            self.transcriptionProgress = progress
                        }
                    }
                )
                transcriptionProgress = nil
                message = ""
            }
            if withNotes {
                try Task.checkCancellation()
                let userNotesText = combinedUserNotesText()
                guard !passages.isEmpty || !userNotesText.isEmpty else {
                    message = "Record audio or write notes first."
                    return
                }
                let activeCustom = activeCustomTemplate
                let templateLabel = activeCustom?.name ?? chosenTemplate.rawValue
                message = "Synthesizing \(templateLabel.lowercased()) brief with \(Engines.ollama)…"
                let generated = try await MeetingAIService.shared.generateReport(
                    passages: passages,
                    userNotes: userNotesText,
                    title: draft.title,
                    meetingDate: date(dir),
                    template: chosenTemplate,
                    customTemplate: activeCustom,
                    existingFollowUpEmail: report?.followUpEmail,
                    projectContext: activeProjectContext,
                    vocabulary: activeVocabulary,
                    folder: dir
                )
                report = generated
                if draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !generated.suggestedTitle.isEmpty {
                    edit { $0.title = generated.suggestedTitle }
                    flushSave()
                }
                message = generated.isEmpty ? "No key points extracted." : ""
                if viewMode == .notes || viewMode == .transcript {
                    viewMode = .summary
                }
            }
        } catch is CancellationError {
            message = ""
        } catch {
            message = error.localizedDescription
        }
    }

    func projectFromNote() async {
        guard !processingAI, !passages.isEmpty else { return }
        processingAI = true
        defer { processingAI = false }
        do {
            message = "Naming project with Ollama…"
            let name = try await MeetingAIService.shared.suggestProjectName(passages: passages, title: draft.title)
            message = ""
            createProject(name, assign: true)
        } catch {
            message = error.localizedDescription
        }
    }

    private func saveChat(_ dir: URL) {
        let completed = answers.filter { $0.pendingStatus == nil && !$0.isError }
        do {
            try JSONEncoder().encode(completed).write(to: dir.appending(path: "Chat.json"), options: .atomic)
        } catch {
            AppLog.storage.error("Failed to save chat history: \(error.localizedDescription, privacy: .public)")
            message = error.localizedDescription
        }
    }

    func startAsk(
        _ rawQuestion: String,
        imageURLs: [URL] = [],
        includePrivateNotes: Bool = true,
        stats: RuntimeViewModel
    ) {
        guard !processingAI, !asking else { return }
        askTask = Task {
            await performAsk(rawQuestion, imageURLs: imageURLs, includePrivateNotes: includePrivateNotes, stats: stats)
        }
    }

    func clearChat() {
        guard !asking else { return }
        answers = []
        if let folder {
            saveChat(folder)
        }
    }

    func stopAsk() {
        guard asking else { return }
        askTask?.cancel()
        askTask = nil
        if let turnID = activeAskTurnID, let idx = answers.firstIndex(where: { $0.id == turnID }) {
            answers[idx].pendingStatus = nil
            if answers[idx].text.isEmpty {
                answers[idx].text = "_Generation stopped._"
            }
            answers[idx].isError = false
        }
        activeAskTurnID = nil
        asking = false
        processingAI = false
        message = ""
    }

    private func updateChatTurn(id turnID: UUID, _ mutate: (inout ChatTurn) -> Void) {
        guard let idx = answers.firstIndex(where: { $0.id == turnID }) else { return }
        mutate(&answers[idx])
    }

    private func performAsk(
        _ rawQuestion: String,
        imageURLs: [URL] = [],
        includePrivateNotes: Bool = true,
        stats: RuntimeViewModel
    ) async {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !processingAI, (!question.isEmpty || !imageURLs.isEmpty) else { return }
        let effectiveQuestion = question.isEmpty ? "Describe the attached image(s) in the context of this meeting." : question

        processingAI = true
        asking = true
        defer {
            processingAI = false
            asking = false
            activeAskTurnID = nil
            askTask = nil
        }

        // Save any attached images to <meetingFolder>/Attachments/ immediately
        var savedImages = [String]()
        var base64Images = [String]()
        let dir: URL
        do {
            dir = try save()
            if !imageURLs.isEmpty {
                let attachDir = dir.appending(path: "Attachments")
                try FileManager.default.createDirectory(at: attachDir, withIntermediateDirectories: true)
                for src in imageURLs {
                    let scoped = src.startAccessingSecurityScopedResource()
                    defer { if scoped { src.stopAccessingSecurityScopedResource() } }
                    guard let nsImg = NSImage(contentsOf: src),
                          let tiff = nsImg.tiffRepresentation,
                          let rep = NSBitmapImageRep(data: tiff),
                          let pngData = rep.representation(using: .png, properties: [:]) else { continue }
                    let filename = "img-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6)).png"
                    try pngData.write(to: attachDir.appending(path: filename), options: .atomic)
                    savedImages.append(filename)
                    base64Images.append(pngData.base64EncodedString())
                }
                if !savedImages.isEmpty {
                    attachments.append(contentsOf: savedImages)
                    attachments.sort()
                }
            }
        } catch {
            message = error.localizedDescription
            return
        }

        // Optimistically render user's message + loading status immediately
        let initialStatus: String
        if !stats.connected {
            initialStatus = stats.installation.isInstalled ? "Starting Ollama…" : "Ollama is not installed"
        } else if !stats.running.contains(where: { $0.name == Engines.ollama }) {
            initialStatus = "Loading \(Engines.ollama)…"
        } else {
            initialStatus = "Thinking…"
        }

        let turnID = UUID()
        activeAskTurnID = turnID
        answers.append(ChatTurn(
            id: turnID,
            question: effectiveQuestion,
            images: savedImages,
            pendingStatus: initialStatus
        ))

        // Auto-start Ollama if offline
        if !stats.connected {
            if stats.installation.isInstalled {
                await stats.startOllama()
            }
            if Task.isCancelled { return }
            if !stats.connected {
                updateChatTurn(id: turnID) {
                    $0.pendingStatus = nil
                    $0.isError = true
                    $0.text = "Ollama is offline. Open Settings (⌘,) to start or install Ollama."
                }
                return
            }
            updateChatTurn(id: turnID) { $0.pendingStatus = "Loading \(Engines.ollama)…" }
        }

        let supportsVision = stats.modality(for: Engines.ollama) == .textAndImage
        let payloadImages = supportsVision ? base64Images : []

        do {
            try Task.checkCancellation()
            let combinedNotes: String
            if includePrivateNotes {
                let extraContext = draft.blocks.compactMap { block -> String? in
                    switch block {
                    case .table(let t):
                        return t.markdown()
                    case .code(let c) where !c.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                        return c.markdown()
                    default:
                        return nil
                    }
                }.joined(separator: "\n\n")
                combinedNotes = extraContext.isEmpty ? draft.writing : draft.writing + "\n\n" + extraContext
            } else {
                combinedNotes = ""
            }

            let reply = try await MeetingAIService.shared.ask(
                effectiveQuestion,
                passages: passages,
                writing: combinedNotes,
                report: report,
                title: draft.title,
                imagesBase64: payloadImages,
                projectContext: activeProjectContext,
                vocabulary: activeVocabulary,
                onPartial: { [weak self] partial in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeAskTurnID == turnID else { return }
                        self.updateChatTurn(id: turnID) {
                            $0.pendingStatus = nil
                            $0.text = partial
                        }
                    }
                }
            )
            try Task.checkCancellation()
            var finalText = reply.text
            if !savedImages.isEmpty && !supportsVision {
                finalText += "\n\n_Image saved to this meeting. Switch to a **Text & Image** model in Settings to analyze images._"
            }
            updateChatTurn(id: turnID) {
                $0.text = finalText
                $0.citations = reply.citations
                $0.pendingStatus = nil
                $0.isError = false
            }
            saveChat(dir)
            message = ""
        } catch is CancellationError {
            updateChatTurn(id: turnID) {
                $0.pendingStatus = nil
                $0.isError = false
                if $0.text.isEmpty { $0.text = "_Generation stopped._" }
            }
        } catch let urlError as URLError where urlError.code == .cancelled {
            updateChatTurn(id: turnID) {
                $0.pendingStatus = nil
                $0.isError = false
                if $0.text.isEmpty { $0.text = "_Generation stopped._" }
            }
        } catch {
            updateChatTurn(id: turnID) {
                $0.pendingStatus = nil
                $0.isError = true
                $0.text = error.localizedDescription
            }
        }
    }

    // MARK: - Document Blocks & Attachments

    func attachmentURL(_ filename: String) -> URL? {
        folder?.appending(path: "Attachments").appending(path: filename)
    }

    func isImageAttachment(_ filename: String) -> Bool {
        NoteExporter.isImageFilename(filename)
    }

    func isPDFAttachment(_ filename: String) -> Bool {
        NoteExporter.isPDFFilename(filename)
    }

    func attachmentSize(_ filename: String) -> String {
        guard let url = attachmentURL(filename),
              let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return "" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    @discardableResult
    func insertTextBlock(at index: Int) -> UUID {
        let newID = UUID()
        edit { details in
            let safe = min(max(0, index), details.blocks.count)
            details.blocks.insert(.text(id: newID, content: ""), at: safe)
        }
        flushSave()
        return newID
    }

    private func copyAttachmentFiles(_ urls: [URL]) throws -> [String] {
        let dir = try save()
        let attachDir = dir.appending(path: "Attachments")
        try FileManager.default.createDirectory(at: attachDir, withIntermediateDirectories: true)
        var addedNames = [String]()
        for src in urls {
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            let original = src.lastPathComponent
            let ext = src.pathExtension
            let stem = src.deletingPathExtension().lastPathComponent
            var targetName = original
            var counter = 2
            while FileManager.default.fileExists(atPath: attachDir.appending(path: targetName).path) {
                targetName = ext.isEmpty ? "\(stem)-\(counter)" : "\(stem)-\(counter).\(ext)"
                counter += 1
            }
            try FileManager.default.copyItem(at: src, to: attachDir.appending(path: targetName))
            if !attachments.contains(targetName) {
                attachments.append(targetName)
            }
            addedNames.append(targetName)
        }
        attachments.sort()
        return addedNames
    }

    func addAttachments(_ urls: [URL], at index: Int) {
        guard !urls.isEmpty else { return }
        do {
            let addedNames = try copyAttachmentFiles(urls)
            if !addedNames.isEmpty {
                let newBlocks = addedNames.map { NoteBlock.file(id: UUID(), filename: $0) }
                edit { details in
                    let safe = min(max(0, index), details.blocks.count)
                    details.blocks.insert(contentsOf: newBlocks, at: safe)
                    let afterIdx = safe + newBlocks.count
                    if afterIdx >= details.blocks.count || !details.blocks[afterIdx].isText {
                        details.blocks.insert(.text(id: UUID(), content: ""), at: afterIdx)
                    }
                }
                flushSave()
            }
            message = ""
        } catch {
            message = error.localizedDescription
        }
    }

    func addAttachments(_ urls: [URL], after blockID: UUID? = nil, cursorOffset: Int? = nil) {
        guard !urls.isEmpty else { return }
        do {
            let addedNames = try copyAttachmentFiles(urls)
            if !addedNames.isEmpty {
                let newBlocks = addedNames.map { NoteBlock.file(id: UUID(), filename: $0) }
                insertBlocks(newBlocks, after: blockID, cursorOffset: cursorOffset)
            }
            message = ""
        } catch {
            message = error.localizedDescription
        }
    }

    func insertPastedImage(_ image: NSImage, after blockID: UUID? = nil, cursorOffset: Int? = nil) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let pngData = rep.representation(using: .png, properties: [:]) else { return }
        do {
            let dir = try save()
            let attachDir = dir.appending(path: "Attachments")
            try FileManager.default.createDirectory(at: attachDir, withIntermediateDirectories: true)
            let filename = "image-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(5)).png"
            try pngData.write(to: attachDir.appending(path: filename), options: .atomic)
            if !attachments.contains(filename) {
                attachments.append(filename)
                attachments.sort()
            }
            insertBlocks([.file(id: UUID(), filename: filename)], after: blockID, cursorOffset: cursorOffset)
            message = ""
        } catch {
            message = error.localizedDescription
        }
    }

    func insertTable(after blockID: UUID? = nil, cursorOffset: Int? = nil) {
        insertBlocks([.table(NoteTable())], after: blockID, cursorOffset: cursorOffset)
    }

    func insertCode(after blockID: UUID? = nil, cursorOffset: Int? = nil) {
        insertBlocks([.code(NoteCode())], after: blockID, cursorOffset: cursorOffset)
    }

    private func insertBlocks(_ newBlocks: [NoteBlock], after blockID: UUID?, cursorOffset: Int? = nil) {
        edit { details in
            if let blockID, let idx = details.blocks.firstIndex(where: { $0.id == blockID }) {
                // If cursor is inside a text block, split the text cleanly right at the cursor!
                if case .text(let tid, let content) = details.blocks[idx], let offset = cursorOffset {
                    let ns = content as NSString
                    let clamped = min(max(0, offset), ns.length)
                    let before = ns.substring(to: clamped).trimmingCharacters(in: .newlines)
                    let after = ns.substring(from: clamped).trimmingCharacters(in: .newlines)

                    if !before.isEmpty && !after.isEmpty {
                        details.blocks[idx] = .text(id: tid, content: before)
                        var toInsert = newBlocks
                        toInsert.append(.text(id: UUID(), content: after))
                        details.blocks.insert(contentsOf: toInsert, at: idx + 1)
                        return
                    } else if before.isEmpty && !after.isEmpty {
                        // Cursor at the very start of text: insert block right above this text!
                        details.blocks.insert(contentsOf: newBlocks, at: idx)
                        return
                    }
                }

                let insertIndex = idx + 1
                details.blocks.insert(contentsOf: newBlocks, at: insertIndex)
                let afterIdx = insertIndex + newBlocks.count
                if afterIdx >= details.blocks.count || !details.blocks[afterIdx].isText {
                    details.blocks.insert(.text(id: UUID(), content: ""), at: afterIdx)
                }
            } else {
                let insertIndex = details.blocks.count
                details.blocks.insert(contentsOf: newBlocks, at: insertIndex)
                details.blocks.append(.text(id: UUID(), content: ""))
            }
        }
        flushSave()
    }

    func removeBlock(id: UUID) {
        edit { details in
            if let idx = details.blocks.firstIndex(where: { $0.id == id }) {
                if case .file(_, let filename) = details.blocks[idx] {
                    if let url = attachmentURL(filename), FileManager.default.fileExists(atPath: url.path) {
                        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    }
                    attachments.removeAll { $0 == filename }
                }
                details.blocks.remove(at: idx)
            }
            details.mergeAdjacentTextBlocks()
            if details.blocks.isEmpty {
                details.blocks = [.text(id: UUID(), content: "")]
            }
        }
        flushSave()
    }

    /// Handles Backspace at position 0 of a text block (removes empty block or merges with previous text block).
    @discardableResult
    func handleBackspaceAtStart(of blockID: UUID) -> UUID? {
        var focusTarget: UUID?
        edit { details in
            guard let idx = details.blocks.firstIndex(where: { $0.id == blockID }),
                  case .text(_, let content) = details.blocks[idx] else { return }
            guard details.blocks.count > 1 else { return }

            if content.isEmpty {
                details.blocks.remove(at: idx)
                if idx > 0, case .text(let prevID, _) = details.blocks[idx - 1] {
                    focusTarget = prevID
                } else if idx < details.blocks.count, case .text(let nextID, _) = details.blocks[idx] {
                    focusTarget = nextID
                }
                details.mergeAdjacentTextBlocks()
            } else if idx > 0, case .text(let prevID, let prevText) = details.blocks[idx - 1] {
                let joined = prevText.isEmpty ? content : (prevText + "\n" + content)
                details.blocks[idx - 1] = .text(id: prevID, content: joined)
                details.blocks.remove(at: idx)
                focusTarget = prevID
            }
        }
        flushSave()
        return focusTarget
    }

    /// Handles Forward Delete (Supr) at the very end of a text block (removes empty block or merges with next text block).
    @discardableResult
    func handleForwardDeleteAtEnd(of blockID: UUID) -> UUID? {
        var focusTarget: UUID?
        edit { details in
            guard let idx = details.blocks.firstIndex(where: { $0.id == blockID }),
                  case .text(let id, let content) = details.blocks[idx] else { return }
            guard details.blocks.count > 1 else { return }

            if content.isEmpty {
                details.blocks.remove(at: idx)
                if idx < details.blocks.count, case .text(let nextID, _) = details.blocks[idx] {
                    focusTarget = nextID
                } else if idx > 0, case .text(let prevID, _) = details.blocks[idx - 1] {
                    focusTarget = prevID
                }
                details.mergeAdjacentTextBlocks()
            } else if idx + 1 < details.blocks.count, case .text(_, let nextText) = details.blocks[idx + 1] {
                let joined = nextText.isEmpty ? content : (content + "\n" + nextText)
                details.blocks[idx] = .text(id: id, content: joined)
                details.blocks.remove(at: idx + 1)
                focusTarget = id
            }
        }
        flushSave()
        return focusTarget
    }

    func moveBlock(id: UUID, offset: Int) {
        edit { details in
            guard let idx = details.blocks.firstIndex(where: { $0.id == id }) else { return }
            let target = idx + offset
            guard details.blocks.indices.contains(target) else { return }
            let item = details.blocks.remove(at: idx)
            details.blocks.insert(item, at: target)
        }
    }

    /// Attachments not already embedded inline in `draft.blocks` (e.g. images sent only in chat).
    var unplacedAttachments: [String] {
        let inline = Set(draft.blocks.compactMap { block -> String? in
            if case .file(_, let name) = block { return name }
            return nil
        })
        return attachments.filter { !inline.contains($0) }
    }

    func removeAttachment(_ filename: String) {
        guard let url = attachmentURL(filename) else { return }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
            attachments.removeAll { $0 == filename }
            edit { details in
                details.blocks.removeAll {
                    if case .file(_, let name) = $0 { return name == filename }
                    return false
                }
            }
        } catch {
            message = error.localizedDescription
        }
    }

    // MARK: - Markdown Export

    func exportMarkdown(includeTranscript: Bool = true) -> String {
        NoteExporter.markdown(
            draft: draft,
            title: folder.map(title) ?? "Untitled meeting",
            date: folder.map(date) ?? .now,
            report: report,
            unplacedAttachments: unplacedAttachments,
            answers: answers,
            passages: passages,
            includeTranscript: includeTranscript,
            isImage: { isImageAttachment($0) }
        )
    }

    /// Clean shareable summary Markdown (keeps private notes out of shared summaries).
    func exportSummaryMarkdown() -> String {
        let heading = draft.title.isEmpty ? (folder.map(title) ?? "Untitled meeting") : draft.title
        var lines = ["# " + heading]
        if let report, !report.isEmpty {
            if !report.summary.isEmpty {
                lines.append("\n" + report.summary)
            }
            if !report.decisions.isEmpty {
                lines.append("\n## Decisions\n")
                for d in report.decisions {
                    let why = d.rationale.isEmpty ? "" : ": \(d.rationale)"
                    lines.append("- \(d.title)\(why)")
                }
            }
            if !report.actionItems.isEmpty {
                lines.append("\n## Action items\n")
                for a in report.actionItems {
                    let box = a.completed ? "[x]" : "[ ]"
                    let owner = a.owner.isEmpty ? "" : "@\(a.owner) "
                    let due = a.dueDate.isEmpty ? "" : " (due \(a.dueDate))"
                    lines.append("- \(box) \(owner)\(a.task)\(due)")
                }
            }
            if !report.openQuestions.isEmpty {
                lines.append("\n## Open questions\n")
                for q in report.openQuestions {
                    lines.append("- \(q.question)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    func exportActionItemsMarkdown() -> String {
        guard let items = report?.actionItems, !items.isEmpty else { return "" }
        return items.map { item in
            let box = item.completed ? "[x]" : "[ ]"
            let owner = item.owner.isEmpty ? "" : "@\(item.owner) "
            let due = item.dueDate.isEmpty ? "" : " (due \(item.dueDate))"
            return "- \(box) \(owner)\(item.task)\(due)"
        }.joined(separator: "\n")
    }

    func exportFollowUpEmailText() -> String {
        guard let email = report?.followUpEmail, !email.isEmpty else { return "" }
        return "Subject: \(email.subject)\n\n\(email.body)"
    }

    func copyTextForCurrentView() -> String {
        switch viewMode {
        case .summary:
            if let report, !report.isEmpty { return exportSummaryMarkdown() }
            return exportMarkdown(includeTranscript: false)
        case .emailFollowUp:
            let emailText = exportFollowUpEmailText()
            return emailText.isEmpty ? exportSummaryMarkdown() : emailText
        case .actionItems:
            let tasks = exportActionItemsMarkdown()
            return tasks.isEmpty ? exportMarkdown(includeTranscript: false) : tasks
        case .notes, .transcript:
            return exportMarkdown(includeTranscript: false)
        }
    }

    func saveMarkdownExport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        let base = (draft.title.isEmpty ? "Meeting-note" : draft.title).replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = base + ".md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try exportMarkdown().write(to: url, atomically: true, encoding: .utf8)
            message = "Exported to " + url.lastPathComponent
        } catch {
            message = error.localizedDescription
        }
    }
}
