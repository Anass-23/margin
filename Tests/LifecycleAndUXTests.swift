@preconcurrency import AVFoundation
import Combine
import Darwin
import Foundation

enum LifecycleAndUXTests {
    static func run() async -> SuiteSummary {
        await runSuite("LifecycleAndUXTests") { suite in
            suite.test("NoteStore launch crash-recovery repairs interrupted Microphone.caf, clears SessionJournal.json, and sets recoveredRecordingBanner") {
                let tempRoot = FileManager.default.temporaryDirectory
                    .appendingPathComponent("MarginLifecycleRecovery-\(UUID().uuidString)", isDirectory: true)
                let libraryURL = tempRoot.appendingPathComponent("Meetings", isDirectory: true)
                let crashedFolder = libraryURL.appendingPathComponent("2026-12-10T10-00-00Z-CRASH1", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: tempRoot) }

                try FileManager.default.createDirectory(at: crashedFolder, withIntermediateDirectories: true)

                // 1. Write Meeting.json + active SessionJournal.json + unfinalized Microphone.caf (-1 chunk size + 3 partial bytes)
                let initialDetails = MeetingDetails(title: "Interrupted Architecture Review")
                try JSONEncoder().encode(initialDetails).write(
                    to: crashedFolder.appendingPathComponent("Meeting.json"),
                    options: .atomic
                )
                try RecordingJournal(state: "recording", startedAt: Date()).write(to: crashedFolder)

                let micURL = crashedFolder.appendingPathComponent("Microphone.caf")
                let sampleCount = 24_000 // 0.5s @ 48 kHz
                do {
                    let writer = AudioTrackWriter(trackName: "Microphone", url: micURL, liveFeed: nil)
                    try writer.open(recordingStartUptime: 100.0)
                    let sine: [Float] = (0..<sampleCount).map { idx in
                        0.45 * Float(sin(2.0 * Double.pi * 440.0 * Double(idx) / 48_000.0))
                    }
                    _ = try sine.withUnsafeBufferPointer { buf in
                        try writer.appendMono(buf.baseAddress!, frameCount: sampleCount, sampleRate: 48_000, uptime: 100.5)
                    }
                    writer.syncToDisk()
                    // Intentionally drop `writer` without calling `finish()` to simulate SIGKILL mid-recording
                }

                // Append 3 trailing partial-sample bytes to simulate an interrupted write
                let partialHandle = try FileHandle(forUpdating: micURL)
                try partialHandle.seekToEnd()
                try partialHandle.write(contentsOf: Data([0xDE, 0xAD, 0xBE]))
                try partialHandle.close()

                expect(FileManager.default.fileExists(atPath: RecordingJournal.url(in: crashedFolder).path))
                expectEqual(try readCAFDataChunkSize(at: micURL), -1, "Unfinalized CAF must start with -1 streaming sentinel at byte offset 56")

                // 2. Initialize NoteStore on the library and verify automatic CAF repair + banner + audio availability
                try await MainActor.run {
                    let store = NoteStore(library: libraryURL, startMonitoring: false)
                    let canonicalCrashed = crashedFolder.resolvingSymlinksInPath().standardizedFileURL

                    expect(!FileManager.default.fileExists(atPath: RecordingJournal.url(in: crashedFolder).path), "SessionJournal.json should be removed after recovery")
                    expectEqual(store.folder, canonicalCrashed, "NoteStore should select the recovered meeting folder")
                    expectEqual(store.draft.title, "Interrupted Architecture Review")
                    expect(store.hasAudio, "Recovered meeting folder must expose store.hasAudio == true")
                    expect(store.recoveredRecordingBanner != nil, "NoteStore should populate recoveredRecordingBanner when audio is recovered")
                    expect(store.recoveredRecordingBanner?.contains("Transcribe") == true)

                    let expectedChunkSize = Int64(4 + sampleCount * MemoryLayout<Float>.size)
                    expectEqual(try readCAFDataChunkSize(at: micURL), expectedChunkSize, "Repaired CAF header offset 56 must equal 4 + aligned PCM bytes")

                    let audioFile = try AVAudioFile(forReading: micURL)
                    expectClose(audioFile.processingFormat.sampleRate, 48_000.0, accuracy: 0.1)
                    expectEqual(Int(audioFile.length), sampleCount, "Repaired CAF must preserve all 24,000 valid samples and truncate trailing partial bytes")

                    store.dismissRecoveredBanner()
                    expectEqual(store.recoveredRecordingBanner, nil)
                }
            }

            suite.test("MarginFlushPendingEdits notification + stopAndFinalizeForTermination synchronously flushes debounced edits to Meeting.json") {
                let tempRoot = FileManager.default.temporaryDirectory
                    .appendingPathComponent("MarginLifecycleFlush-\(UUID().uuidString)", isDirectory: true)
                let libraryURL = tempRoot.appendingPathComponent("Meetings", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: tempRoot) }

                try await verifyTerminationFlush(in: libraryURL)
            }
        }
    }

    @MainActor
    private static func verifyTerminationFlush(in libraryURL: URL) async throws {
        let store = NoteStore(library: libraryURL, startMonitoring: false)

        let textBlockID = try unwrapUUID(store.draft.blocks.first?.id)
        store.insertCode(after: textBlockID)
        let codeBlockID = try unwrapUUID(store.draft.blocks.first(where: {
            if case .code = $0 { return true }
            return false
        })?.id)

        // Simulate uncommitted 220ms localText & localCode buffers inside TextBlockView & CodeBlockCard
        // listening via NotificationCenter.default.publisher(for: .marginFlushPendingEdits)
        var flushNotificationCount = 0
        let cancellable = NotificationCenter.default
            .publisher(for: Notification.Name("MarginFlushPendingEdits"))
            .sink { _ in
                flushNotificationCount += 1
                store.edit { details in
                    if let tIdx = details.blocks.firstIndex(where: { $0.id == textBlockID }) {
                        details.blocks[tIdx] = .text(id: textBlockID, content: "Buffered 220ms text flushed right on ⌘Q")
                    }
                    if let cIdx = details.blocks.firstIndex(where: { $0.id == codeBlockID }) {
                        details.blocks[cIdx] = .code(NoteCode(id: codeBlockID, language: "swift", code: "let savedOnQuit = true"))
                    }
                }
            }
        defer { cancellable.cancel() }

        // Arm a 300ms debounced NoteStore edit that has not yet written to disk
        store.edit { details in
            details.title = "Last-Millisecond Quit Note"
        }
        expect(store.saveTask != nil, "300ms debounce saveTask should still be pending before termination flush")

        // Immediately run termination sequence without sleeping for debounce timers
        await store.stopAndFinalizeForTermination()

        expectEqual(flushNotificationCount, 1, "stopAndFinalizeForTermination must post MarginFlushPendingEdits synchronously")
        expect(store.saveTask == nil, "Pending saveTask must be flushed and cleared")
        expectEqual(store.recording.phase, .idle)

        // Verify headless accessibility announcement guard does not trap when NSApp is nil/inactive
        store.recording.postAccessibilityAnnouncement("Recording stopped")

        let savedFolder = try unwrapURL(store.folder)
        let meetingJSONURL = savedFolder.appendingPathComponent("Meeting.json")
        expect(FileManager.default.fileExists(atPath: meetingJSONURL.path), "Meeting.json must exist on disk immediately after termination flush")

        let persisted = try JSONDecoder().decode(MeetingDetails.self, from: Data(contentsOf: meetingJSONURL))
        expectEqual(persisted.title, "Last-Millisecond Quit Note")
        expect(persisted.writing.contains("Buffered 220ms text flushed right on ⌘Q"))

        let persistedCode = persisted.blocks.compactMap { block -> NoteCode? in
            if case .code(let c) = block { return c }
            return nil
        }.first
        expectEqual(persistedCode?.language, "swift")
        expectEqual(persistedCode?.code, "let savedOnQuit = true")
    }

    private static func readCAFDataChunkSize(at url: URL) throws -> Int64 {
        let data = try Data(contentsOf: url)
        guard data.count >= 64 else {
            throw StorageError.loadFailed(file: url.lastPathComponent, reason: "CAF header shorter than 64 bytes")
        }
        var bigEndianValue: Int64 = 0
        _ = withUnsafeMutableBytes(of: &bigEndianValue) { dst in
            data.copyBytes(to: dst, from: 56..<64)
        }
        return Int64(bigEndian: bigEndianValue)
    }

    private static func unwrapURL(_ url: URL?) throws -> URL {
        guard let url else {
            throw StorageError.loadFailed(file: "Meeting.json", reason: "Expected folder URL to be non-nil")
        }
        return url
    }

    private static func unwrapUUID(_ id: UUID?) throws -> UUID {
        guard let id else {
            throw StorageError.loadFailed(file: "Meeting.json", reason: "Expected block UUID to be non-nil")
        }
        return id
    }
}
