import Foundation

struct Passage: Codable, Identifiable, Equatable, Sendable {
    let source: String
    let seconds: Double
    let endSeconds: Double?
    let text: String
    var isVolatile: Bool

    private enum CodingKeys: String, CodingKey {
        case source
        case seconds
        case endSeconds
        case text
    }

    var id: String {
        let sMs = Int((seconds * 1000).rounded())
        if isVolatile {
            return "\(source)@volatile-\(sMs)"
        }
        let eMs = Int(((endSeconds ?? seconds) * 1000).rounded())
        return "\(source)@\(sMs)-\(eMs)-\(text.prefix(24))"
    }

    var stamp: String { String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60) }

    init(
        source: String,
        seconds: Double,
        endSeconds: Double? = nil,
        text: String,
        isVolatile: Bool = false
    ) {
        self.source = source
        self.seconds = seconds
        self.endSeconds = endSeconds
        self.text = text
        self.isVolatile = isVolatile
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.source = try container.decode(String.self, forKey: .source)
        self.seconds = try container.decode(Double.self, forKey: .seconds)
        self.endSeconds = try container.decodeIfPresent(Double.self, forKey: .endSeconds)
        self.text = try container.decode(String.self, forKey: .text)
        self.isVolatile = false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(source, forKey: .source)
        try container.encode(seconds, forKey: .seconds)
        try container.encodeIfPresent(endSeconds, forKey: .endSeconds)
        try container.encode(text, forKey: .text)
    }
}

enum MeetingTemplate: String, Codable, CaseIterable, Identifiable, Sendable {
    case general = "General"
    case engineering = "Engineering"
    case oneOnOne = "1:1"
    case brainstorm = "Brainstorm"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .general: return "text.quote"
        case .engineering: return "cpu"
        case .oneOnOne: return "person.2"
        case .brainstorm: return "lightbulb"
        }
    }

    var guidance: String {
        switch self {
        case .general:
            return "Produce a clear executive summary, concrete decisions with status, actionable follow-ups with owners and dates, unresolved open questions, and mentioned tools or references."
        case .engineering:
            return "Focus on architecture trade-offs, technical decisions (accepted vs proposed vs deferred), concrete engineering action items with owners, unresolved technical questions/risks, and exact stack/tooling/libraries mentioned."
        case .oneOnOne:
            return "Focus on key updates, feedback or growth topics, blockers, agreed commitments/action items with owners, and follow-up questions for the next 1:1."
        case .brainstorm:
            return "Focus on core product ideas, concepts explored, tentative directions (proposed decisions), next experiments or research action items, open questions, and inspiration/tools referenced."
        }
    }
}

enum DecisionStatus: String, Codable, CaseIterable, Sendable {
    case accepted = "accepted"
    case proposed = "proposed"
    case deferred = "deferred"

    var label: String {
        switch self {
        case .accepted: return "Accepted"
        case .proposed: return "Proposed"
        case .deferred: return "Deferred"
        }
    }
}

/// Focused document view modes selectable from the top toolbar switcher.
enum MeetingViewMode: String, CaseIterable, Identifiable, Sendable {
    case summary = "Summary"
    case emailFollowUp = "Email follow up"
    case actionItems = "Action items"
    case notes = "Notes"
    case transcript = "Transcript"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .summary: return "doc.text"
        case .emailFollowUp: return "envelope"
        case .actionItems: return "checklist"
        case .notes: return "square.and.pencil"
        case .transcript: return "waveform"
        }
    }

    var shortcutLabel: String {
        switch self {
        case .summary: return "⌘1"
        case .emailFollowUp: return "⌘2"
        case .actionItems: return "⌘3"
        case .notes: return "⌘4"
        case .transcript: return "⌘5"
        }
    }
}

enum EmailTone: String, Codable, CaseIterable, Identifiable, Sendable {
    case concise = "Concise"
    case friendly = "Friendly"
    case formal = "Formal"

    var id: String { rawValue }

    var guidance: String {
        switch self {
        case .concise:
            return "Write a tight, direct, scannable follow-up email with crisp bullets for decisions and next steps. Zero fluff."
        case .friendly:
            return "Write a warm, collaborative, natural follow-up email thanking participants and summarizing key takeaways and next steps clearly."
        case .formal:
            return "Write a polished, executive-ready follow-up email with structured summary, confirmed decisions, and assigned action items."
        }
    }
}

struct CustomTemplate: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var icon: String
    var guidance: String

    init(id: UUID = UUID(), name: String, icon: String = "doc.text", guidance: String) {
        self.id = id
        self.name = name
        self.icon = icon
        self.guidance = guidance
    }

    static let availableIcons: [String] = [
        "doc.text", "bolt.fill", "briefcase", "person.3", "megaphone", "wrench.and.screwdriver", "chart.bar", "book"
    ]
}

