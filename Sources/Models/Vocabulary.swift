import Foundation

/// Composes domain vocabulary, acronyms, and proper nouns from project settings, global settings,
/// and inline backticked note terms into bounded prompts for Whisper and Ollama.
enum VocabularyPromptBuilder: Sendable {
    static let globalStorageKey = "globalVocabularyText"
    static let defaultMaxWhisperCharacters = 640

    static var globalTerms: [String] {
        parse(UserDefaults.standard.string(forKey: globalStorageKey) ?? "")
    }

    /// Splits comma- or newline-separated vocabulary text into trimmed, case-insensitively deduplicated terms.
    static func parse(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",\n\r")
        var seen = Set<String>()
        var result = [String]()
        for part in raw.components(separatedBy: separators) {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    static func serialize(_ terms: [String]) -> String {
        deduplicate(terms).joined(separator: ", ")
    }

    /// Deduplicates terms case-insensitively while preserving the first-seen casing and order.
    static func deduplicate(_ terms: [String]) -> [String] {
        var seen = Set<String>()
        var result = [String]()
        for raw in terms {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    /// Extracts short inline `` `code` `` terms (2 to 36 chars, max 3 words) from user notes,
    /// skipping fenced code blocks so only intentional acronyms, APIs, and identifiers are captured.
    static func extractBacktickedTerms(from notes: String) -> [String] {
        guard notes.contains("`") else { return [] }

        // Strip triple-backtick fenced blocks first so multi-line code snippets are ignored.
        var stripped = ""
        var index = notes.startIndex
        var inFence = false
        while index < notes.endIndex {
            if notes[index...].hasPrefix("```") {
                inFence.toggle()
                index = notes.index(index, offsetBy: 3)
                continue
            }
            if !inFence {
                stripped.append(notes[index])
            }
            index = notes.index(after: index)
        }

        var extracted = [String]()
        var cursor = stripped.startIndex
        while cursor < stripped.endIndex {
            guard let open = stripped[cursor...].firstIndex(of: "`") else { break }
            let contentStart = stripped.index(after: open)
            guard contentStart < stripped.endIndex,
                  let close = stripped[contentStart...].firstIndex(of: "`") else { break }
            let rawToken = String(stripped[contentStart..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
            cursor = stripped.index(after: close)

            guard rawToken.count >= 2,
                  rawToken.count <= 36,
                  !rawToken.contains("\n"),
                  !rawToken.contains("\r") else { continue }
            let words = rawToken.split(whereSeparator: { $0.isWhitespace })
            guard !words.isEmpty, words.count <= 3 else { continue }
            extracted.append(rawToken)
        }
        return deduplicate(extracted)
    }

    /// Merges project vocabulary, global personal vocabulary, and optional backticked note terms
    /// with project terms prioritized first.
    static func merge(project: [String], global: [String], notes: String = "") -> [String] {
        let noteTerms = extractBacktickedTerms(from: notes)
        return deduplicate(project + global + noteTerms)
    }

    /// Builds a compact Whisper `initial_prompt` safely bounded inside Whisper's 224-token prompt window.
    static func whisperInitialPrompt(
        project: [String],
        global: [String],
        meetingTitle: String,
        notes: String = "",
        maxCharacters: Int = defaultMaxWhisperCharacters
    ) -> String {
        var candidates = merge(project: project, global: global, notes: notes)
        let trimmedTitle = meetingTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty,
           trimmedTitle.caseInsensitiveCompare("Untitled meeting") != .orderedSame,
           !trimmedTitle.hasPrefix("Meeting · ") {
            candidates.append(trimmedTitle)
        }
        candidates = deduplicate(candidates)
        guard !candidates.isEmpty, maxCharacters > 0 else { return "" }

        var prompt = ""
        for term in candidates {
            let piece = prompt.isEmpty ? term : ", " + term
            if prompt.count + piece.count > maxCharacters {
                if prompt.isEmpty {
                    return String(term.prefix(maxCharacters))
                }
                break
            }
            prompt.append(piece)
        }
        return prompt
    }

    /// Combines static domain vocabulary with rolling live speech context without exceeding Whisper's prompt budget.
    static func combineLivePrompt(
        initialPrompt: String,
        contextTail: String,
        maxCharacters: Int = defaultMaxWhisperCharacters
    ) -> String {
        let trimmedInit = initialPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTail = contextTail.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedInit.isEmpty { return String(trimmedTail.suffix(maxCharacters)) }
        if trimmedTail.isEmpty { return String(trimmedInit.prefix(maxCharacters)) }

        let separator = ". "
        let availableForTail = maxCharacters - trimmedInit.count - separator.count
        if availableForTail <= 12 {
            return String(trimmedInit.prefix(maxCharacters))
        }
        return trimmedInit + separator + String(trimmedTail.suffix(availableForTail))
    }

    /// Builds a spelling reference block for Ollama prompts so summaries, emails, and Q&A use exact spellings.
    static func ollamaGlossarySection(terms: [String]) -> String? {
        let clean = deduplicate(terms)
        guard !clean.isEmpty else { return nil }
        return "Key vocabulary and exact spellings (use these exact spellings when relevant): " + clean.joined(separator: ", ")
    }

    /// Builds a concise project background block for Ollama prompts when the project has a description.
    static func ollamaProjectContextSection(projectName: String?, projectDescription: String?) -> String? {
        let trimmedDescription = (projectDescription ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDescription.isEmpty else { return nil }
        let trimmedName = (projectName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            return "Project context: " + trimmedDescription
        }
        return "Project context (\(trimmedName)): " + trimmedDescription
    }
}
