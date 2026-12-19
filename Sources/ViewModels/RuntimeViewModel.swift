import AppKit
import Foundation
import Observation
import OSLog

@MainActor
@Observable
final class RuntimeViewModel {
    struct Sample: Identifiable, Sendable {
        let id = Date()
        let appCPU: Double
        let systemCPU: Double?
        let gpu: Double?
        let renderer: Double?
        let tiler: Double?
        let gpuMemory: UInt64?
        let gpuAllocMemory: UInt64?
        let appMetalMemory: UInt64
        let appResident: UInt64
        let systemMemoryUsed: UInt64?
    }

    var history = [Sample]()
    var installed = [String]()
    var installedDetails = [OllamaModel]()
    var running = [OllamaModel]()
    var modalities = [String: ModelModality]()
    var connected = false
    var installation: OllamaInstallation
    var setupStatus = ""
    var startingOllama = false
    var operation = ""
    var pulling = false
    var pullingModel: String?
    var pullProgress: Double?
    var pullPaused = false
    var thermal: ProcessInfo.ThermalState = .nominal
    var freeDisk: Int64?
    private(set) var detailedMonitoring = false

    // Whisper download state
    var whisperDownloadingID: String?
    var whisperDownloadProgress: Double = 0
    var whisperDownloadPaused = false
    var whisperRevision: Int = 0

    private enum DownloadStopIntent {
        case none, pause, cancel
    }

    // Completion toast (survives closing Settings sheet)
    struct DownloadToast: Identifiable, Equatable, Sendable {
        let id = UUID()
        let title: String
        let modelKey: String?   // "ollamaModel" or "whisperModel"
        let modelValue: String?
        let isError: Bool
    }
    var toast: DownloadToast?

    @ObservationIgnored private let client: OllamaClient
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var previousApp: (wall: Double, cpu: Double)?
    @ObservationIgnored private var previousTicks: SystemMetrics.CPUTicks?
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var lifecycleObservers = [any NSObjectProtocol]()
    @ObservationIgnored private var inspectingModalities = Set<String>()
    @ObservationIgnored private var lastOllamaPollUptime: TimeInterval = 0
    @ObservationIgnored private var ollamaPullTask: Task<Void, Never>?
    @ObservationIgnored private var ollamaStopIntent: DownloadStopIntent = .none
    @ObservationIgnored private var whisperDownloadDriver: Task<Void, Never>?
    @ObservationIgnored private var whisperURLTask: URLSessionDownloadTask?
    @ObservationIgnored private var whisperURLSession: URLSession?
    @ObservationIgnored private var whisperResumeData: Data?
    @ObservationIgnored private var whisperActiveSpec: WhisperModelSpec?
    @ObservationIgnored private var whisperStopIntent: DownloadStopIntent = .none

    init(client: OllamaClient = .shared) {
        self.client = client
        self.installation = .detect()
    }

    var latest: Sample? { history.last }
    var totalOllamaVRAM: Int64 { running.reduce(0) { $0 + ($1.size_vram ?? 0) } }

    // MARK: - Toasts & Model Downloads

    func showToast(_ title: String, modelKey: String? = nil, modelValue: String? = nil, isError: Bool = false) {
        toastTask?.cancel()
        toast = DownloadToast(title: title, modelKey: modelKey, modelValue: modelValue, isError: isError)
        if !isError {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { toast = nil }
        }
    }

    func startOllamaDownload(_ raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !pulling else { return }
        pullPaused = false
        ollamaStopIntent = .none
        ollamaPullTask?.cancel()
        ollamaPullTask = Task { [weak self] in
            guard let self else { return }
            await self.install(name)
            if self.ollamaStopIntent == .none {
                if self.installed.contains(name) {
                    self.showToast("\(name) downloaded", modelKey: "ollamaModel", modelValue: name)
                } else if !self.operation.isEmpty {
                    self.showToast(self.operation, isError: true)
                }
            }
            self.ollamaPullTask = nil
        }
    }

    func pauseOllamaDownload() {
        guard pulling, let name = pullingModel else { return }
        ollamaStopIntent = .pause
        pullPaused = true
        pulling = false
        let pct = pullProgress.map { " · \(Int($0 * 100))%" } ?? ""
        operation = "Paused \(name)\(pct)"
        ollamaPullTask?.cancel()
        ollamaPullTask = nil
    }

    func resumeOllamaDownload() {
        guard pullPaused, let name = pullingModel else { return }
        startOllamaDownload(name)
    }

    func cancelOllamaDownload() {
        guard pulling || pullPaused else { return }
        ollamaStopIntent = .cancel
        ollamaPullTask?.cancel()
        ollamaPullTask = nil
        pulling = false
        pullPaused = false
        pullingModel = nil
        pullProgress = nil
        operation = ""
    }

    func startWhisperDownload(_ spec: WhisperModelSpec) {
        guard whisperDownloadingID == nil || (whisperDownloadPaused && whisperDownloadingID == spec.id) else { return }
        let resumeData = (whisperDownloadingID == spec.id) ? whisperResumeData : nil
        whisperResumeData = nil
        whisperDownloadPaused = false
        whisperStopIntent = .none
        whisperActiveSpec = spec
        whisperDownloadDriver?.cancel()
        whisperDownloadDriver = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.downloadWhisper(spec, resumeData: resumeData)
                if self.whisperStopIntent == .none {
                    self.showToast("Whisper \(spec.label) downloaded", modelKey: "whisperModel", modelValue: spec.id)
                }
            } catch {
                if self.whisperStopIntent == .none {
                    self.showToast(error.localizedDescription, isError: true)
                }
            }
            self.whisperDownloadDriver = nil
        }
    }

    func pauseWhisperDownload() {
        guard whisperDownloadingID != nil, !whisperDownloadPaused, let task = whisperURLTask else { return }
        whisperStopIntent = .pause
        whisperDownloadPaused = true
        whisperURLTask = nil
        task.cancel { [weak self] data in
            Task { @MainActor [weak self] in
                guard let self, self.whisperDownloadPaused else { return }
                self.whisperResumeData = data
            }
        }
    }

    func resumeWhisperDownload() {
        guard whisperDownloadPaused, let spec = whisperActiveSpec else { return }
        startWhisperDownload(spec)
    }

    func cancelWhisperDownload() {
        guard whisperDownloadingID != nil else { return }
        whisperStopIntent = .cancel
        whisperURLTask?.cancel()
        whisperURLTask = nil
        whisperURLSession?.invalidateAndCancel()
        whisperURLSession = nil
        whisperDownloadDriver?.cancel()
        whisperDownloadDriver = nil
        whisperResumeData = nil
        whisperActiveSpec = nil
        whisperDownloadingID = nil
        whisperDownloadPaused = false
        whisperDownloadProgress = 0
    }

    // MARK: - Idle- & Visibility-Aware Monitoring

    func startMonitoring() {
        registerLifecycleObserversIfNeeded()
        guard monitorTask == nil else { return }
        restartMonitorLoop()
    }

    func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        lifecycleObservers.removeAll()
    }

    /// Switches between high-rate chart telemetry (`Settings → System`: 2s metrics / 6s Ollama)
    /// and polite background notebook monitoring (`15s` active / `60s` idle without HTTP polling).
    func setDetailedMonitoring(_ enabled: Bool) {
        guard detailedMonitoring != enabled else { return }
        detailedMonitoring = enabled
        if enabled {
            installation = .detect()
        }
        if monitorTask != nil {
            restartMonitorLoop()
        }
    }

    private var isAppActiveAndVisible: Bool {
        guard let app = NSApp else { return true }
        return app.isActive && !app.isHidden
    }

    private func registerLifecycleObserversIfNeeded() {
        guard lifecycleObservers.isEmpty else { return }
        let center = NotificationCenter.default

        let didBecomeActive = center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.installation = .detect()
                if self.monitorTask != nil {
                    let elapsed = ProcessInfo.processInfo.systemUptime - self.lastOllamaPollUptime
                    let threshold: TimeInterval = self.detailedMonitoring ? 6 : 15
                    if elapsed >= threshold {
                        self.restartMonitorLoop()
                    }
                }
            }
        }

        let didUnhide = center.addObserver(
            forName: NSApplication.didUnhideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.monitorTask != nil else { return }
                let elapsed = ProcessInfo.processInfo.systemUptime - self.lastOllamaPollUptime
                if elapsed >= 15 {
                    self.restartMonitorLoop()
                }
            }
        }

        lifecycleObservers = [didBecomeActive, didUnhide]
    }

    private func restartMonitorLoop() {
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let now = ProcessInfo.processInfo.systemUptime
                if self.detailedMonitoring {
                    let shouldPollOllama = self.lastOllamaPollUptime == 0 || (now - self.lastOllamaPollUptime) >= 5.8
                    self.recordMetricsSample(includeDisk: shouldPollOllama || self.freeDisk == nil)
                    if shouldPollOllama {
                        await self.pollOllamaStatus()
                    }
                    try? await Task.sleep(for: .seconds(2))
                } else if self.isAppActiveAndVisible || self.pulling {
                    self.recordMetricsSample(includeDisk: true)
                    await self.pollOllamaStatus()
                    try? await Task.sleep(for: .seconds(15))
                } else {
                    // App is inactive or hidden and not pulling a model: skip HTTP & disk polling
                    self.thermal = ProcessInfo.processInfo.thermalState
                    try? await Task.sleep(for: .seconds(60))
                }
            }
        }
    }

    func refresh() async {
        recordMetricsSample(includeDisk: true)
        await pollOllamaStatus()
    }

    private func recordMetricsSample(includeDisk: Bool) {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        let cpu = seconds(usage.ru_utime) + seconds(usage.ru_stime)
        let now = ProcessInfo.processInfo.systemUptime

        let ticks = SystemMetrics.cpuTicks()
        var sysCPU: Double?
        if let prev = previousTicks, let cur = ticks, cur.total > prev.total {
            let deltaTotal = Double(cur.total - prev.total)
            let deltaActive = Double(cur.active - prev.active)
            sysCPU = min(100, max(0, 100 * deltaActive / deltaTotal))
        }
        previousTicks = ticks

        let gpuSample = AppleGPU.sample()
        let appRes = SystemMetrics.appResidentMemory() ?? 0
        let sysMem = SystemMetrics.systemMemoryUsed()
        thermal = ProcessInfo.processInfo.thermalState
        if includeDisk {
            freeDisk = SystemMetrics.freeDiskBytes()
        }

        let appCPU: Double
        if let p = previousApp, now > p.wall {
            appCPU = max(0, 100 * (cpu - p.cpu) / (now - p.wall))
        } else {
            appCPU = 0
        }
        previousApp = (now, cpu)

        history.append(Sample(
            appCPU: appCPU,
            systemCPU: sysCPU,
            gpu: gpuSample.deviceUtilization,
            renderer: gpuSample.rendererUtilization,
            tiler: gpuSample.tilerUtilization,
            gpuMemory: gpuSample.inUseMemory,
            gpuAllocMemory: gpuSample.allocMemory,
            appMetalMemory: gpuSample.appMetalMemory,
            appResident: appRes,
            systemMemoryUsed: sysMem
        ))
        if history.count > 60 { history.removeFirst() }
    }

    private func pollOllamaStatus() async {
        do {
            async let tags = client.listTags(timeout: 3)
            async let ps = client.listRunning(timeout: 3)
            let (available, active) = try await (tags, ps)
            let localOnly = available
                .filter { ($0.remote_model ?? "").isEmpty && !$0.name.contains("cloud") }
                .sorted { $0.name < $1.name }
            installedDetails = localOnly
            installed = localOnly.map(\.name)
            running = active
            connected = true
            lastOllamaPollUptime = ProcessInfo.processInfo.systemUptime
            for model in localOnly where modalities[model.name] == nil && inspectingModalities.insert(model.name).inserted {
                Task { await inspectModality(model.name) }
            }
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            connected = false
            running = []
            installed = []
            installedDetails = []
            lastOllamaPollUptime = ProcessInfo.processInfo.systemUptime
        }
    }

    // MARK: - Ollama Capabilities & Model Lifecycle

    func modality(for name: String) -> ModelModality {
        if let detected = modalities[name] { return detected }
        if let spec = ModelCatalog.ollama.first(where: { $0.id == name }) { return spec.modality }
        let lower = name.lowercased()
        if lower.contains("vision") || lower.contains("vl") || lower.contains("llava") || lower.contains("gemma3") || lower.contains("minicpm-v") || lower.contains("bakllava") {
            return .textAndImage
        }
        return .text
    }

    private func inspectModality(_ name: String) async {
        defer { inspectingModalities.remove(name) }
        do {
            modalities[name] = try await client.showCapabilities(model: name)
        } catch {
            // Fall back to catalog / model-name heuristic in `modality(for:)`
        }
    }

    func unload(_ modelName: String) async {
        do {
            try await client.unload(model: modelName)
            await refresh()
        } catch {
            operation = error.localizedDescription
        }
    }

    func deleteOllama(_ modelName: String) async {
        do {
            try await client.delete(model: modelName)
            operation = "Removed \(modelName)"
            await refresh()
        } catch {
            operation = error.localizedDescription
        }
    }

    func install(_ raw: String) async {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("cloud"), !pulling else { return }
        let previousProgress = (pullingModel == name) ? pullProgress : nil
        pulling = true
        pullPaused = false
        pullingModel = name
        pullProgress = previousProgress
        operation = previousProgress.map { "Resuming \(name) · \(Int($0 * 100))%…" } ?? "Preparing \(name)…"
        defer {
            pulling = false
            if ollamaStopIntent != .pause {
                pullingModel = nil
                pullProgress = nil
                pullPaused = false
            }
        }
        do {
            try await client.pull(model: name) { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, self.pulling, self.pullingModel == name else { return }
                    if let frac = progress.fraction {
                        self.pullProgress = frac
                        self.operation = "Downloading \(name) · \(Int(frac * 100))%"
                    } else if !progress.status.isEmpty {
                        self.operation = "\(name) · \(progress.status)"
                    }
                }
            }
            operation = ""
            await refresh()
        } catch is CancellationError {
            if ollamaStopIntent == .none {
                operation = "Download cancelled."
            }
        } catch let urlError as URLError where urlError.code == .cancelled {
            if ollamaStopIntent == .none {
                operation = "Download cancelled."
            }
        } catch {
            if ollamaStopIntent == .none {
                operation = error.localizedDescription
            }
        }
    }

    /// Probes OLLAMA_HOST and standard local ports to automatically find a running Ollama server.
    @discardableResult
    func autoDetectEndpoint() async -> Bool {
        installation = .detect()
        setupStatus = "Searching for local Ollama server…"
        var candidates = [String]()
        if let env = ProcessInfo.processInfo.environment["OLLAMA_HOST"]?.trimmingCharacters(in: .whitespacesAndNewlines), !env.isEmpty {
            let normalized = env.hasPrefix("http://") || env.hasPrefix("https://") ? env : "http://\(env)"
            candidates.append(normalized)
        }
        candidates.append(contentsOf: [
            Engines.defaultEndpoint,
            "http://localhost:11434",
            Engines.endpointString
        ])
        var seen = Set<String>()
        let unique = candidates.filter { seen.insert($0).inserted }

        for raw in unique {
            guard let base = URL(string: raw) else { continue }
            if (try? await client.listTags(baseURL: base, timeout: 1.5)) != nil {
                Engines.endpointString = raw
                setupStatus = "Connected to \(raw)"
                await refresh()
                return true
            }
        }
        setupStatus = "No running Ollama server found on default ports."
        return false
    }

    /// Launches Ollama.app or `ollama serve`, then polls until the local API responds.
    func startOllama() async {
        guard !startingOllama else { return }
        startingOllama = true
        defer { startingOllama = false }

        installation = .detect()
        switch installation {
        case .app(let appURL, _):
            setupStatus = "Starting Ollama.app…"
            AppLog.ollama.info("Launching Ollama.app")
            NSWorkspace.shared.open(appURL)
        case .cliOnly(let cliPath):
            setupStatus = "Starting ollama serve…"
            AppLog.ollama.info("Launching ollama serve via CLI")
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: cliPath)
            proc.arguments = ["serve"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
            } catch {
                AppLog.ollama.error("Failed to launch ollama serve: \(error.localizedDescription, privacy: .public)")
                setupStatus = "Could not launch ollama serve: \(error.localizedDescription)"
                return
            }
        case .notInstalled:
            setupStatus = "Ollama is not installed."
            return
        }

        // Poll up to ~8 seconds for the server to come online
        for _ in 0..<8 {
            try? await Task.sleep(for: .seconds(1))
            if await autoDetectEndpoint() {
                setupStatus = ""
                return
            }
        }
        setupStatus = "Ollama didn’t respond yet. Check that it’s running or run `ollama serve`."
    }

    // MARK: - Whisper Weights Management

    func downloadWhisper(_ spec: WhisperModelSpec, resumeData: Data? = nil) async throws {
        guard whisperDownloadingID == nil || whisperDownloadingID == spec.id else { return }
        let startingProgress = (resumeData != nil && whisperDownloadingID == spec.id) ? whisperDownloadProgress : 0
        whisperDownloadingID = spec.id
        whisperDownloadPaused = false
        whisperDownloadProgress = startingProgress
        whisperActiveSpec = spec
        defer {
            whisperURLTask = nil
            whisperURLSession?.finishTasksAndInvalidate()
            whisperURLSession = nil
            if whisperStopIntent != .pause {
                whisperDownloadingID = nil
                whisperDownloadProgress = 0
                whisperDownloadPaused = false
                whisperResumeData = nil
                whisperActiveSpec = nil
            }
        }

        try FileManager.default.createDirectory(at: Engines.imported, withIntermediateDirectories: true)
        let destination = Engines.imported.appending(path: spec.id)

        let stagedURL: URL = try await withCheckedThrowingContinuation { continuation in
            let delegate = WhisperDownloadDelegate(
                onProgress: { [weak self] frac, _, _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.whisperDownloadingID == spec.id, !self.whisperDownloadPaused else { return }
                        self.whisperDownloadProgress = frac
                    }
                },
                onComplete: { result in
                    continuation.resume(with: result)
                }
            )
            let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
            let task: URLSessionDownloadTask
            if let resumeData {
                task = session.downloadTask(withResumeData: resumeData)
            } else {
                task = session.downloadTask(with: spec.downloadURL)
            }
            self.whisperURLSession = session
            self.whisperURLTask = task
            task.resume()
        }

        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: stagedURL, to: destination)
        whisperRevision += 1
    }

    func deleteWhisper(_ filename: String) throws {
        let url = Engines.imported.appending(path: filename)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
            whisperRevision += 1
        }
    }
}
