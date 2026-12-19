import Foundation
import CryptoKit
import Synchronization

enum Engines {
    static let defaultEndpoint = "http://127.0.0.1:11434"
    static var endpointString: String {
        get {
            let stored = UserDefaults.standard.string(forKey: "ollamaEndpoint")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return stored.isEmpty ? defaultEndpoint : stored
        }
        set {
            let clean = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(clean.isEmpty ? defaultEndpoint : clean, forKey: "ollamaEndpoint")
        }
    }
    static var endpoint: URL {
        URL(string: endpointString) ?? URL(string: defaultEndpoint)!
    }
    static let turbo = "ggml-large-v3-turbo.bin"
    static var whisper: String { UserDefaults.standard.string(forKey: "whisperModel") ?? turbo }
    static var ollama: String { UserDefaults.standard.string(forKey: "ollamaModel") ?? "llama3.2:latest" }
    static let imported = URL.applicationSupportDirectory.appending(path: "Margin/Models")
    static func whisperURL(_ name: String) throws -> URL {
        if let bundled = Bundle.main.url(forResource: name, withExtension: nil) { return bundled }
        let url = imported.appending(path: name)
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        // Graceful fallback: if the selected model isn't installed yet, use another installed local Whisper model
        if let fallback = localWhispers().first {
            if let bundledFallback = Bundle.main.url(forResource: fallback, withExtension: nil) {
                return bundledFallback
            }
            let importedFallback = imported.appending(path: fallback)
            if FileManager.default.fileExists(atPath: importedFallback.path) {
                return importedFallback
            }
        }
        throw WhisperError.modelMissing(name)
    }
    static func transcriptFile(_ folder: URL) -> URL {
        folder.appending(path: whisper == turbo ? "Whisper-transcript.json" : "Transcript-" + key(whisper) + ".json")
    }
    static func existingTranscriptFile(_ folder: URL) -> URL? {
        let preferred = transcriptFile(folder)
        if FileManager.default.fileExists(atPath: preferred.path) {
            return preferred
        }
        return latestMatchingFile(in: folder) { name in
            name == "Whisper-transcript.json" || (name.hasPrefix("Transcript-") && name.hasSuffix(".json"))
        }
    }
    static func reportFile(_ folder: URL) -> URL {
        folder.appending(path: whisper == turbo && ollama == "llama3.2:latest" ? "Whisper-report.json" : "Report-" + key(whisper + "|" + ollama) + ".json")
    }
    static func existingReportFile(_ folder: URL) -> URL? {
        let preferred = reportFile(folder)
        if FileManager.default.fileExists(atPath: preferred.path) {
            return preferred
        }
        return latestMatchingFile(in: folder) { name in
            name == "Whisper-report.json" || (name.hasPrefix("Report-") && name.hasSuffix(".json"))
        }
    }
    private static func latestMatchingFile(in folder: URL, matching predicate: (String) -> Bool) -> URL? {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        return urls
            .filter { predicate($0.lastPathComponent) }
            .max { lhs, rhs in
                let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lDate < rDate
            }
    }
    private static func key(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
    static func name(_ filename: String) -> String {
        filename.replacingOccurrences(of: "ggml-", with: "").replacingOccurrences(of: ".bin", with: "")
    }
    static func localWhispers() -> [String] {
        let files = [Bundle.main.resourceURL, imported].compactMap { $0 }.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] }
        return Set(files.filter { $0.hasPrefix("ggml-") && $0.hasSuffix(".bin") }).sorted()
    }
}

struct OllamaModel: Decodable, Identifiable, Equatable, Sendable {
    let name: String
    let size: Int64
    let size_vram: Int64?
    let remote_model: String?
    var id: String { name }
}

enum OllamaInstallation: Equatable, Sendable {
    case app(URL, cli: String?)
    case cliOnly(String)
    case notInstalled

    static func detect() -> OllamaInstallation {
        let fm = FileManager.default
        let appCandidates = [
            URL(fileURLWithPath: "/Applications/Ollama.app"),
            fm.homeDirectoryForCurrentUser.appending(path: "Applications/Ollama.app")
        ]
        let cliCandidates = [
            "/opt/homebrew/bin/ollama",
            "/usr/local/bin/ollama",
            "/Applications/Ollama.app/Contents/Resources/ollama"
        ]
        let foundCLI = cliCandidates.first { fm.isExecutableFile(atPath: $0) }
        if let app = appCandidates.first(where: { fm.fileExists(atPath: $0.path) }) {
            return .app(app, cli: foundCLI)
        }
        if let cli = foundCLI {
            return .cliOnly(cli)
        }
        return .notInstalled
    }

    var isInstalled: Bool { self != .notInstalled }
}

struct OllamaList: Decodable, Sendable {
    let models: [OllamaModel]
}

/// Streams a Whisper GGML model from HuggingFace directly to ~/Library/Application Support/Margin/Models.
final class WhisperDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private enum DownloadError: LocalizedError, Sendable {
        case httpStatus(Int)
        case missingModelFile

        var errorDescription: String? {
            switch self {
            case .httpStatus(let code):
                return "Download failed (HTTP \(code))."
            case .missingModelFile:
                return "Download finished without producing a model file."
            }
        }
    }

    let onProgress: @Sendable (Double, Int64, Int64) -> Void
    let onComplete: @Sendable (Result<URL, Error>) -> Void
    private let completed = Mutex(false)

    init(
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        onComplete: @escaping @Sendable (Result<URL, Error>) -> Void
    ) {
        self.onProgress = onProgress
        self.onComplete = onComplete
    }

    private func finishOnce(_ result: Result<URL, Error>) {
        let shouldDeliver = completed.withLock { done in
            guard !done else { return false }
            done = true
            return true
        }
        if shouldDeliver {
            onComplete(result)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : 0
        let fraction = total > 0 ? min(1, max(0, Double(totalBytesWritten) / Double(total))) : 0
        onProgress(fraction, totalBytesWritten, total)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finishOnce(.failure(DownloadError.httpStatus(http.statusCode)))
            return
        }
        // Move to a stable temp file before delegate returns (URLSession deletes `location` immediately after return).
        let staging = FileManager.default.temporaryDirectory.appending(path: "whisper-\(UUID().uuidString).bin")
        do {
            try FileManager.default.moveItem(at: location, to: staging)
            finishOnce(.success(staging))
        } catch {
            finishOnce(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finishOnce(.failure(error))
        } else {
            finishOnce(.failure(DownloadError.missingModelFile))
        }
    }
}
