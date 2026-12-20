import Foundation

enum CoreModelTests {
    static func run() async -> SuiteSummary {
        await runSuite("CoreModelTests") { suite in
            suite.test("MeetingDetails migrates legacy writing and tables JSON into blocks") {
                let tableID = UUID()
                let projectID = UUID()
                let legacyJSON = """
                {
                  "title": "Architecture Review",
                  "project": "\(projectID.uuidString)",
                  "writing": "Key decisions from the morning sync.",
                  "tables": [
                    {
                      "id": "\(tableID.uuidString)",
                      "title": "Milestones",
                      "headers": ["Owner", "Target"],
                      "rows": [["Alex", "Friday"]]
                    }
                  ]
                }
                """

                let decoded = try JSONDecoder().decode(MeetingDetails.self, from: Data(legacyJSON.utf8))
                expectEqual(decoded.title, "Architecture Review")
                expectEqual(decoded.project, projectID)
                expectEqual(decoded.blocks.count, 3)

                if decoded.blocks.count == 3 {
                    if case .text(_, let leadingText) = decoded.blocks[0] {
                        expectEqual(leadingText, "Key decisions from the morning sync.")
                    } else {
                        expect(false, "Expected block 0 to be migrated .text")
                    }

                    if case .table(let migratedTable) = decoded.blocks[1] {
                        expectEqual(migratedTable.id, tableID)
                        expectEqual(migratedTable.title, "Milestones")
                        expectEqual(migratedTable.headers, ["Owner", "Target"])
                        expectEqual(migratedTable.rows, [["Alex", "Friday"]])
                    } else {
                        expect(false, "Expected block 1 to be migrated .table")
                    }

                    if case .text(_, let trailingText) = decoded.blocks[2] {
                        expectEqual(trailingText, "")
                    } else {
                        expect(false, "Expected trailing empty .text block after migrated table")
                    }
                }
            }

            suite.test("MeetingDetails mergeAdjacentTextBlocks and syncDerived avoid duplicate tables on encode") {
                let firstID = UUID()
                let secondID = UUID()
                let tableID = UUID()
                let codeID = UUID()
                let fileID = UUID()
                let thirdID = UUID()
                let fourthID = UUID()

                let table = NoteTable(
                    id: tableID,
                    title: "Latency Budget",
                    headers: ["Stage", "Budget"],
                    rows: [["IOProc", "0 syscalls"]]
                )
                let code = NoteCode(id: codeID, language: "swift", code: "let sampleRate = 48_000")

                var details = MeetingDetails(
                    title: "Audio Pipeline",
                    writing: "stale",
                    tables: [table],
                    blocks: [
                        .text(id: firstID, content: "First paragraph"),
                        .text(id: secondID, content: "Second line"),
                        .table(table),
                        .code(code),
                        .file(id: fileID, filename: "diagram.png"),
                        .text(id: thirdID, content: ""),
                        .text(id: fourthID, content: "Closing summary")
                    ]
                )

                details.mergeAdjacentTextBlocks()
                expectEqual(details.blocks.count, 5)
                if case .text(let keptID, let mergedLeading) = details.blocks[0] {
                    expectEqual(keptID, firstID)
                    expectEqual(mergedLeading, "First paragraph\nSecond line")
                } else {
                    expect(false, "Expected leading text blocks to merge preserving first UUID")
                }
                if case .text(let keptTrailingID, let mergedTrailing) = details.blocks[4] {
                    expectEqual(keptTrailingID, thirdID)
                    expectEqual(mergedTrailing, "Closing summary")
                } else {
                    expect(false, "Expected trailing text blocks to merge cleanly when one is empty")
                }

                details.syncDerived()
                expect(details.tables.isEmpty, "syncDerived() must clear legacy tables array")
                expectEqual(details.writing, "First paragraph\nSecond line\n\nClosing summary")

                let encoded = try JSONEncoder().encode(details)
                let rawObject = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
                let rawTables = rawObject?["tables"] as? [[String: Any]]
                expectEqual(rawTables?.count, 0, "Encoded Meeting.json should not duplicate table blocks in legacy tables array")

                let roundTripped = try JSONDecoder().decode(MeetingDetails.self, from: encoded)
                expectEqual(roundTripped.title, "Audio Pipeline")
                expectEqual(roundTripped.writing, "First paragraph\nSecond line\n\nClosing summary")
                expect(roundTripped.tables.isEmpty)
                expectEqual(roundTripped.blocks.count, 5)

                if roundTripped.blocks.count == 5 {
                    if case .table(let rtTable) = roundTripped.blocks[1] {
                        expectEqual(rtTable.id, tableID)
                        expectEqual(rtTable.title, "Latency Budget")
                        expectEqual(rtTable.rows, [["IOProc", "0 syscalls"]])
                    } else {
                        expect(false, "Expected .table block to round-trip losslessly")
                    }
                    if case .code(let rtCode) = roundTripped.blocks[2] {
                        expectEqual(rtCode.id, codeID)
                        expectEqual(rtCode.language, "swift")
                        expectEqual(rtCode.code, "let sampleRate = 48_000")
                    } else {
                        expect(false, "Expected .code block to round-trip losslessly")
                    }
                    if case .file(let rtFileID, let filename) = roundTripped.blocks[3] {
                        expectEqual(rtFileID, fileID)
                        expectEqual(filename, "diagram.png")
                    } else {
                        expect(false, "Expected .file block to round-trip losslessly")
                    }
                }

                var emptyBlocksDetails = MeetingDetails(blocks: [])
                emptyBlocksDetails.blocks.removeAll()
                emptyBlocksDetails.syncDerived()
                expectEqual(emptyBlocksDetails.blocks.count, 1)
                expect(emptyBlocksDetails.blocks[0].isText)
            }

            suite.test("NoteTable.markdown escapes pipes and newlines and pads missing cells") {
                let table = NoteTable(
                    title: "Edge | Cases",
                    headers: ["Expr | A", "   ", "Notes"],
                    rows: [
                        ["a | b", "line 1\nline 2", "ok"],
                        ["short"]
                    ]
                )

                let md = table.markdown()
                let expected = [
                    "### Edge | Cases",
                    "| Expr \\| A | Col 2 | Notes |",
                    "| --- | --- | --- |",
                    "| a \\| b | line 1 line 2 | ok |",
                    "| short |  |  |"
                ].joined(separator: "\n")

                expectEqual(md, expected)
            }

            suite.test("CodeLanguage.detect identifies Swift, Python, TypeScript, JSON, SQL, Rust, Go, Bash, and HTML") {
                let swiftSample = """
                import SwiftUI

                struct BadgeView: View {
                    @State private var active = false
                    var body: some View {
                        Text("Ready")
                    }
                }
                """
                expectEqual(CodeLanguage.detect(swiftSample), .swift)

                let pythonSample = """
                from collections import defaultdict

                def summarize(self, items):
                    if items is None:
                        return False
                    print(len(items))
                """
                expectEqual(CodeLanguage.detect(pythonSample), .python)

                let tsSample = """
                export interface StreamOptions {
                  model: string;
                }
                const connect = async (url: string) => {
                  if (url === "") return null;
                  console.log(url);
                };
                """
                expectEqual(CodeLanguage.detect(tsSample), .typescript)

                let jsonSample = """
                {
                  "model": "llama3.2:3b",
                  "num_ctx": 8192,
                  "stream": true
                }
                """
                expectEqual(CodeLanguage.detect(jsonSample), .json)

                let sqlSample = "SELECT project_id, COUNT(*) FROM meetings WHERE archived = 0 GROUP BY project_id;"
                expectEqual(CodeLanguage.detect(sqlSample), .sql)

                let rustSample = """
                pub fn drain_samples(buf: &[f32]) -> usize {
                    let mut acc = 0usize;
                    println!("frames={}", buf.len());
                    acc
                }
                """
                expectEqual(CodeLanguage.detect(rustSample), .rust)

                let goSample = """
                package main

                import "fmt"

                func main() {
                    status := "healthy"
                    fmt.Println(status)
                }
                """
                expectEqual(CodeLanguage.detect(goSample), .go)

                let bashSample = """
                #!/bin/sh
                export BUILD_CONFIG=dev
                git status && brew list | echo "done"
                """
                expectEqual(CodeLanguage.detect(bashSample), .bash)

                let htmlSample = """
                <!DOCTYPE html>
                <html>
                  <body>
                    <div class="banner"><span>Margin</span></div>
                  </body>
                </html>
                """
                expectEqual(CodeLanguage.detect(htmlSample), .html)

                expectEqual(CodeLanguage.detect("   \n  "), .plain)

                let autoCode = NoteCode(language: "auto", code: goSample)
                expectEqual(autoCode.resolvedLanguage, "go")
                expectEqual(autoCode.markdown(), "```go\n\(goSample)\n```")
            }

            suite.test("AppErrors surface clear human-actionable descriptions and support typed catching") {
                let missingOllama = OllamaError.modelMissing("qwen2.5:7b")
                expectEqual(
                    missingOllama.localizedDescription,
                    "Model 'qwen2.5:7b' is not installed in Ollama. Pull it in Settings or run: ollama pull qwen2.5:7b"
                )

                let diskFull = AudioCaptureError.diskFull
                expect(diskFull.localizedDescription.contains("disk is almost full"))
                expect(diskFull.localizedDescription.contains("saved"))

                let audioCases: [AudioCaptureError] = [
                    .noMicrophoneAvailable,
                    .microphonePermissionDenied,
                    .invalidFormat(deviceName: "USB Mic"),
                    .unsupportedSampleRate(trackName: "Microphone", sampleRate: 7_350),
                    .ioProcAttachFailed(deviceName: "USB Mic", status: -50),
                    .deviceStartFailed(deviceName: "USB Mic", status: 560227702),
                    .systemAudioPermissionRequired(status: -66748),
                    .tapCreationFailed(status: -1),
                    .targetAppMissing,
                    .noAudioBuffersReceived,
                    .diskFull,
                    .interrupted("Device unplugged")
                ]
                for err in audioCases {
                    expect(!(err.errorDescription ?? "").isEmpty, "AudioCaptureError \(err) must have a non-empty description")
                }

                let whisperCases: [WhisperError] = [
                    .modelMissing("ggml-large-v3-turbo"),
                    .modelLoadFailed("ggml-large-v3-turbo.bin"),
                    .decodeFailed(status: -2),
                    .noSpeechRecognized,
                    .cancelled,
                    .unsupportedAudioFormat("8-bit mulaw"),
                    .invalidModelFile("notes.txt")
                ]
                for err in whisperCases {
                    expect(!(err.errorDescription ?? "").isEmpty, "WhisperError \(err) must have a non-empty description")
                }

                let ollamaCases: [OllamaError] = [
                    .offline,
                    .notInstalled,
                    .modelMissing("llama3.2:3b"),
                    .serverError("runner terminated"),
                    .invalidResponse("missing JSON body"),
                    .httpStatus(503)
                ]
                for err in ollamaCases {
                    expect(!(err.errorDescription ?? "").isEmpty, "OllamaError \(err) must have a non-empty description")
                }

                let storageCases: [StorageError] = [
                    .saveFailed(file: "Meeting.json", reason: "Read-only volume"),
                    .loadFailed(file: "Meeting.json", reason: "Corrupted JSON"),
                    .exportFailed("Permission denied"),
                    .attachmentCopyFailed(file: "slide.pdf", reason: "No space left on device")
                ]
                for err in storageCases {
                    expect(!(err.errorDescription ?? "").isEmpty, "StorageError \(err) must have a non-empty description")
                }

                await expectThrows(of: OllamaError.modelMissing("gemma3:4b")) {
                    throw OllamaError.modelMissing("gemma3:4b")
                }
            }

            suite.test("Project vocabulary is backward-compatible and VocabularyPromptBuilder composes bounded prompts") {
                // Legacy Projects.json without vocabulary field must decode cleanly
                let legacyID = UUID()
                let legacyJSON = """
                {"id":"\(legacyID.uuidString)","name":"Legacy Project","colorID":"blue","icon":"cpu.fill"}
                """
                let decodedLegacy = try JSONDecoder().decode(Project.self, from: Data(legacyJSON.utf8))
                expectEqual(decodedLegacy.id, legacyID)
                expectEqual(decodedLegacy.name, "Legacy Project")
                expectEqual(decodedLegacy.projectDescription, "")
                expectEqual(decodedLegacy.vocabulary, [])

                // Round-trip with description and vocabulary
                let modern = Project(
                    id: UUID(),
                    name: "Audio Pipeline",
                    projectDescription: "Low-latency CoreAudio capture and Whisper decode.",
                    colorID: "crimson",
                    icon: "waveform",
                    vocabulary: ["CoreAudio", "whisper.cpp", "TSan"]
                )
                let encoded = try JSONEncoder().encode(modern)
                let decodedModern = try JSONDecoder().decode(Project.self, from: encoded)
                expectEqual(decodedModern, modern)
                expectEqual(
                    VocabularyPromptBuilder.ollamaProjectContextSection(
                        projectName: modern.name,
                        projectDescription: modern.projectDescription
                    ),
                    "Project context (Audio Pipeline): Low-latency CoreAudio capture and Whisper decode."
                )
                expect(VocabularyPromptBuilder.ollamaProjectContextSection(projectName: modern.name, projectDescription: "   ") == nil)

                // Parsing and case-insensitive deduplication preserve first-seen casing
                let parsed = VocabularyPromptBuilder.parse("CoreAudio, whisper.cpp\n coreaudio,  TSan , , tsan ")
                expectEqual(parsed, ["CoreAudio", "whisper.cpp", "TSan"])
                expectEqual(VocabularyPromptBuilder.serialize(parsed), "CoreAudio, whisper.cpp, TSan")

                // Backtick extraction captures short inline identifiers and ignores fenced code blocks
                let notes = """
                Discuss `CoreAudio` tap and `whisper.cpp` quantization with `Anass`.
                Ignore `a` and `this is way too many words for a glossary term`.
                ```swift
                let `ignoredFence` = 42
                ```
                """
                expectEqual(VocabularyPromptBuilder.extractBacktickedTerms(from: notes), ["CoreAudio", "whisper.cpp", "Anass"])

                // Whisper initial_prompt merges project + global + notes + title and respects maxCharacters cleanly
                let prompt = VocabularyPromptBuilder.whisperInitialPrompt(
                    project: ["CoreAudio", "TSan"],
                    global: ["Anass", "coreaudio", "Margin"],
                    meetingTitle: "Q2 Audio Architecture",
                    notes: "Review `LiveWhisper` latency."
                )
                expectEqual(prompt, "CoreAudio, TSan, Anass, Margin, LiveWhisper, Q2 Audio Architecture")

                let untitledPrompt = VocabularyPromptBuilder.whisperInitialPrompt(
                    project: ["CoreAudio"],
                    global: [],
                    meetingTitle: "Untitled meeting"
                )
                expectEqual(untitledPrompt, "CoreAudio")

                let bounded = VocabularyPromptBuilder.whisperInitialPrompt(
                    project: ["CoreAudio", "whisper.cpp", "AudioHardwareCreateProcessTap", "TSan"],
                    global: [],
                    meetingTitle: "",
                    maxCharacters: 26
                )
                expectEqual(bounded, "CoreAudio, whisper.cpp")
                expect(bounded.count <= 26)

                // Live prompt combination keeps domain vocabulary first and appends rolling context within budget
                let liveCombined = VocabularyPromptBuilder.combineLivePrompt(
                    initialPrompt: "CoreAudio, TSan",
                    contextTail: "we noticed the ring buffer drained cleanly",
                    maxCharacters: 40
                )
                expect(liveCombined.hasPrefix("CoreAudio, TSan. "))
                expect(liveCombined.count <= 40)

                // Ollama glossary section formatting
                expect(VocabularyPromptBuilder.ollamaGlossarySection(terms: []) == nil)
                let glossary = VocabularyPromptBuilder.ollamaGlossarySection(terms: ["CoreAudio", "TSan", "coreaudio"])
                expectEqual(
                    glossary,
                    "Key vocabulary and exact spellings (use these exact spellings when relevant): CoreAudio, TSan"
                )
            }
        }
    }
}
