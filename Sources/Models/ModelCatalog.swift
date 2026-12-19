import Foundation
import Darwin

struct WhisperModelSpec: Identifiable, Hashable, Sendable {
    let id: String          // filename, e.g. "ggml-large-v3-turbo.bin"
    let label: String       // display name, e.g. "large-v3-turbo"
    let vramGB: Double      // reference GPU VRAM / system RAM
    let diskLabel: String   // approximate download size
    let diskBytes: Int64
    let tagline: String
    let downloadURL: URL

    var isInstalled: Bool {
        if Bundle.main.url(forResource: id, withExtension: nil) != nil { return true }
        return FileManager.default.fileExists(atPath: Engines.imported.appending(path: id).path)
    }

    var isBundled: Bool {
        Bundle.main.url(forResource: id, withExtension: nil) != nil
    }
}

struct OllamaModelSpec: Identifiable, Hashable, Sendable {
    let id: String          // tag, e.g. "qwen3:14b"
    let family: String      // e.g. "Qwen 3"
    let params: String      // e.g. "14B"
    let vramGB: Double      // runtime VRAM / unified RAM estimate
    let diskLabel: String
    let modality: ModelModality
    let tagline: String
}

enum ModelCatalog {
    static let whisper: [WhisperModelSpec] = [
        WhisperModelSpec(
            id: "ggml-tiny.bin",
            label: "tiny",
            vramGB: 1,
            diskLabel: "75 MB",
            diskBytes: 77_691_713,
            tagline: "Ultra-fast drafts, minimal memory footprint",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin")!
        ),
        WhisperModelSpec(
            id: "ggml-base.bin",
            label: "base",
            vramGB: 1,
            diskLabel: "148 MB",
            diskBytes: 147_951_465,
            tagline: "Fast multilingual speech · ideal for 8 GB Macs",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin")!
        ),
        WhisperModelSpec(
            id: "ggml-small.bin",
            label: "small",
            vramGB: 2,
            diskLabel: "488 MB",
            diskBytes: 487_601_967,
            tagline: "Balanced real-time accuracy · great for 16 GB Macs",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin")!
        ),
        WhisperModelSpec(
            id: "ggml-medium.bin",
            label: "medium",
            vramGB: 5,
            diskLabel: "1.5 GB",
            diskBytes: 1_533_774_781,
            tagline: "Strong multilingual accuracy for technical terms",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium.bin")!
        ),
        WhisperModelSpec(
            id: "ggml-large-v3-turbo.bin",
            label: "large-v3-turbo",
            vramGB: 6,
            diskLabel: "1.6 GB",
            diskBytes: 1_624_555_275,
            tagline: "Best speed-to-accuracy ratio on Apple Silicon",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin")!
        ),
        WhisperModelSpec(
            id: "ggml-large-v3.bin",
            label: "large-v3",
            vramGB: 10,
            diskLabel: "3.1 GB",
            diskBytes: 3_095_033_483,
            tagline: "Maximum transcription accuracy for 32+ GB Macs",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3.bin")!
        ),
    ]

    static let ollama: [OllamaModelSpec] = [
        OllamaModelSpec(
            id: "llama3.2:3b",
            family: "Llama 3.2",
            params: "3B",
            vramGB: 3,
            diskLabel: "2.0 GB",
            modality: .text,
            tagline: "Compact & instant · best for 8 GB Macs"
        ),
        OllamaModelSpec(
            id: "llama3.2:latest",
            family: "Llama 3.2",
            params: "3B",
            vramGB: 3,
            diskLabel: "2.0 GB",
            modality: .text,
            tagline: "Fast default model for quick meeting notes"
        ),
        OllamaModelSpec(
            id: "mistral:7b",
            family: "Mistral",
            params: "7B",
            vramGB: 6,
            diskLabel: "4.1 GB",
            modality: .text,
            tagline: "Reliable summaries and crisp bullet points"
        ),
        OllamaModelSpec(
            id: "qwen2.5vl:7b",
            family: "Qwen 2.5 VL",
            params: "7B",
            vramGB: 7,
            diskLabel: "6.0 GB",
            modality: .textAndImage,
            tagline: "Reads slides, screenshots & text locally"
        ),
        OllamaModelSpec(
            id: "qwen3:8b",
            family: "Qwen 3",
            params: "8B",
            vramGB: 7,
            diskLabel: "5.2 GB",
            modality: .text,
            tagline: "Strong structured extraction · ideal for 16 GB Macs"
        ),
        OllamaModelSpec(
            id: "deepseek-r1:8b",
            family: "DeepSeek R1",
            params: "8B",
            vramGB: 7,
            diskLabel: "4.9 GB",
            modality: .text,
            tagline: "Reasoning-focused local analysis"
        ),
        OllamaModelSpec(
            id: "llama3.2-vision:11b",
            family: "Llama 3.2 Vision",
            params: "11B",
            vramGB: 10,
            diskLabel: "7.9 GB",
            modality: .textAndImage,
            tagline: "Multimodal vision & text understanding"
        ),
        OllamaModelSpec(
            id: "gemma3:12b",
            family: "Gemma 3",
            params: "12B",
            vramGB: 10,
            diskLabel: "8.1 GB",
            modality: .textAndImage,
            tagline: "Multimodal notes & image analysis for 24–32 GB Macs"
        ),
        OllamaModelSpec(
            id: "qwen3:14b",
            family: "Qwen 3",
            params: "14B",
            vramGB: 12,
            diskLabel: "9.3 GB",
            modality: .text,
            tagline: "Flagship decision & action extraction for 24–48 GB Macs"
        ),
        OllamaModelSpec(
            id: "gemma3:27b",
            family: "Gemma 3",
            params: "27B",
            vramGB: 18,
            diskLabel: "17 GB",
            modality: .textAndImage,
            tagline: "High-accuracy multimodal notes & slide reading for 36–64 GB Macs"
        ),
        OllamaModelSpec(
            id: "qwen3:32b",
            family: "Qwen 3",
            params: "32B",
            vramGB: 24,
            diskLabel: "20 GB",
            modality: .text,
            tagline: "Deep synthesis and recall for 48–64+ GB Macs"
        ),
        OllamaModelSpec(
            id: "llama3.3:70b",
            family: "Llama 3.3",
            params: "70B",
            vramGB: 48,
            diskLabel: "43 GB",
            modality: .text,
            tagline: "Workstation-class intelligence for 64–128 GB Macs"
        ),
    ]
}

struct HardwareSpecs: Sendable {
    let chip: String
    let gpuName: String
    let cpuCores: Int
    let memoryGB: Double
    let gpuMaxGB: Double
    let freeDiskGB: Double

    static func current() -> HardwareSpecs {
        let chip = sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        let gpuName = AppleGPU.name
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let memGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        let gpuMaxGB = Double(AppleGPU.recommendedMaxMemory) / 1_073_741_824
        let freeBytes = (try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? 0
        let freeGB = Double(freeBytes) / 1_000_000_000
        return HardwareSpecs(
            chip: chip,
            gpuName: gpuName,
            cpuCores: cores,
            memoryGB: memGB,
            gpuMaxGB: gpuMaxGB > 0 ? gpuMaxGB : memGB * 0.75,
            freeDiskGB: freeGB
        )
    }

    enum MemoryTier: Sendable {
        case compact      // 8–12 GB
        case standard     // 16–20 GB
        case pro          // 24–32 GB
        case proMax       // 36–56 GB
        case workstation  // 64+ GB
    }

    var memoryLabel: String { "\(Int(round(memoryGB))) GB" }

    var gpuBudgetLabel: String { "~\(Int(round(gpuMaxGB))) GB GPU headroom" }

    var tier: MemoryTier {
        if memoryGB < 13 { return .compact }
        if memoryGB < 22 { return .standard }
        if memoryGB < 35 { return .pro }
        if memoryGB < 60 { return .proMax }
        return .workstation
    }

    var tierTitle: String {
        switch tier {
        case .compact: return "\(memoryLabel) Compact Tier"
        case .standard: return "\(memoryLabel) Standard Tier"
        case .pro: return "\(memoryLabel) Pro Tier"
        case .proMax: return "\(memoryLabel) Pro / Max Tier"
        case .workstation: return "\(memoryLabel) Workstation Tier"
        }
    }

    var recommendedWhisper: WhisperModelSpec {
        switch tier {
        case .compact:
            return ModelCatalog.whisper.first { $0.id == "ggml-base.bin" }!
        case .standard:
            return ModelCatalog.whisper.first { $0.id == "ggml-small.bin" }!
        case .pro, .proMax:
            return ModelCatalog.whisper.first { $0.id == "ggml-large-v3-turbo.bin" }!
        case .workstation:
            return ModelCatalog.whisper.first { $0.id == "ggml-large-v3-turbo.bin" }!
        }
    }

    var recommendedOllama: OllamaModelSpec {
        switch tier {
        case .compact:
            return ModelCatalog.ollama.first { $0.id == "llama3.2:3b" }!
        case .standard:
            return ModelCatalog.ollama.first { $0.id == "qwen3:8b" }!
        case .pro:
            return ModelCatalog.ollama.first { $0.id == "qwen3:14b" }!
        case .proMax:
            return ModelCatalog.ollama.first { $0.id == "qwen3:14b" }!
        case .workstation:
            return ModelCatalog.ollama.first { $0.id == "qwen3:32b" }!
        }
    }

    /// Sweet-spot minimum Ollama VRAM for this Mac so tiny 3B models aren't over-recommended on 32–64+ GB machines.
    var idealOllamaMinVRAM: Double {
        switch tier {
        case .compact: return 2
        case .standard: return 5
        case .pro: return 7
        case .proMax: return 10
        case .workstation: return 12
        }
    }

    /// Sweet-spot minimum Whisper VRAM for this Mac so `tiny`/`base` aren't flagged as optimal on high-memory Apple Silicon.
    var idealWhisperMinVRAM: Double {
        switch tier {
        case .compact: return 1
        case .standard: return 2
        case .pro: return 5
        case .proMax, .workstation: return 5
        }
    }

    var recommendationReason: String {
        switch tier {
        case .compact:
            return "On \(memoryLabel) unified memory (\(gpuBudgetLabel)), Whisper base (~1 GB) and Llama 3.2 3B (~3 GB) stay responsive alongside macOS and live video calls."
        case .standard:
            return "On \(memoryLabel) unified memory (\(gpuBudgetLabel)), Whisper small (~2 GB) and Qwen 3 8B (~7 GB) deliver strong structured notes while Margin automatically unloads Whisper after transcription to free GPU memory."
        case .pro:
            return "With \(memoryLabel) unified memory (\(gpuBudgetLabel)), Whisper large-v3-turbo (~6 GB) and Qwen 3 14B (~12 GB) run side by side in Metal without eviction, giving far deeper briefs than 3B models."
        case .proMax:
            return "Your \(gpuName) with \(memoryLabel) unified memory (\(gpuBudgetLabel)) comfortably runs Whisper large-v3-turbo (~6 GB) alongside 14B–32B models (like Qwen 3 14B or Gemma 3 27B) with plenty of room for video calls and dev tools."
        case .workstation:
            return "Your \(gpuName) with \(memoryLabel) unified memory (\(gpuBudgetLabel)) unlocks flagship 32B local synthesis (Qwen 3 32B) alongside Whisper large-v3-turbo or large-v3 with zero memory pressure."
        }
    }

    var speechAdvisorNote: String {
        switch tier {
        case .compact:
            return "On \(memoryLabel), base (~1 GB) keeps live transcription smooth without competing with video calls."
        case .standard:
            return "On \(memoryLabel), small (~2 GB) balances real-time drafts and accuracy. Large-v3-turbo also fits if you prefer higher accuracy."
        case .pro, .proMax:
            return "Your \(memoryLabel) Mac has plenty of Metal headroom. Large-v3-turbo (~6 GB) gives near-studio accuracy at 4× the speed of large-v3. Smaller tiny/base models sacrifice technical vocabulary unnecessarily here."
        case .workstation:
            return "With \(memoryLabel) unified memory, large-v3-turbo (~6 GB) is fastest while large-v3 (~10 GB) maximizes accuracy on dense accents or technical discussions."
        }
    }

    var intelligenceAdvisorNote: String {
        switch tier {
        case .compact:
            return "On \(memoryLabel), 3B models (~3 GB) keep macOS responsive while still extracting clean summaries and action items."
        case .standard:
            return "On \(memoryLabel), 7B–8B models (~6–7 GB) are the sweet spot for accurate decisions and action owners without swapping."
        case .pro:
            return "With \(memoryLabel) (\(gpuBudgetLabel)), 11B–14B models (like qwen3:14b or gemma3:12b) give dramatically sharper summaries than 3B models while staying co-resident with Whisper."
        case .proMax:
            return "With \(memoryLabel) (\(gpuBudgetLabel)), 14B–32B models (qwen3:14b, gemma3:27b, qwen3:32b) are your sweet spot. 3B models are marked Lightweight since they leave most of your GPU unused."
        case .workstation:
            return "With \(memoryLabel) (\(gpuBudgetLabel)), 27B–32B models (qwen3:32b, gemma3:27b) deliver workstation-grade synthesis, and 70B fits comfortably on 96–128 GB Macs."
        }
    }

    func fit(forWhisper model: WhisperModelSpec) -> ModelFit {
        if model.id == recommendedWhisper.id { return .recommended }
        let budget = gpuMaxGB
        if model.vramGB > budget * 0.65 { return .heavy }
        if model.vramGB > budget * 0.42 { return .tight }
        if model.vramGB < idealWhisperMinVRAM { return .lightweight }
        return .great
    }

    func fit(forOllama model: OllamaModelSpec) -> ModelFit {
        if model.id == recommendedOllama.id { return .recommended }
        let budget = gpuMaxGB
        if model.vramGB > budget * 0.80 { return .heavy }
        if model.vramGB > budget * 0.62 { return .tight }
        if model.vramGB < idealOllamaMinVRAM { return .lightweight }
        return .great
    }

    func explanation(forWhisper model: WhisperModelSpec) -> String {
        switch fit(forWhisper: model) {
        case .recommended:
            return "Top pick for your \(memoryLabel) Mac. Uses ~\(Int(model.vramGB)) GB of your \(gpuBudgetLabel) for the best speed-to-accuracy balance."
        case .great:
            return "Well matched to your \(memoryLabel) Mac (~\(Int(model.vramGB)) GB VRAM), with strong accuracy and ample room left for Ollama."
        case .lightweight:
            return "Ultra-fast (~\(Int(model.vramGB)) GB), but under-utilizes your \(memoryLabel) Mac and misses more technical terms than \(recommendedWhisper.label)."
        case .tight:
            return "Uses ~\(Int(model.vramGB)) GB of your \(gpuBudgetLabel). Good accuracy, though post-meeting decode will feel tighter alongside heavy apps."
        case .heavy:
            return "Requires ~\(Int(model.vramGB)) GB VRAM, which exceeds comfortable headroom on \(memoryLabel) and may slow down your Mac."
        }
    }

    func explanation(forOllama model: OllamaModelSpec) -> String {
        let visionNote = model.modality == .textAndImage ? " Also reads slides & pasted screenshots." : ""
        switch fit(forOllama: model) {
        case .recommended:
            return "Sweet spot for \(memoryLabel). Uses ~\(Int(model.vramGB)) GB RAM for rich decisions & action items while keeping macOS snappy.\(visionNote)"
        case .great:
            return "Great fit for your \(memoryLabel) Mac (~\(Int(model.vramGB)) GB RAM of \(gpuBudgetLabel)).\(visionNote)"
        case .lightweight:
            return "Very fast (~\(Int(model.vramGB)) GB), but leaves most of your \(memoryLabel) Mac untapped. A larger model like \(recommendedOllama.id) extracts far better decisions.\(visionNote)"
        case .tight:
            return "Uses ~\(Int(model.vramGB)) GB of your \(gpuBudgetLabel). Capable, though closing heavy GPU apps helps avoid swap.\(visionNote)"
        case .heavy:
            return "Needs ~\(Int(model.vramGB)) GB RAM, exceeding your \(gpuBudgetLabel). Expect slow SSD swapping on \(memoryLabel).\(visionNote)"
        }
    }

    func combinedPairExplanation(whisper: WhisperModelSpec, ollama: OllamaModelSpec) -> String {
        let total = whisper.vramGB + ollama.vramGB
        let pct = Int((total / max(1, memoryGB)) * 100)
        let remaining = max(0, Int(round(memoryGB - total)))
        if total > gpuMaxGB * 0.92 {
            return "Uses ~\(pct)% of total RAM (~\(Int(total)) GB). Expect memory pressure or SSD swap. Consider a smaller Ollama model."
        } else if total > gpuMaxGB * 0.72 {
            return "Uses ~\(pct)% of total RAM (~\(Int(total)) GB), leaving ~\(remaining) GB for macOS. Margin will evict Whisper after transcription to keep Ollama smooth."
        } else if ollama.vramGB < idealOllamaMinVRAM {
            return "Only uses ~\(pct)% of your \(memoryLabel) Mac (~\(remaining) GB free). You have plenty of headroom to step up to \(recommendedOllama.id) for richer meeting briefs."
        } else {
            return "Balanced ~\(pct)% footprint (~\(Int(total)) GB combined). Both models stay co-resident in Metal with ~\(remaining) GB left for macOS, browsers, and calls."
        }
    }

    private static func sysctlString(_ key: String) -> String? {
        var size: size_t = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(key, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }
}
