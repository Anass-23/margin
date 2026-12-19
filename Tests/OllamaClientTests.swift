import Foundation
import Synchronization

private final class MockURLProtocol: URLProtocol {
    enum Behavior: Sendable {
        case respond(statusCode: Int, chunks: [Data])
        case holdOpen(
            statusCode: Int,
            initialChunks: [Data],
            onStart: (@Sendable () -> Void)? = nil,
            onStop: (@Sendable () -> Void)? = nil
        )
        case fail(URLError)
    }

    typealias Handler = @Sendable (URLRequest, Data) -> Behavior

    private static let headerName = "X-Margin-Mock-Session"
    private static let handlers = Mutex<[String: Handler]>([:])
    private let stopCallback = Mutex<(@Sendable () -> Void)?>(nil)

    static func makeClient(
        baseURL: URL = URL(string: "http://127.0.0.1:11434")!,
        handler: @escaping Handler
    ) -> (client: OllamaClient, cleanup: @Sendable () -> Void) {
        let id = UUID().uuidString
        handlers.withLock { $0[id] = handler }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        config.httpAdditionalHeaders = [headerName: id]
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 1800

        let session = URLSession(configuration: config)
        let client = OllamaClient(session: session, baseURLProvider: { baseURL })
        let cleanup: @Sendable () -> Void = {
            session.invalidateAndCancel()
            _ = handlers.withLock { $0.removeValue(forKey: id) }
        }
        return (client, cleanup)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: headerName) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let sessionID = request.value(forHTTPHeaderField: Self.headerName),
              let handler = Self.handlers.withLock({ $0[sessionID] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        let body = Self.readBody(from: request)
        switch handler(request, body) {
        case .respond(let statusCode, let chunks):
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/x-ndjson"]
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks where !chunk.isEmpty {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)

        case .holdOpen(let statusCode, let initialChunks, let onStart, let onStop):
            stopCallback.withLock { $0 = onStop }
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/x-ndjson"]
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in initialChunks where !chunk.isEmpty {
                client?.urlProtocol(self, didLoad: chunk)
            }
            onStart?()
            // Intentionally leave stream open until cancelled (`stopLoading()`).

        case .fail(let error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        let onStop = stopCallback.withLock { stored -> (@Sendable () -> Void)? in
            defer { stored = nil }
            return stored
        }
        onStop?()
    }

    private static func readBody(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return Data()
        }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read > 0 {
                data.append(buffer, count: read)
            } else {
                break
            }
        }
        return data
    }
}

enum OllamaClientTests {
    private struct DecodedGeneratePayload: Decodable, Sendable {
        struct Options: Decodable, Sendable {
            let temperature: Int
            let num_ctx: Int
        }
        let model: String
        let stream: Bool
        let system: String
        let prompt: String
        let options: Options
    }

    private struct SampleBrief: Decodable, Equatable, Sendable {
        let title: String
        let actionCount: Int
    }

    static func run() async -> SuiteSummary {
        await runSuite("OllamaClientTests") { suite in
            suite.test("generateJSON streams multi-line NDJSON chunks, forwards onToken, and decodes typed output") {
                let recordedPayload = Mutex<DecodedGeneratePayload?>(nil)
                let receivedTokens = Mutex<[String]>([])

                let ndjsonChunks: [Data] = [
                    Data("{\"response\":\"{\\\"title\\\":\\\"Q4 \",\"done\":false}\n".utf8),
                    // Split a single NDJSON line across two TCP packets to verify line reassembly
                    Data("{\"response\":\"Roadmap — Launch\\\",\\\"action\"".utf8),
                    Data(",\"done\":false}\n{\"response\":\"Count\\\":3}\",\"done\":true}\n".utf8)
                ]

                let (client, cleanup) = MockURLProtocol.makeClient { request, body in
                    if request.url?.path == "/api/generate",
                       let decoded = try? JSONDecoder().decode(DecodedGeneratePayload.self, from: body) {
                        recordedPayload.withLock { $0 = decoded }
                    }
                    return .respond(statusCode: 200, chunks: ndjsonChunks)
                }
                defer { cleanup() }

                let schema: JSONSchema = .object(
                    properties: ["title": .string, "actionCount": .integer],
                    required: ["title", "actionCount"]
                )

                let result = try await client.generateJSON(
                    model: "qwen3:8b",
                    system: "Return structured JSON.",
                    prompt: "Summarize launch plan.",
                    schema: schema,
                    numCtx: 8192,
                    as: SampleBrief.self
                ) { token in
                    receivedTokens.withLock { $0.append(token) }
                }

                expectEqual(result, SampleBrief(title: "Q4 Roadmap — Launch", actionCount: 3))

                let tokens = receivedTokens.withLock { $0 }
                expectEqual(tokens, [
                    "{\"title\":\"Q4 ",
                    "Roadmap — Launch\",\"action",
                    "Count\":3}"
                ])

                let payload = recordedPayload.withLock { $0 }
                expectEqual(payload?.model, "qwen3:8b")
                expectEqual(payload?.stream, true, "generateJSON must use stream: true")
                expectEqual(payload?.options.num_ctx, 8192)
                expectEqual(payload?.options.temperature, 0)
            }

            suite.test("mid-stream error chunk after HTTP 200 throws OllamaError.serverError immediately") {
                let runnerCrash = "llama runner process has terminated: exit status 2"
                let chunks: [Data] = [
                    Data("{\"response\":\"{\\\"title\\\":\\\"Partial\",\"done\":false}\n".utf8),
                    Data("{\"error\":\"\(runnerCrash)\",\"done\":true}\n".utf8)
                ]

                let (client, cleanup) = MockURLProtocol.makeClient { _, _ in
                    .respond(statusCode: 200, chunks: chunks)
                }
                defer { cleanup() }

                let schema: JSONSchema = .object(
                    properties: ["title": .string, "actionCount": .integer],
                    required: ["title", "actionCount"]
                )

                let thrown = await expectThrows(of: OllamaError.serverError(runnerCrash)) {
                    try await client.generateJSON(
                        model: "qwen3:14b",
                        prompt: "Test crash",
                        schema: schema,
                        as: SampleBrief.self
                    )
                }
                expect(thrown?.localizedDescription.contains(runnerCrash) == true)
            }

            suite.test("HTTP 404 missing model maps to OllamaError.modelMissing with actionable ollama pull hint") {
                let (client, cleanup) = MockURLProtocol.makeClient { _, _ in
                    let body = Data("{\"error\":\"model 'qwen3:14b' not found\"}".utf8)
                    return .respond(statusCode: 404, chunks: [body])
                }
                defer { cleanup() }

                let schema: JSONSchema = .object(properties: ["name": .string], required: ["name"])
                struct NameBox: Decodable { let name: String }

                let thrown = await expectThrows(of: OllamaError.modelMissing("qwen3:14b")) {
                    try await client.generateJSON(
                        model: "qwen3:14b",
                        prompt: "Name project",
                        schema: schema,
                        as: NameBox.self
                    )
                }
                expect(
                    thrown?.localizedDescription.contains("ollama pull qwen3:14b") == true,
                    "Missing model error should instruct user how to pull qwen3:14b"
                )
            }

            suite.test("pull streams progress fractions accurately and surfaces mid-pull error") {
                let progressEvents = Mutex<[PullProgress]>([])
                let okChunks: [Data] = [
                    Data("{\"status\":\"pulling manifest\"}\n".utf8),
                    Data("{\"status\":\"downloading digest\",\"completed\":250,\"total\":1000}\n".utf8),
                    Data("{\"status\":\"downloading digest\",\"completed\":1000,\"total\":1000}\n".utf8),
                    Data("{\"status\":\"success\"}\n".utf8)
                ]

                let (okClient, okCleanup) = MockURLProtocol.makeClient { request, _ in
                    expectEqual(request.url?.path, "/api/pull")
                    expectEqual(request.httpMethod, "POST")
                    return .respond(statusCode: 200, chunks: okChunks)
                }
                defer { okCleanup() }

                try await okClient.pull(model: "llama3.2:3b") { progress in
                    progressEvents.withLock { $0.append(progress) }
                }

                let recorded = progressEvents.withLock { $0 }
                expectEqual(recorded.count, 4)
                if recorded.count == 4 {
                    expectEqual(recorded[0].status, "pulling manifest")
                    expect(recorded[0].fraction == nil)
                    expectClose(recorded[1].fraction ?? -1, 0.25)
                    expectClose(recorded[2].fraction ?? -1, 1.0)
                    expectEqual(recorded[3].status, "success")
                }

                let failChunks: [Data] = [
                    Data("{\"status\":\"downloading digest\",\"completed\":512,\"total\":2048}\n".utf8),
                    Data("{\"error\":\"disk full\"}\n".utf8)
                ]
                let partialBeforeError = Mutex<[Double]>([])
                let (failClient, failCleanup) = MockURLProtocol.makeClient { _, _ in
                    .respond(statusCode: 200, chunks: failChunks)
                }
                defer { failCleanup() }

                let pullErr = await expectThrows(of: OllamaError.serverError("disk full")) {
                    try await failClient.pull(model: "qwen3:14b") { progress in
                        if let frac = progress.fraction {
                            partialBeforeError.withLock { $0.append(frac) }
                        }
                    }
                }
                expect(pullErr?.localizedDescription.contains("disk full") == true)
                let fractions = partialBeforeError.withLock { $0 }
                expectEqual(fractions.count, 1)
                if let first = fractions.first {
                    expectClose(first, 0.25)
                }
            }

            suite.test("cancelling Task mid-stream immediately cancels generateJSON and closes URLProtocol stream") {
                let protocolStopped = Mutex(false)
                let streamStarted = AsyncStream<Void>.makeStream()
                // Pad chunk slightly so URLSession flushes response headers/bytes immediately
                let padding = String(repeating: "a", count: 1024)
                let firstChunk = Data("{\"response\":\"{\\\"title\\\":\\\"\(padding)\",\"done\":false}\n".utf8)

                let (client, cleanup) = MockURLProtocol.makeClient { _, _ in
                    .holdOpen(
                        statusCode: 200,
                        initialChunks: [firstChunk],
                        onStart: {
                            streamStarted.continuation.yield()
                            streamStarted.continuation.finish()
                        },
                        onStop: {
                            protocolStopped.withLock { $0 = true }
                        }
                    )
                }
                defer { cleanup() }

                let schema: JSONSchema = .object(
                    properties: ["title": .string, "actionCount": .integer],
                    required: ["title", "actionCount"]
                )

                let task = Task {
                    try await client.generateJSON(
                        model: "llama3.2:3b",
                        prompt: "Stream until cancelled",
                        schema: schema,
                        as: SampleBrief.self
                    )
                }

                var iterator = streamStarted.stream.makeAsyncIterator()
                _ = await iterator.next()

                let cancelStart = ContinuousClock.now
                task.cancel()

                var caughtCancellation = false
                do {
                    _ = try await task.value
                    expect(false, "Expected cancelled Task to throw CancellationError or URLError(.cancelled)")
                } catch is CancellationError {
                    caughtCancellation = true
                } catch let urlErr as URLError where urlErr.code == .cancelled {
                    caughtCancellation = true
                } catch {
                    expect(false, "Unexpected error on cancellation: \(String(reflecting: error))")
                }

                let cancelElapsed = cancelStart.duration(to: ContinuousClock.now)
                let cancelMs = Double(cancelElapsed.components.seconds) * 1000.0 + Double(cancelElapsed.components.attoseconds) * 1e-15
                expect(caughtCancellation, "Cancelled generateJSON must throw CancellationError or URLError(.cancelled)")
                expect(cancelMs < 2000, "Stream cancellation should return promptly (took \(cancelMs) ms)")

                // Allow CFNetwork a brief moment to invoke URLProtocol.stopLoading()
                for _ in 0..<20 where !protocolStopped.withLock({ $0 }) {
                    try? await Task.sleep(for: .milliseconds(5))
                }
                expect(protocolStopped.withLock { $0 }, "Cancelling task should invoke URLProtocol.stopLoading()")
            }

            suite.test("offline transport mapping, model endpoints, consistent num_ctx=8192, and live Ask partial extraction") {
                // 1. Offline mapping
                let (offlineClient, offlineCleanup) = MockURLProtocol.makeClient { _, _ in
                    .fail(URLError(.cannotConnectToHost))
                }
                defer { offlineCleanup() }

                await expectThrows(of: OllamaError.offline) {
                    try await offlineClient.listTags()
                }

                // 2. Whisper missing model error from Engines.whisperURL
                await expectThrows(of: WhisperError.modelMissing("ggml-nonexistent-test-model.bin")) {
                    try Engines.whisperURL("ggml-nonexistent-test-model.bin")
                }

                // 3. MeetingAIService consistent num_ctx == 8192 across generateReport, ask, and suggestProjectName + live onPartial
                let seenNumCtx = Mutex<[Int]>([])
                let partials = Mutex<[String]>([])

                let (aiClient, aiCleanup) = MockURLProtocol.makeClient { request, body in
                    guard let path = request.url?.path else {
                        return .respond(statusCode: 404, chunks: [])
                    }
                    if path == "/api/show" {
                        return .respond(
                            statusCode: 200,
                            chunks: [Data("{\"capabilities\":[\"completion\",\"vision\"],\"details\":{\"families\":[\"qwen2vl\"]}}".utf8)]
                        )
                    }
                    if path == "/api/generate",
                       let decoded = try? JSONDecoder().decode(DecodedGeneratePayload.self, from: body) {
                        seenNumCtx.withLock { $0.append(decoded.options.num_ctx) }

                        if decoded.prompt.contains("Question:") {
                            let chunks: [Data] = [
                                Data("{\"response\":\"{\\\"answer\\\":\\\"Ship \",\"done\":false}\n".utf8),
                                Data("{\"response\":\"on **Friday**\\\\n- Confirmed\",\"done\":false}\n".utf8),
                                Data("{\"response\":\"\\\",\\\"citations\\\":[0,99]}\",\"done\":true}\n".utf8)
                            ]
                            return .respond(statusCode: 200, chunks: chunks)
                        } else if decoded.system.contains("project name") {
                            return .respond(
                                statusCode: 200,
                                chunks: [Data("{\"response\":\"{\\\"name\\\":\\\"Margin Core\\\"}\",\"done\":true}\n".utf8)]
                            )
                        } else {
                            let reportJSON = """
                            {"suggestedTitle":"Core Sync","summary":"Aligned on launch.","decisions":[],"actionItems":[],"openQuestions":[],"references":[]}
                            """.trimmingCharacters(in: .whitespacesAndNewlines)
                            let escaped = reportJSON
                                .replacingOccurrences(of: "\\", with: "\\\\")
                                .replacingOccurrences(of: "\"", with: "\\\"")
                            return .respond(
                                statusCode: 200,
                                chunks: [Data("{\"response\":\"\(escaped)\",\"done\":true}\n".utf8)]
                            )
                        }
                    }
                    return .respond(statusCode: 200, chunks: [Data("{}".utf8)])
                }
                defer { aiCleanup() }

                let modality = try await aiClient.showCapabilities(model: "qwen2.5vl:7b")
                expectEqual(modality, .textAndImage)

                let service = MeetingAIService(client: aiClient)
                let samplePassage = Passage(source: "Microphone", seconds: 0, endSeconds: 4, text: "Let's ship on Friday.")
                let tempFolder = FileManager.default.temporaryDirectory.appending(path: "margin-ai-test-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tempFolder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tempFolder) }

                let report = try await service.generateReport(
                    passages: [samplePassage],
                    userNotes: "Target Friday",
                    title: "Weekly",
                    meetingDate: Date(timeIntervalSince1970: 1_700_000_000),
                    template: .general,
                    folder: tempFolder
                )
                expectEqual(report.suggestedTitle, "Core Sync")

                let askReply = try await service.ask(
                    "When do we ship?",
                    passages: [samplePassage],
                    writing: "",
                    title: "Weekly",
                    onPartial: { partial in
                        partials.withLock { $0.append(partial) }
                    }
                )
                expectEqual(askReply.text, "Ship on **Friday**\n- Confirmed")
                expectEqual(askReply.citations, [0], "Out-of-range citation 99 must be filtered out")

                let observedPartials = partials.withLock { $0 }
                expectEqual(observedPartials, [
                    "Ship ",
                    "Ship on **Friday**\n- Confirmed"
                ])

                let suggestedName = try await service.suggestProjectName(
                    passages: [samplePassage],
                    title: "Weekly"
                )
                expectEqual(suggestedName, "Margin Core")

                expectEqual(
                    seenNumCtx.withLock { $0 },
                    [8192, 8192, 8192],
                    "All three MeetingAIService endpoints must standardize num_ctx = 8192"
                )
            }
        }
    }
}
