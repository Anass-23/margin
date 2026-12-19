import SwiftUI
import AppKit

@MainActor
private enum BrandAssets {
    static let ollama: NSImage? = loadAndTrim("ollama-logo")
    static let openAIBlack: NSImage? = loadAndTrim("openai-logo-black")
    static let openAIWhite: NSImage? = loadAndTrim("openai-logo-white")
    static let githubBlack: NSImage? = loadAndTrim("github-logo-black")
    static let githubWhite: NSImage? = loadAndTrim("github-logo-white")

    static let deepseek: NSImage? = loadAndTrim("provider-deepseek")
    static let qwen: NSImage? = loadAndTrim("provider-qwen")
    static let gemma: NSImage? = loadAndTrim("provider-gemma")
    static let meta: NSImage? = loadAndTrim("provider-meta")
    static let mistral: NSImage? = loadAndTrim("provider-mistral")
    static let llava: NSImage? = loadAndTrim("provider-llava")
    static let microsoft: NSImage? = loadAndTrim("provider-microsoft")
    static let cohere: NSImage? = loadAndTrim("provider-cohere")

    private static func loadAndTrim(_ name: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let img = NSImage(contentsOf: url) else { return nil }
        return trimTransparentPadding(img) ?? img
    }

    /// Crops excess transparent margin from PNG logos so small icons render at full visual weight.
    private static func trimTransparentPadding(_ image: NSImage) -> NSImage? {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let width = cg.width
        let height = cg.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        var minX = width, minY = height, maxX = 0, maxY = 0
        for y in 0..<height {
            let row = y * bytesPerRow
            for x in 0..<width {
                if pixels[row + x * 4 + 3] > 8 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard minX <= maxX, minY <= maxY else { return nil }
        let cropRect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        guard let cropped = cg.cropping(to: cropRect) else { return nil }
        return NSImage(cgImage: cropped, size: NSSize(width: cropRect.width, height: cropRect.height))
    }
}

/// Real Ollama logo loaded from bundled resources.
struct OllamaIcon: View {
    var size: CGFloat = 28
    var inverted: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            if size >= 22 {
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .fill(scheme == .dark ? Theme.surface : (inverted ? Theme.card : Theme.surface))
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                            .stroke(Theme.borderStrong, lineWidth: 1)
                    )
            }

            if let img = BrandAssets.ollama {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(
                        width: size >= 22 ? size * 0.68 : size * 0.94,
                        height: size >= 22 ? size * 0.68 : size * 0.94
                    )
            } else {
                Image(systemName: "cpu")
                    .font(.system(size: size * 0.55, weight: .medium))
                    .foregroundStyle(Theme.ink)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Real OpenAI blossom logo (Whisper is built by OpenAI) loaded from bundled resources.
struct WhisperIcon: View {
    var size: CGFloat = 28
    var inverted: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            if size >= 22 {
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .fill(inverted ? Theme.card : Theme.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                            .stroke(scheme == .dark ? Theme.borderStrong : Theme.border, lineWidth: 1)
                    )
            }

            if let img = (scheme == .dark ? BrandAssets.openAIWhite : BrandAssets.openAIBlack) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(
                        width: size >= 22 ? size * 0.62 : size * 0.94,
                        height: size >= 22 ? size * 0.62 : size * 0.94
                    )
            } else {
                Image(systemName: "waveform")
                    .font(.system(size: size * 0.55, weight: .medium))
                    .foregroundStyle(Theme.ink)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Official GitHub Invertocat logo, automatically adapting to Light and Dark appearances.
struct GitHubIcon: View {
    var size: CGFloat = 24
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(scheme == .dark ? Color(red: 0.16, green: 0.17, blue: 0.20) : Color(red: 0.13, green: 0.14, blue: 0.16))
                .frame(width: size, height: size)
            if let img = BrandAssets.githubWhite {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size * 0.62, height: size * 0.62)
            } else {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Resolves any local LLM model tag (e.g. `qwen3:14b`, `deepseek-r1:8b`, `gemma3:27b`, `mistral:7b`, `llava:latest`, `gpt-oss:20b`)
/// to its official provider logo, falling back to the Ollama mark for custom/unknown tags.
struct ModelProviderIcon: View {
    let modelName: String
    var size: CGFloat = 28
    var active: Bool = false
    @Environment(\.colorScheme) private var scheme

    private enum Provider {
        case deepseek, qwen, gemma, meta, mistral, llava, openAI, microsoft, cohere, ollama

        static func detect(from raw: String) -> Provider {
            let lower = raw.lowercased()
            if lower.contains("deepseek") { return .deepseek }
            if lower.contains("qwen") || lower.hasPrefix("qwq") { return .qwen }
            if lower.contains("gemma") || lower.contains("gemini") { return .gemma }
            if lower.contains("llava") || lower.contains("bakllava") { return .llava }
            if lower.contains("llama") || lower.contains("meta") { return .meta }
            if lower.contains("mistral") || lower.contains("mixtral") || lower.contains("ministral")
                || lower.contains("codestral") || lower.contains("devstral") || lower.contains("pixtral") {
                return .mistral
            }
            if lower.hasPrefix("gpt") || lower.contains("openai") { return .openAI }
            if lower.hasPrefix("phi") || lower.contains("phi3") || lower.contains("phi4") { return .microsoft }
            if lower.contains("command-r") || lower.contains("cohere") || lower.hasPrefix("aya") { return .cohere }
            return .ollama
        }
    }

    private var resolvedImage: NSImage? {
        switch Provider.detect(from: modelName) {
        case .deepseek: return BrandAssets.deepseek
        case .qwen: return BrandAssets.qwen
        case .gemma: return BrandAssets.gemma
        case .meta: return BrandAssets.meta
        case .mistral: return BrandAssets.mistral
        case .llava: return BrandAssets.llava
        case .openAI: return scheme == .dark ? BrandAssets.openAIWhite : BrandAssets.openAIBlack
        case .microsoft: return BrandAssets.microsoft
        case .cohere: return BrandAssets.cohere
        case .ollama: return BrandAssets.ollama
        }
    }

    var body: some View {
        ZStack {
            if size >= 22 {
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .fill(active ? Theme.surface : (scheme == .dark ? Theme.surface.opacity(0.85) : Theme.card))
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                            .stroke(active ? Theme.borderStrong : Theme.border, lineWidth: 1)
                    )
            }

            if let img = resolvedImage ?? BrandAssets.ollama {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(
                        width: size >= 22 ? size * 0.64 : size * 0.92,
                        height: size >= 22 ? size * 0.64 : size * 0.92
                    )
            } else {
                Image(systemName: "cpu")
                    .font(.system(size: size * 0.52, weight: .medium))
                    .foregroundStyle(Theme.ink)
            }
        }
        .frame(width: size, height: size)
    }
}

enum ModelModality: String, CaseIterable, Hashable {
    case text = "Text"
    case textAndImage = "Text & Image"

    var icon: String {
        switch self {
        case .text: return "text.alignleft"
        case .textAndImage: return "photo.on.rectangle"
        }
    }
}

struct ModalityBadge: View {
    let modality: ModelModality

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: modality.icon)
                .font(.system(size: 9.5, weight: .medium))
            Text(modality.rawValue)
                .font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(modality == .textAndImage ? Theme.ink.opacity(0.82) : Theme.muted)
        .padding(.horizontal, 7.5)
        .padding(.vertical, 3)
        .background(Theme.surface, in: Capsule())
        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
        .lineLimit(1)
        .fixedSize()
    }
}

enum ModelFit: Equatable, Sendable {
    case recommended
    case great
    case lightweight
    case tight
    case heavy

    var label: String {
        switch self {
        case .recommended: return "Recommended"
        case .great: return "Great match"
        case .lightweight: return "Lightweight"
        case .tight: return "Tight fit"
        case .heavy: return "High memory"
        }
    }

    var color: Color {
        switch self {
        case .recommended: return Theme.obsidian
        case .great: return Theme.live
        case .lightweight: return Theme.pillBlue
        case .tight: return Theme.pillAmber
        case .heavy: return Theme.recordRed
        }
    }

    /// Sort priority so the Recommended and right-sized models float above under-sized or oversized models.
    var sortRank: Int {
        switch self {
        case .recommended: return 0
        case .great: return 1
        case .lightweight: return 2
        case .tight: return 3
        case .heavy: return 4
        }
    }
}

struct ModelFitBadge: View {
    let fit: ModelFit

    var body: some View {
        HStack(spacing: 4.5) {
            Image(systemName: iconName)
                .font(.system(size: 9.5, weight: .semibold))
            Text(fit.label)
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(fit == .recommended ? 0.1 : 0)
        }
        .foregroundStyle(foregroundColor)
        .padding(.horizontal, fit == .recommended ? 9 : 8.5)
        .padding(.vertical, 3.5)
        .background(backgroundColor, in: Capsule())
        .overlay(
            Capsule().stroke(borderColor, lineWidth: 1)
        )
        .shadow(
            color: fit == .recommended ? .black.opacity(0.14) : .clear,
            radius: 3,
            y: 1
        )
        .lineLimit(1)
        .fixedSize()
    }

    private var iconName: String {
        switch fit {
        case .recommended: return "bolt.fill"
        case .great: return "checkmark.circle.fill"
        case .lightweight: return "hare.fill"
        case .tight: return "exclamationmark.circle.fill"
        case .heavy: return "exclamationmark.triangle.fill"
        }
    }

    private var foregroundColor: Color {
        switch fit {
        case .recommended: return Theme.obsidianFg
        case .great: return Theme.pillGreen
        case .lightweight: return Theme.pillBlue
        case .tight: return Theme.pillAmber
        case .heavy: return Theme.recordRed
        }
    }

    private var backgroundColor: Color {
        switch fit {
        case .recommended: return Theme.obsidian
        case .great: return Theme.pillGreen.opacity(0.13)
        case .lightweight: return Theme.pillBlue.opacity(0.11)
        case .tight: return Theme.pillAmber.opacity(0.12)
        case .heavy: return Theme.recordRed.opacity(0.12)
        }
    }

    private var borderColor: Color {
        switch fit {
        case .recommended: return Theme.obsidianFg.opacity(0.12)
        case .great: return Theme.pillGreen.opacity(0.28)
        case .lightweight: return Theme.pillBlue.opacity(0.24)
        case .tight: return Theme.pillAmber.opacity(0.28)
        case .heavy: return Theme.recordRed.opacity(0.28)
        }
    }
}
