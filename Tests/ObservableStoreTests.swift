import AppKit
import Foundation
import Observation
import Synchronization

private final class InvalidationCounter: Sendable {
    private let countStorage = Mutex(0)

    func increment() {
        countStorage.withLock { $0 += 1 }
    }

    var count: Int {
        countStorage.withLock { $0 }
    }
}

enum ObservableStoreTests {
    static func run() async -> SuiteSummary {
        await runSuite("ObservableStoreTests") { suite in
            suite.test("NoteStore creates notes, edits blocks, manages projects, switches notes, and persists Meeting.json atomically") {
                let tempRoot = FileManager.default.temporaryDirectory
                    .appendingPathComponent("MarginObservableStoreTests-\(UUID().uuidString)", isDirectory: true)
                let libraryURL = tempRoot.appendingPathComponent("Meetings", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: tempRoot) }

                try await MainActor.run {
                    let store = NoteStore(library: libraryURL, startMonitoring: false)
                    expect(store.folders.isEmpty, "Fresh library should start with zero meeting folders")
                    expectEqual(store.folder, nil)
                    expectEqual(store.recording.phase, .idle)
                    expect(!store.recording.isRecording)
                    expect(!store.recording.isBusyTransitioning)

                    // 1. Create first note, edit blocks (text, table, code, file attachment), and save atomically
                    store.edit { details in
                        details.title = "Q4 Architecture Sync"
                        if let firstID = details.blocks.first?.id {
                            details.blocks[0] = .text(id: firstID, content: "Initial latency goals\nFollow-up notes")
                        }
                    }
                    let firstBlockID = store.draft.blocks.first?.id
                    store.insertTable(after: firstBlockID, cursorOffset: "Initial latency goals".count)
                    expect(store.draft.blocks.contains { if case .table = $0 { return true }; return false })

                    store.insertCode(after: store.draft.blocks.last?.id)
                    if let codeIdx = store.draft.blocks.firstIndex(where: { if case .code = $0 { return true }; return false }),
                       case .code(var snippet) = store.draft.blocks[codeIdx] {
                        snippet.language = "swift"
                        snippet.code = "let sampleRate = 48_000"
                        store.edit { $0.blocks[codeIdx] = .code(snippet) }
                    }

                    // Attach a sample file and verify deduplicated copy into <meetingFolder>/Attachments/
                    let sampleSourceFile = tempRoot.appendingPathComponent("spec.txt")
                    try Data("audio spec".utf8).write(to: sampleSourceFile, options: .atomic)
                    store.addAttachments([sampleSourceFile], at: store.draft.blocks.count)
                    store.addAttachments([sampleSourceFile], at: store.draft.blocks.count)
                    expectEqual(store.attachments, ["spec-2.txt", "spec.txt"])

                    let note1URL = try store.save()
                    expectEqual(store.folder, note1URL)
                    expectEqual(store.folders.count, 1)
                    expect(FileManager.default.fileExists(atPath: note1URL.appending(path: "Meeting.json").path))

                    // 2. Project creation, duplicate-name guard, rename, and meeting assignment
                    store.createProject("Core Audio", assign: true)
                    expectEqual(store.projects.count, 1)
                    let coreAudioProject = try unwrapProject(store.projects.first)
                    expectEqual(store.draft.project, coreAudioProject.id)
                    expectEqual(store.filter, coreAudioProject.id)
                    store.flushSave()
                    expectEqual(store.meetingCount(in: coreAudioProject.id), 1)

                    store.createProject("UI Polish", assign: false)
                    expectEqual(store.projects.count, 2)
                    let uiProject = try unwrapProject(store.projects.last)

                    // Duplicate project rename must be rejected without corrupting Projects.json
                    store.renameProject(uiProject, to: "core audio")
                    expect(store.message.contains("already exists"))
                    expectEqual(store.projects.last?.name, "UI Polish")

                    store.renameProject(uiProject, to: "SwiftUI Observation")
                    expectEqual(store.projects.first(where: { $0.id == uiProject.id })?.name, "SwiftUI Observation")

                    // 3. Create a second note under the second project, then switch back and forth
                    store.filter = uiProject.id
                    store.select(nil)
                    expectEqual(store.folder, nil)
                    expectEqual(store.draft.project, uiProject.id)

                    let insertedID = store.insertTextBlock(at: 0)
                    store.edit { details in
                        details.title = "Meter Isolation Review"
                        if let idx = details.blocks.firstIndex(where: { $0.id == insertedID }) {
                            details.blocks[idx] = .text(id: insertedID, content: "Zero 16 Hz window invalidations.")
                        }
                    }
                    // Switching back to note 1 before the 300ms debounce fires must flush note 2 synchronously!
                    store.filter = nil
                    store.select(note1URL)

                    expectEqual(store.folders.count, 2)
                    expectEqual(store.folder, note1URL)
                    expectEqual(store.draft.title, "Q4 Architecture Sync")
                    expect(store.draft.writing.contains("Initial latency goals"))
                    expect(store.draft.writing.contains("Follow-up notes"))

                    let note2URL = try unwrapURL(store.folders.first(where: { $0 != note1URL }))
                    store.select(note2URL)
                    expectEqual(store.draft.title, "Meter Isolation Review")
                    expect(store.draft.writing.contains("Zero 16 Hz window invalidations."))

                    // Verify search filtering across title and writing
                    store.search = "latency"
                    expectEqual(store.visibleFolders, [note1URL])
                    store.search = "invalidations"
                    expectEqual(store.visibleFolders, [note2URL])
                    store.search = ""
                    expectEqual(store.visibleFolders.count, 2)

                    // 4. Deleting a project keeps all notes intact and unassigns them cleanly
                    store.deleteProject(coreAudioProject)
                    expectEqual(store.projects.count, 1)
                    expectEqual(store.details[note1URL]?.project, nil)
                    expectEqual(store.folders.count, 2)

                    // 5. Reload a fresh NoteStore against the same library to prove atomic disk persistence
                    let reloaded = NoteStore(library: libraryURL, startMonitoring: false)
                    expectEqual(reloaded.projects.map(\.name), ["SwiftUI Observation"])
                    expectEqual(reloaded.folders.count, 2)
                    expectEqual(reloaded.details[note1URL]?.title, "Q4 Architecture Sync")
                    expectEqual(reloaded.details[note1URL]?.project, nil)
                    expectEqual(reloaded.details[note2URL]?.title, "Meter Isolation Review")
                    expectEqual(reloaded.details[note2URL]?.project, uiProject.id)
                }
            }

            suite.test("NoteExporter generates structured Markdown for notes, briefs, Q&A, and transcripts") {
                await MainActor.run {
                    let table = NoteTable(
                        title: "Render Counts",
                        headers: ["View", "Before", "After"],
                        rows: [["NotebookWindow", "16/sec", "0/sec"]]
                    )
                    let code = NoteCode(language: "swift", code: "@Observable final class AudioMeterModel {}")
                    var draft = MeetingDetails(
                        title: "Step 12 Architecture Sign-off",
                        blocks: [
                            .text(id: UUID(), content: "## Key Notes\n- [x] Isolated `AudioMeterModel`\n- [ ] Ship Step 13"),
                            .table(table),
                            .code(code),
                            .file(id: UUID(), filename: "architecture.pdf")
                        ]
                    )
                    draft.syncDerived()

                    let passages = [
                        Passage(source: "Microphone", seconds: 12, endSeconds: 16, text: "Let's isolate the 16 Hz audio meters into a leaf model."),
                        Passage(source: "Call", seconds: 19, endSeconds: 24, text: "Agreed, that keeps NoteEditorView at zero re-renders.")
                    ]
                    let report = MeetingReport(
                        suggestedTitle: "Step 12 Sign-off",
                        summary: "Split NotebookViewModel into focused Observable models.",
                        decisions: [
                            MeetingDecision(
                                title: "Use Observation framework",
                                status: .accepted,
                                rationale: "Eliminates full-tree objectWillChange broadcasts",
                                quote: "isolate the 16 Hz audio meters",
                                passage: 0
                            )
                        ],
                        actionItems: [
                            ActionItem(task: "Add ObservableStoreTests", owner: "Alex", dueDate: "Friday", completed: true, passage: 1),
                            ActionItem(task: "Land Step 13 quit hook", owner: "Sam", dueDate: "Monday", completed: false)
                        ],
                        openQuestions: [
                            OpenQuestion(question: "Any remaining ObservableObject views?", context: "Audited Sources/Views", passage: 1)
                        ],
                        references: ["Observation", "CoreGraphics"],
                        template: .engineering
                    )
                    let answers = [
                        ChatTurn(question: "What was decided?", text: "Adopt `@Observable` with leaf meter isolation.", citations: [0]),
                        ChatTurn(question: "Pending turn", text: "Partial...", pendingStatus: "Thinking…"),
                        ChatTurn(question: "Errored turn", text: "Ollama offline", isError: true)
                    ]

                    let fixedDate = Date(timeIntervalSince1970: 1_730_000_000)
                    let md = NoteExporter.markdown(
                        draft: draft,
                        title: "Fallback Title",
                        date: fixedDate,
                        report: report,
                        unplacedAttachments: ["whiteboard.png", "metrics.csv"],
                        answers: answers,
                        passages: passages
                    )

                    expect(md.hasPrefix("# Step 12 Architecture Sign-off"))
                    expect(md.contains("## Your notes"))
                    expect(md.contains("| View | Before | After |"))
                    expect(md.contains("```swift\n@Observable final class AudioMeterModel {}\n```"))
                    expect(md.contains("## Meeting brief (Engineering)"))
                    expect(md.contains("- **[Accepted]** Use Observation framework: Eliminates full-tree objectWillChange broadcasts (`Microphone · 0:12`)"))
                    expect(md.contains("- [x] Add ObservableStoreTests _(Alex · due Friday)_ (`Call · 0:19`)"))
                    expect(md.contains("![whiteboard.png](Attachments/whiteboard.png)"))
                    expect(md.contains("- [metrics.csv](Attachments/metrics.csv)"))
                    expect(md.contains("### What was decided?"))
                    expect(!md.contains("Pending turn"), "In-flight chat turns must not be exported")
                    expect(!md.contains("Errored turn"), "Failed chat turns must not be exported")
                    expect(md.contains("**Microphone · 0:12**"))

                    let mdWithoutTranscript = NoteExporter.markdown(
                        draft: draft,
                        title: "Fallback Title",
                        date: fixedDate,
                        report: report,
                        unplacedAttachments: ["whiteboard.png", "metrics.csv"],
                        answers: answers,
                        passages: passages,
                        includeTranscript: false
                    )
                    expect(mdWithoutTranscript.contains("## Your notes"))
                    expect(mdWithoutTranscript.contains("## Meeting brief (Engineering)"))
                    expect(!mdWithoutTranscript.contains("## Transcript"), "Copy as Markdown must omit the transcript section")
                    expect(!mdWithoutTranscript.contains("**Microphone · 0:12**"), "Copy as Markdown must omit raw transcript passages")
                    expect(!mdWithoutTranscript.contains("(`Microphone · 0:12`)"), "Copy as Markdown must omit inline passage timestamp citations")
                    expect(!mdWithoutTranscript.contains("(`Call · 0:19`)"), "Copy as Markdown must omit inline action-item timestamp citations")
                }
            }

            suite.test("AudioMeterModel 1,000x live updates isolate observation strictly from NoteStore and RecordingSession") {
                let tempRoot = FileManager.default.temporaryDirectory
                    .appendingPathComponent("MarginObservationIsolation-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: tempRoot) }

                await MainActor.run {
                    let store = NoteStore(
                        library: tempRoot.appendingPathComponent("Meetings", isDirectory: true),
                        startMonitoring: false
                    )
                    let session = store.recording
                    let meters = session.meters

                    let storeInvalidations = InvalidationCounter()
                    let sessionInvalidations = InvalidationCounter()
                    let meterInvalidations = InvalidationCounter()

                    withObservationTracking {
                        _ = store.draft.title
                        _ = store.draft.blocks.count
                        _ = store.folders.count
                        _ = store.passages.count
                        _ = store.message
                        _ = store.processingAI
                    } onChange: {
                        storeInvalidations.increment()
                    }

                    withObservationTracking {
                        _ = session.phase
                        _ = session.tapHealth
                        _ = session.micHealth
                        _ = session.capturesCallTrack
                        _ = session.activeMicName
                        _ = session.liveStatus
                    } onChange: {
                        sessionInvalidations.increment()
                    }

                    for tick in 1...1_000 {
                        withObservationTracking {
                            _ = meters.micLevel
                            _ = meters.callLevel
                            _ = meters.lastMicBuffer
                        } onChange: {
                            meterInvalidations.increment()
                        }

                        meters.micLevel = Float(tick % 100) / 100.0
                        meters.callLevel = Float((tick * 7) % 100) / 100.0
                        meters.micReceiving = (tick % 2 == 0)
                        meters.callReceiving = (tick % 3 == 0)
                        meters.lastMicBuffer = Date(timeIntervalSince1970: Double(tick))
                    }

                    expectEqual(meterInvalidations.count, 1_000, "Leaf AudioMeterModel observer should receive all 1,000 meter ticks")
                    expectEqual(storeInvalidations.count, 0, "NoteStore properties must fire 0 invalidations across 1,000 meter ticks")
                    expectEqual(sessionInvalidations.count, 0, "RecordingSession structural state must fire 0 invalidations across 1,000 meter ticks")

                    // Confirm the NoteStore observation registration was genuinely armed the whole time
                    store.edit { $0.title = "Confirm Store Observer Active" }
                    store.saveTask?.cancel()
                    store.saveTask = nil
                    expectEqual(storeInvalidations.count, 1, "Mutating NoteStore.draft must trigger its armed observer")
                }
            }

            suite.test("View modes, action items, follow-up email, custom templates, and waveform extraction work end-to-end") {
                let tempRoot = FileManager.default.temporaryDirectory
                    .appendingPathComponent("MarginViewModeAndPlaybackTests-\(UUID().uuidString)", isDirectory: true)
                let libraryURL = tempRoot.appendingPathComponent("Meetings", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: tempRoot) }

                try await MainActor.run {
                    let store = NoteStore(library: libraryURL, startMonitoring: false)
                    expectEqual(store.viewMode, .notes, "New note without brief should open in Notes view")

                    // Custom templates persist cleanly across store reloads
                    store.createCustomTemplate(
                        name: "Customer Call",
                        icon: "briefcase",
                        guidance: "Highlight customer pain points and follow-ups."
                    )
                    expectEqual(store.customTemplates.count, 1)
                    expectEqual(store.activeTemplateName, "Customer Call")

                    // Create a note with private notes + report + action item + follow-up email
                    store.edit { details in
                        details.title = "Product Sync"
                        if let firstID = details.blocks.first?.id {
                            details.blocks[0] = .text(id: firstID, content: "Private thought: do not share this.")
                        }
                    }
                    let noteFolder = try store.save()

                    store.addActionItem(task: "Share updated designs", owner: "Jamie Chen", dueDate: "Thursday")
                    expectEqual(store.report?.actionItems.count, 1)
                    if let firstActionID = store.report?.actionItems.first?.id {
                        store.toggleActionItem(id: firstActionID)
                        expectEqual(store.report?.actionItems.first?.completed, true)
                    }

                    store.updateFollowUpEmail(subject: "Product Sync Follow-up", body: "Thanks everyone for joining!")
                    store.flushReportSave()

                    // Verify shared summary copy excludes private notes
                    store.viewMode = .summary
                    let sharedSummary = store.copyTextForCurrentView()
                    expect(sharedSummary.contains("@Jamie Chen Share updated designs"))
                    expect(!sharedSummary.contains("Private thought: do not share this."), "Summary copy must keep private notes out")

                    store.viewMode = .emailFollowUp
                    let emailCopy = store.copyTextForCurrentView()
                    expect(emailCopy.contains("Subject: Product Sync Follow-up"))
                    expect(emailCopy.contains("Thanks everyone for joining!"))

                    // Write a short real CAF track and verify waveform extraction + playback rate cycling
                    let micURL = noteFolder.appendingPathComponent("Microphone.caf")
                    let writer = AudioTrackWriter(trackName: "Microphone", url: micURL, liveFeed: nil)
                    try writer.open(recordingStartUptime: 10.0)
                    let frames = 24_000 // 0.5s @ 48 kHz
                    let wave: [Float] = (0..<frames).map { i in
                        0.4 * Float(sin(2.0 * Double.pi * 440.0 * Double(i) / 48_000.0))
                    }
                    _ = try wave.withUnsafeBufferPointer { buf in
                        try writer.appendMono(buf.baseAddress!, frameCount: frames, sampleRate: 48_000, uptime: 10.5)
                    }
                    try writer.finish()

                    let extracted = AudioPlayerController.extractWaveform(from: [micURL], barCount: 56)
                    expectClose(extracted.duration, 0.5, accuracy: 0.05)
                    expectEqual(extracted.bars.count, 56)
                    expect(extracted.bars.allSatisfy { $0 >= 0.12 && $0 <= 1.0 })

                    expectEqual(AudioPlayerController.formatTime(26), "0:26")
                    expectEqual(AudioPlayerController.formatTime(3665), "1:01:05")

                    let player = store.audioPlayer
                    expectEqual(player.playbackRateLabel, "1x")
                    player.cyclePlaybackRate()
                    expectEqual(player.playbackRateLabel, "1.25x")
                    player.cyclePlaybackRate()
                    expectEqual(player.playbackRateLabel, "1.5x")
                    player.cyclePlaybackRate()
                    expectEqual(player.playbackRateLabel, "2x")
                    player.cyclePlaybackRate()
                    expectEqual(player.playbackRateLabel, "0.75x")
                    player.cyclePlaybackRate()
                    expectEqual(player.playbackRateLabel, "1x")

                    // Reload fresh NoteStore and verify report defaults to Summary view + custom templates restored
                    let reloaded = NoteStore(library: libraryURL, startMonitoring: false)
                    expectEqual(reloaded.customTemplates.map(\.name), ["Customer Call"])
                    expectEqual(reloaded.viewMode, .summary, "Meeting with existing report should open directly in Summary view")
                    expectEqual(reloaded.report?.followUpEmail?.subject, "Product Sync Follow-up")
                    expectEqual(reloaded.report?.actionItems.first?.owner, "Jamie Chen")

                    // Verify UsageMetricsService aggregates meetings, audio minutes, and approx tokens accurately
                    let usage = UsageMetricsService.collect(inputs: [
                        UsageMetricsService.MeetingInput(
                            folder: noteFolder,
                            title: "Product Sync",
                            date: .now,
                            projectID: nil,
                            projectName: "Unfiled",
                            notesCharCount: 40
                        )
                    ])
                    expectEqual(usage.totalMeetings, 1)
                    expectClose(usage.totalMinutes, 0.5 / 60.0, accuracy: 0.005)
                    expect(usage.totalTokens > 0, "UsageMetricsService should compute positive approx token count")
                    let buckets = usage.dailyBuckets(endingOn: .now, dayCount: 14)
                    expectEqual(buckets.count, 14)
                    expectEqual(buckets.last?.meetings, 1)
                }
            }

            suite.test("Project and global vocabulary persist across reloads and compose active Whisper/Ollama context") {
                let tempRoot = FileManager.default.temporaryDirectory
                    .appendingPathComponent("MarginVocabularyStoreTests-\(UUID().uuidString)", isDirectory: true)
                let libraryURL = tempRoot.appendingPathComponent("Meetings", isDirectory: true)
                let previousGlobal = UserDefaults.standard.string(forKey: VocabularyPromptBuilder.globalStorageKey)
                defer {
                    if let previousGlobal {
                        UserDefaults.standard.set(previousGlobal, forKey: VocabularyPromptBuilder.globalStorageKey)
                    } else {
                        UserDefaults.standard.removeObject(forKey: VocabularyPromptBuilder.globalStorageKey)
                    }
                    try? FileManager.default.removeItem(at: tempRoot)
                }

                UserDefaults.standard.set("Anass, Margin, coreaudio", forKey: VocabularyPromptBuilder.globalStorageKey)

                try await MainActor.run {
                    let store = NoteStore(library: libraryURL, startMonitoring: false)
                    store.createProject(
                        "Core Audio",
                        assign: true,
                        projectDescription: "System tap and live transcription reliability.",
                        colorID: "crimson",
                        icon: "waveform",
                        vocabulary: ["CoreAudio", "TSan", "tsan"]
                    )
                    let project = try unwrapProject(store.projects.first)
                    expectEqual(project.projectDescription, "System tap and live transcription reliability.")
                    expectEqual(project.vocabulary, ["CoreAudio", "TSan"])
                    expectEqual(
                        store.activeProjectContext,
                        "Project context (Core Audio): System tap and live transcription reliability."
                    )

                    store.edit { details in
                        details.title = "HAL Tap Review"
                        if let firstID = details.blocks.first?.id {
                            details.blocks[0] = .text(id: firstID, content: "Inspect `LiveWhisper` and `CATapDescription`.")
                        }
                    }
                    _ = try store.save()

                    expectEqual(
                        store.activeVocabulary,
                        ["CoreAudio", "TSan", "Anass", "Margin", "LiveWhisper", "CATapDescription"]
                    )
                    expectEqual(
                        store.activeWhisperPrompt,
                        "CoreAudio, TSan, Anass, Margin, LiveWhisper, CATapDescription, HAL Tap Review"
                    )

                    store.updateProject(
                        project,
                        name: "Core Audio",
                        colorID: project.colorID,
                        icon: project.icon,
                        vocabulary: ["CoreAudio", "whisper.cpp"]
                    )

                    let reloaded = NoteStore(library: libraryURL, startMonitoring: false)
                    let persisted = try unwrapProject(reloaded.projects.first)
                    expectEqual(persisted.vocabulary, ["CoreAudio", "whisper.cpp"])
                    expectEqual(
                        reloaded.activeVocabulary,
                        ["CoreAudio", "whisper.cpp", "Anass", "Margin", "LiveWhisper", "CATapDescription"]
                    )
                }
            }
        }
    }

    private static func unwrapProject(_ project: Project?) throws -> Project {
        guard let project else {
            throw StorageError.loadFailed(file: "Projects.json", reason: "Expected project to exist")
        }
        return project
    }

    private static func unwrapURL(_ url: URL?) throws -> URL {
        guard let url else {
            throw StorageError.loadFailed(file: "Meeting.json", reason: "Expected meeting folder URL to exist")
        }
        return url
    }
}
