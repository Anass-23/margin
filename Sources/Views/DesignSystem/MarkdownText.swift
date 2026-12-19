import SwiftUI

/// Lightweight native Markdown renderer supporting headings, bullets, numbered lists, interactive checklists, blockquotes, dividers, bold, italics, and inline code.
struct MarkdownText: View {
    let raw: String
    var fontSize: CGFloat = 14
    var isError: Bool = false
    var onToggleChecklist: ((Int) -> Void)? = nil

    init(_ raw: String, fontSize: CGFloat = 14, isError: Bool = false, onToggleChecklist: ((Int) -> Void)? = nil) {
        self.raw = raw
        self.fontSize = fontSize
        self.isError = isError
        self.onToggleChecklist = onToggleChecklist
    }

    private enum Segment: Identifiable {
        case line(index: Int, text: String)
        case code(id: Int, language: String, body: String)
        var id: Int {
            switch self {
            case .line(let i, _): return i
            case .code(let id, _, _): return id
            }
        }
    }

    private func parseSegments() -> [Segment] {
        let lines = raw.components(separatedBy: .newlines)
        var out = [Segment]()
        var i = 0
        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                let startID = i
                var body = [String]()
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    body.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 } // skip closing ```
                out.append(.code(id: startID, language: lang, body: body.joined(separator: "\n")))
            } else {
                out.append(.line(index: i, text: lines[i]))
                i += 1
            }
        }
        return out
    }

    var body: some View {
        let segments = parseSegments()
        VStack(alignment: .leading, spacing: 7) {
            ForEach(segments) { seg in
                switch seg {
                case .code(_, let lang, let body):
                    ReadOnlyCodeCard(code: body, languageTag: lang.isEmpty ? "auto" : lang)
                        .padding(.vertical, 2)
                case .line(let lineIdx, let line):
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.isEmpty {
                        Spacer().frame(height: 3)
                    } else if trimmed == "---" || trimmed == "***" {
                        Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, 4)
                    } else if trimmed.hasPrefix("### ") {
                        inlineText(String(trimmed.dropFirst(4)))
                            .font(.system(size: fontSize + 1, weight: .semibold))
                            .padding(.top, 4)
                    } else if trimmed.hasPrefix("## ") {
                        inlineText(String(trimmed.dropFirst(3)))
                            .font(.system(size: fontSize + 3, weight: .semibold))
                            .padding(.top, 6)
                    } else if trimmed.hasPrefix("# ") {
                        inlineText(String(trimmed.dropFirst(2)))
                            .font(.system(size: fontSize + 6, weight: .bold))
                            .padding(.top, 8)
                    } else if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
                        let checked = trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ")
                        HStack(alignment: .top, spacing: 8) {
                            Button {
                                onToggleChecklist?(lineIdx)
                            } label: {
                                Image(systemName: checked ? "checkmark.square.fill" : "square")
                                    .font(.system(size: fontSize, weight: .medium))
                                    .foregroundStyle(checked ? Theme.live : Theme.muted)
                            }
                            .buttonStyle(.plain)
                            .disabled(onToggleChecklist == nil)
                            .padding(.top, 1)

                            inlineText(String(trimmed.dropFirst(6)))
                                .font(.system(size: fontSize))
                                .strikethrough(checked, color: Theme.subtle)
                                .foregroundStyle(checked ? Theme.subtle : Theme.ink.opacity(0.94))
                                .lineSpacing(4)
                        }
                    } else if trimmed.hasPrefix("> ") {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Theme.borderStrong)
                                .frame(width: 3)
                            inlineText(String(trimmed.dropFirst(2)))
                                .font(.system(size: fontSize))
                                .italic()
                                .foregroundStyle(Theme.muted)
                                .lineSpacing(4)
                        }
                        .padding(.vertical, 2)
                    } else if let match = trimmed.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                        let prefix = String(trimmed[match]).trimmingCharacters(in: .whitespaces)
                        let body = String(trimmed[match.upperBound...])
                        HStack(alignment: .top, spacing: 7) {
                            Text(prefix)
                                .font(.system(size: fontSize, weight: .medium))
                                .foregroundStyle(Theme.muted)
                                .monospacedDigit()
                            inlineText(body)
                                .font(.system(size: fontSize))
                                .lineSpacing(4)
                        }
                    } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                        HStack(alignment: .top, spacing: 7) {
                            Text("•")
                                .font(.system(size: fontSize, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                            inlineText(String(trimmed.dropFirst(2)))
                                .font(.system(size: fontSize))
                                .lineSpacing(4)
                        }
                    } else {
                        inlineText(trimmed)
                            .font(.system(size: fontSize))
                            .lineSpacing(4)
                    }
                }
            }
        }
        .foregroundStyle(isError ? Theme.recordRed : Theme.ink.opacity(0.94))
        .textSelection(.enabled)
    }

    private func inlineText(_ text: String) -> Text {
        if let attr = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attr)
        }
        return Text(text)
    }
}

/// Compact source citations row showing top 3 chips + expandable "+N sources" pill.
struct CompactCitationsView: View {
    let citations: [Int]
    let passages: [Passage]
    let playingPassageID: String?
    var compactPrefix: Bool = true
    let onTogglePlay: (Passage) -> Void

    @State private var expanded = false

    private let previewLimit = 3

    var body: some View {
        let valid = citations.filter { passages.indices.contains($0) }
        let visible = expanded ? valid : Array(valid.prefix(previewLimit))
        let hiddenCount = max(0, valid.count - previewLimit)

        FlowLayout(spacing: 5) {
            ForEach(visible, id: \.self) { idx in
                let p = passages[idx]
                let isPlaying = playingPassageID == p.id
                Button { onTogglePlay(p) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                            .font(.system(size: 8))
                        Text(compactPrefix ? "\(p.source == "Microphone" ? "Mic" : p.source) · \(p.stamp)" : p.stamp)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                    }
                    .foregroundStyle(isPlaying ? Theme.obsidianFg : Theme.muted)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(isPlaying ? Theme.obsidian : Theme.surface, in: Capsule())
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("\(p.source) · \(p.stamp): \(p.text)")
            }

            if hiddenCount > 0 {
                Button { expanded.toggle() } label: {
                    Text(expanded ? "Less" : "+\(hiddenCount) more")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 4)
                        .background(Theme.surface, in: Capsule())
                        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
