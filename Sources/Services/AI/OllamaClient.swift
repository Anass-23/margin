import Foundation
import OSLog

/// Value-type JSON Schema representation for structured Ollama `/api/generate` outputs.
indirect enum JSONSchema: Encodable, Sendable, Equatable {
    case string
    case stringEnum([String])
    case integer
    case boolean
    case array(JSONSchema)
    case object(properties: [String: JSONSchema], required: [String])

    private enum CodingKeys: String, CodingKey {
        case type
        case enumValues = "enum"
        case items
        case properties
        case required
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .string:
            try container.encode("string", forKey: .type)
        case .stringEnum(let values):
            try container.encode("string", forKey: .type)
            try container.encode(values, forKey: .enumValues)
        case .integer:
            try container.encode("integer", forKey: .type)
        case .boolean:
            try container.encode("boolean", forKey: .type)
        case .array(let itemSchema):
            try container.encode("array", forKey: .type)
            try container.encode(itemSchema, forKey: .items)
        case .object(let properties, let required):
            try container.encode("object", forKey: .type)
            try container.encode(properties, forKey: .properties)
            try container.encode(required, forKey: .required)
        }
    }
}

/// Incremental progress snapshot emitted while streaming `POST /api/pull`.
struct PullProgress: Sendable, Equatable {
    let status: String
    let completed: Int64?
    let total: Int64?

    var fraction: Double? {
        guard let completed, let total, total > 0 else { return nil }
        return min(1.0, max(0.0, Double(completed) / Double(total)))
    }
}

/// Unified streaming `Codable` HTTP client for all local Ollama endpoints.
struct OllamaClient: Sendable {
    static let shared = OllamaClient()

    let session: URLSession
    let baseURLProvider: @Sendable () -> URL

    init(
        session: URLSession = Self.makeDefaultSession(),
        baseURLProvider: @escaping @Sendable () -> URL = { Engines.endpoint }
    ) {
        self.session = session
        self.baseURLProvider = baseURLProvider
    }

    static func makeDefaultSession() -> URLSession {
        let config = URLSessionConfiguration.default
        // Match Ollama's default 5-minute cold-load OLLAMA_LOAD_TIMEOUT
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 1800
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }

    // MARK: - Wire Payloads

    private struct ModelNameRequest: Encodable, Sendable {
        let model: String
    }

    private struct UnloadRequest: Encodable, Sendable {
        let model: String
        let keepAlive: Int

        private enum CodingKeys: String, CodingKey {
            case model
            case keepAlive = "keep_alive"
        }
    }

    private struct PullRequest: Encodable, Sendable {
        let model: String
        let stream: Bool
    }

    private struct PullChunk: Decodable, Sendable {
        let status: String?
        let completed: Int64?
        let total: Int64?
        let error: String?
    }

    private struct ShowResponse: Decodable, Sendable {
        struct Details: Decodable, Sendable {
            let families: [String]?
        }
        let capabilities: [String]?
        let details: Details?
    }

    private struct GenerateOptions: Encodable, Sendable {
        let temperature: Int
        let numCtx: Int

        private enum CodingKeys: String, CodingKey {
            case temperature
            case numCtx = "num_ctx"
        }
    }

    private struct GenerateRequest: Encodable, Sendable {
        let model: String
        let stream: Bool
        let format: JSONSchema?
        let system: String
        let prompt: String
        let options: GenerateOptions
        let images: [String]?
    }

    private struct GenerateStreamChunk: Decodable, Sendable {
        let response: String?
        let done: Bool?
        let error: String?
    }

    private struct ErrorEnvelope: Decodable, Sendable {
        let error: String?
    }

    // MARK: - Model Discovery & Management

    func listTags(baseURL: URL? = nil, timeout: TimeInterval = 3) async throws -> [OllamaModel] {
        try await fetchModelList(path: "api/tags", baseURL: baseURL, timeout: timeout)
    }

    func listRunning(baseURL: URL? = nil, timeout: TimeInterval = 3) async throws -> [OllamaModel] {
        try await fetchModelList(path: "api/ps", baseURL: baseURL, timeout: timeout)
    }

    private func fetchModelList(path: String, baseURL: URL?, timeout: TimeInterval) async throws -> [OllamaModel] {
        try Task.checkCancellation()
        let started = ContinuousClock.now
        let root = baseURL ?? baseURLProvider()
        var request = URLRequest(url: root.appending(path: path), timeoutInterval: timeout)
        request.httpMethod = "GET"

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw mapTransportError(error, endpoint: "/\(path)", model: nil, started: started, quietOffline: true)
        }

        guard let http = response as? HTTPURLResponse else {
            throw OllamaError.invalidResponse("Missing HTTP response from Ollama.")
        }
        guard http.statusCode == 200 else {
            let err = mapHTTPError(statusCode: http.statusCode, body: data, modelName: nil, treatNotFoundAsMissingModel: false)
            let ms = elapsedMillis(since: started)
            AppLog.ollama.error("GET /\(path, privacy: .public) failed with HTTP \(http.statusCode, privacy: .public) in \(ms, privacy: .public) ms")
            throw err
        }

        do {
            let decoded = try JSONDecoder().decode(OllamaList.self, from: data)
            let ms = elapsedMillis(since: started)
            AppLog.ollama.debug("GET /\(path, privacy: .public) HTTP 200 in \(ms, privacy: .public) ms (models: \(decoded.models.count, privacy: .public))")
            return decoded.models
        } catch {
            AppLog.ollama.error("GET /\(path, privacy: .public) returned malformed JSON (\(data.count, privacy: .public) bytes)")
            throw OllamaError.invalidResponse("Malformed model list from Ollama.")
        }
    }

    func showCapabilities(model: String) async throws -> ModelModality {
        try Task.checkCancellation()
        let started = ContinuousClock.now
        var request = URLRequest(
            url: baseURLProvider().appending(path: "api/show"),
            timeoutInterval: min(10, session.configuration.timeoutIntervalForRequest)
        )
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(ModelNameRequest(model: model))

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw mapTransportError(error, endpoint: "/api/show", model: model, started: started)
        }

        guard let http = response as? HTTPURLResponse else {
            throw OllamaError.invalidResponse("Missing HTTP response from Ollama.")
        }
        guard http.statusCode == 200 else {
            let err = mapHTTPError(statusCode: http.statusCode, body: data, modelName: model, treatNotFoundAsMissingModel: true)
            let ms = elapsedMillis(since: started)
            AppLog.ollama.error("POST /api/show failed with HTTP \(http.statusCode, privacy: .public) in \(ms, privacy: .public) ms (model: \(model, privacy: .public))")
            throw err
        }

        let info: ShowResponse
        do {
            info = try JSONDecoder().decode(ShowResponse.self, from: data)
        } catch {
            throw OllamaError.invalidResponse("Malformed capability metadata from Ollama.")
        }

        let caps = (info.capabilities ?? []).map { $0.lowercased() }
        let fams = (info.details?.families ?? []).map { $0.lowercased() }
        let isVision = caps.contains("vision") || fams.contains { $0.contains("clip") || $0.contains("mllama") || $0.contains("vision") }
        let ms = elapsedMillis(since: started)
        AppLog.ollama.debug("POST /api/show HTTP 200 in \(ms, privacy: .public) ms (model: \(model, privacy: .public), vision: \(isVision, privacy: .public))")
        return isVision ? .textAndImage : .text
    }

    func unload(model: String) async throws {
        try Task.checkCancellation()
        let started = ContinuousClock.now
        var request = URLRequest(
            url: baseURLProvider().appending(path: "api/generate"),
            timeoutInterval: min(15, session.configuration.timeoutIntervalForRequest)
        )
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(UnloadRequest(model: model, keepAlive: 0))

        AppLog.ollama.info("POST /api/generate unload started (model: \(model, privacy: .public))")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw mapTransportError(error, endpoint: "/api/generate (unload)", model: model, started: started)
        }

        guard let http = response as? HTTPURLResponse else {
            throw OllamaError.invalidResponse("Missing HTTP response from Ollama.")
        }
        guard http.statusCode == 200 else {
            let err = mapHTTPError(statusCode: http.statusCode, body: data, modelName: model, treatNotFoundAsMissingModel: true)
            let ms = elapsedMillis(since: started)
            AppLog.ollama.error("POST /api/generate unload failed with HTTP \(http.statusCode, privacy: .public) in \(ms, privacy: .public) ms (model: \(model, privacy: .public))")
            throw err
        }

        let ms = elapsedMillis(since: started)
        AppLog.ollama.info("POST /api/generate unload HTTP 200 in \(ms, privacy: .public) ms (model: \(model, privacy: .public))")
    }

    func delete(model: String) async throws {
        try Task.checkCancellation()
        let started = ContinuousClock.now
        var request = URLRequest(
            url: baseURLProvider().appending(path: "api/delete"),
            timeoutInterval: min(15, session.configuration.timeoutIntervalForRequest)
        )
        request.httpMethod = "DELETE"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(ModelNameRequest(model: model))

        AppLog.ollama.info("DELETE /api/delete started (model: \(model, privacy: .public))")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw mapTransportError(error, endpoint: "/api/delete", model: model, started: started)
        }

        guard let http = response as? HTTPURLResponse else {
            throw OllamaError.invalidResponse("Missing HTTP response from Ollama.")
        }
        guard http.statusCode == 200 else {
            let err = mapHTTPError(statusCode: http.statusCode, body: data, modelName: model, treatNotFoundAsMissingModel: true)
            let ms = elapsedMillis(since: started)
            AppLog.ollama.error("DELETE /api/delete failed with HTTP \(http.statusCode, privacy: .public) in \(ms, privacy: .public) ms (model: \(model, privacy: .public))")
            throw err
        }

        let ms = elapsedMillis(since: started)
        AppLog.ollama.info("DELETE /api/delete HTTP 200 in \(ms, privacy: .public) ms (model: \(model, privacy: .public))")
    }

    func pull(
        model: String,
        onProgress: @Sendable (PullProgress) -> Void
    ) async throws {
        try Task.checkCancellation()
        let started = ContinuousClock.now
        var request = URLRequest(
            url: baseURLProvider().appending(path: "api/pull"),
            timeoutInterval: session.configuration.timeoutIntervalForResource
        )
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(PullRequest(model: model, stream: true))

        AppLog.ollama.info("POST /api/pull started (model: \(model, privacy: .public))")
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw mapTransportError(error, endpoint: "/api/pull", model: model, started: started)
        }

        guard let http = response as? HTTPURLResponse else {
            throw OllamaError.invalidResponse("Missing HTTP response from Ollama.")
        }
        if http.statusCode != 200 {
            let errorBody = (try? await collectData(from: bytes)) ?? Data()
            let err = mapHTTPError(statusCode: http.statusCode, body: errorBody, modelName: model, treatNotFoundAsMissingModel: false)
            let ms = elapsedMillis(since: started)
            AppLog.ollama.error("POST /api/pull failed with HTTP \(http.statusCode, privacy: .public) in \(ms, privacy: .public) ms (model: \(model, privacy: .public))")
            throw err
        }

        let decoder = JSONDecoder()
        do {
            for try await line in bytes.lines {
                try Task.checkCancellation()
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { continue }

                let chunk: PullChunk
                do {
                    chunk = try decoder.decode(PullChunk.self, from: Data(trimmed.utf8))
                } catch {
                    throw OllamaError.invalidResponse("Malformed NDJSON chunk during model pull.")
                }

                if let err = chunk.error, !err.isEmpty {
                    throw OllamaError.serverError(err)
                }

                onProgress(PullProgress(
                    status: chunk.status ?? "",
                    completed: chunk.completed,
                    total: chunk.total
                ))
            }
            try Task.checkCancellation()
        } catch {
            throw mapTransportError(error, endpoint: "/api/pull", model: model, started: started)
        }

        let ms = elapsedMillis(since: started)
        AppLog.ollama.info("POST /api/pull HTTP 200 finished in \(ms, privacy: .public) ms (model: \(model, privacy: .public))")
    }

    // MARK: - Streaming Text & Structured JSON Generation

    func streamGenerate(
        model: String? = nil,
        system: String = "",
        prompt: String,
        schema: JSONSchema? = nil,
        numCtx: Int = 8192,
        imagesBase64: [String] = [],
        onToken: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        try Task.checkCancellation()
        let started = ContinuousClock.now
        let modelName = model ?? Engines.ollama

        var request = URLRequest(
            url: baseURLProvider().appending(path: "api/generate"),
            timeoutInterval: session.configuration.timeoutIntervalForRequest
        )
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload = GenerateRequest(
            model: modelName,
            stream: true,
            format: schema,
            system: system,
            prompt: prompt,
            options: GenerateOptions(temperature: 0, numCtx: numCtx),
            images: imagesBase64.isEmpty ? nil : imagesBase64
        )
        request.httpBody = try JSONEncoder().encode(payload)

        AppLog.ollama.info("POST /api/generate started (model: \(modelName, privacy: .public), num_ctx: \(numCtx, privacy: .public), images: \(imagesBase64.count, privacy: .public))")

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw mapTransportError(error, endpoint: "/api/generate", model: modelName, started: started)
        }

        guard let http = response as? HTTPURLResponse else {
            throw OllamaError.invalidResponse("Missing HTTP response from Ollama.")
        }
        if http.statusCode != 200 {
            let errorBody = (try? await collectData(from: bytes)) ?? Data()
            let err = mapHTTPError(statusCode: http.statusCode, body: errorBody, modelName: modelName, treatNotFoundAsMissingModel: true)
            let ms = elapsedMillis(since: started)
            AppLog.ollama.error("POST /api/generate failed with HTTP \(http.statusCode, privacy: .public) in \(ms, privacy: .public) ms (model: \(modelName, privacy: .public))")
            throw err
        }

        let decoder = JSONDecoder()
        var accumulated = ""

        do {
            for try await line in bytes.lines {
                try Task.checkCancellation()
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { continue }

                let chunk: GenerateStreamChunk
                do {
                    chunk = try decoder.decode(GenerateStreamChunk.self, from: Data(trimmed.utf8))
                } catch {
                    throw OllamaError.invalidResponse("Malformed NDJSON chunk from Ollama.")
                }

                if let err = chunk.error, !err.isEmpty {
                    if err.localizedCaseInsensitiveContains("not found") {
                        throw OllamaError.modelMissing(modelName)
                    } else {
                        throw OllamaError.serverError(err)
                    }
                }

                if let token = chunk.response, !token.isEmpty {
                    accumulated.append(token)
                    onToken?(token)
                }

                if chunk.done == true {
                    break
                }
            }
            try Task.checkCancellation()
        } catch {
            throw mapTransportError(error, endpoint: "/api/generate", model: modelName, started: started)
        }

        let ms = elapsedMillis(since: started)
        AppLog.ollama.info("POST /api/generate HTTP 200 finished in \(ms, privacy: .public) ms (model: \(modelName, privacy: .public), outputBytes: \(accumulated.utf8.count, privacy: .public))")
        return accumulated
    }

    func generateJSON<T: Decodable>(
        model: String? = nil,
        system: String = "",
        prompt: String,
        schema: JSONSchema,
        numCtx: Int = 8192,
        imagesBase64: [String] = [],
        as type: T.Type = T.self,
        onToken: (@Sendable (String) -> Void)? = nil
    ) async throws -> T {
        let modelName = model ?? Engines.ollama
        let rawJSON = try await streamGenerate(
            model: modelName,
            system: system,
            prompt: prompt,
            schema: schema,
            numCtx: numCtx,
            imagesBase64: imagesBase64,
            onToken: onToken
        )

        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            AppLog.ollama.error("POST /api/generate returned empty JSON payload (model: \(modelName, privacy: .public))")
            throw OllamaError.invalidResponse("Empty structured output.")
        }

        do {
            return try JSONDecoder().decode(T.self, from: Data(trimmed.utf8))
        } catch {
            AppLog.ollama.error("POST /api/generate failed to decode JSON schema (model: \(modelName, privacy: .public), bytes: \(trimmed.utf8.count, privacy: .public))")
            throw OllamaError.invalidResponse("Structured output did not match the expected schema.")
        }
    }

    // MARK: - Error Mapping & Helpers

    private func collectData(from bytes: URLSession.AsyncBytes, maxBytes: Int = 64 * 1024) async throws -> Data {
        var buffer = Data()
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= maxBytes { break }
        }
        return buffer
    }

    private func mapHTTPError(
        statusCode: Int,
        body: Data,
        modelName: String?,
        treatNotFoundAsMissingModel: Bool
    ) -> OllamaError {
        let decodedDetail = (try? JSONDecoder().decode(ErrorEnvelope.self, from: body))?.error?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = (decodedDetail?.isEmpty == false) ? decodedDetail : nil

        if treatNotFoundAsMissingModel, let modelName, !modelName.isEmpty {
            if statusCode == 404 || detail?.localizedCaseInsensitiveContains("not found") == true {
                return .modelMissing(modelName)
            }
        }

        if let detail, !detail.isEmpty {
            return .serverError(detail)
        }
        return .httpStatus(statusCode)
    }

    private func mapTransportError(
        _ error: any Error,
        endpoint: String,
        model: String?,
        started: ContinuousClock.Instant,
        quietOffline: Bool = false
    ) -> any Error {
        if error is CancellationError {
            return error
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return urlError
        }
        if Task.isCancelled {
            return CancellationError()
        }
        if let ollamaError = error as? OllamaError {
            let ms = elapsedMillis(since: started)
            let modelTag = model ?? "n/a"
            AppLog.ollama.error("\(endpoint, privacy: .public) failed in \(ms, privacy: .public) ms (model: \(modelTag, privacy: .public))")
            return ollamaError
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet:
                let ms = elapsedMillis(since: started)
                if quietOffline {
                    AppLog.ollama.debug("\(endpoint, privacy: .public) unreachable in \(ms, privacy: .public) ms")
                } else {
                    AppLog.ollama.error("\(endpoint, privacy: .public) offline in \(ms, privacy: .public) ms (code: \(urlError.errorCode, privacy: .public))")
                }
                return OllamaError.offline
            default:
                let ms = elapsedMillis(since: started)
                AppLog.ollama.error("\(endpoint, privacy: .public) URLError \(urlError.errorCode, privacy: .public) in \(ms, privacy: .public) ms")
                return urlError
            }
        }
        return error
    }

    private func elapsedMillis(since start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: ContinuousClock.now)
        return Int(Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) * 1e-15)
    }
}
