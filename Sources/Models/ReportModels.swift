import Foundation

struct MeetingDecision: Codable, Identifiable, Sendable {
    var id: UUID
    var title: String
    var status: DecisionStatus
    var rationale: String
    var quote: String
    var passage: Int?

    init(
        id: UUID = UUID(),
        title: String,
        status: DecisionStatus = .proposed,
        rationale: String = "",
        quote: String = "",
        passage: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.rationale = rationale
        self.quote = quote
        self.passage = passage
    }

    enum CodingKeys: String, CodingKey { case id, title, status, rationale, quote, passage }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decode(String.self, forKey: .title)
        let rawStatus = (try c.decodeIfPresent(String.self, forKey: .status) ?? "proposed").lowercased()
        status = DecisionStatus(rawValue: rawStatus) ?? .proposed
        rationale = try c.decodeIfPresent(String.self, forKey: .rationale) ?? ""
        quote = try c.decodeIfPresent(String.self, forKey: .quote) ?? ""
        passage = try c.decodeIfPresent(Int.self, forKey: .passage)
    }
}

struct ActionItem: Codable, Identifiable, Sendable {
    var id: UUID
    var task: String
    var owner: String
    var dueDate: String
    var completed: Bool
    var quote: String
    var passage: Int?

    init(
        id: UUID = UUID(),
        task: String,
        owner: String = "",
        dueDate: String = "",
        completed: Bool = false,
        quote: String = "",
        passage: Int? = nil
    ) {
        self.id = id
        self.task = task
        self.owner = owner
        self.dueDate = dueDate
        self.completed = completed
        self.quote = quote
        self.passage = passage
    }

    enum CodingKeys: String, CodingKey { case id, task, owner, dueDate, completed, quote, passage }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        task = try c.decode(String.self, forKey: .task)
        owner = try c.decodeIfPresent(String.self, forKey: .owner) ?? ""
        dueDate = try c.decodeIfPresent(String.self, forKey: .dueDate) ?? ""
        completed = try c.decodeIfPresent(Bool.self, forKey: .completed) ?? false
        quote = try c.decodeIfPresent(String.self, forKey: .quote) ?? ""
        passage = try c.decodeIfPresent(Int.self, forKey: .passage)
    }
}

struct OpenQuestion: Codable, Identifiable, Sendable {
    var id: UUID
    var question: String
    var context: String
    var passage: Int?

    init(id: UUID = UUID(), question: String, context: String = "", passage: Int? = nil) {
        self.id = id
        self.question = question
        self.context = context
        self.passage = passage
    }

    enum CodingKeys: String, CodingKey { case id, question, context, passage }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        question = try c.decode(String.self, forKey: .question)
        context = try c.decodeIfPresent(String.self, forKey: .context) ?? ""
        passage = try c.decodeIfPresent(Int.self, forKey: .passage)
    }
}

struct FollowUpEmail: Codable, Equatable, Sendable {
    var subject: String
    var body: String
    var tone: EmailTone
    var generatedAt: Date

    init(
        subject: String = "",
        body: String = "",
        tone: EmailTone = .concise,
        generatedAt: Date = .now
    ) {
        self.subject = subject
        self.body = body
        self.tone = tone
        self.generatedAt = generatedAt
    }

    var isEmpty: Bool {
        subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    enum CodingKeys: String, CodingKey { case subject, body, tone, generatedAt }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        tone = try c.decodeIfPresent(EmailTone.self, forKey: .tone) ?? .concise
        generatedAt = try c.decodeIfPresent(Date.self, forKey: .generatedAt) ?? .now
    }
}

struct MeetingReport: Codable, Sendable {
    var suggestedTitle: String
    var summary: String
    var decisions: [MeetingDecision]
    var actionItems: [ActionItem]
    var openQuestions: [OpenQuestion]
    var references: [String]
    var template: MeetingTemplate
    var customTemplateName: String?
    var followUpEmail: FollowUpEmail?

    init(
        suggestedTitle: String = "",
        summary: String = "",
        decisions: [MeetingDecision] = [],
        actionItems: [ActionItem] = [],
        openQuestions: [OpenQuestion] = [],
        references: [String] = [],
        template: MeetingTemplate = .general,
        customTemplateName: String? = nil,
        followUpEmail: FollowUpEmail? = nil
    ) {
        self.suggestedTitle = suggestedTitle
        self.summary = summary
        self.decisions = decisions
        self.actionItems = actionItems
        self.openQuestions = openQuestions
        self.references = references
        self.template = template
        self.customTemplateName = customTemplateName
        self.followUpEmail = followUpEmail
    }

    var displayTemplateName: String {
        if let custom = customTemplateName, !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return custom
        }
        return template.rawValue
    }

    var isEmpty: Bool {
        summary.isEmpty && decisions.isEmpty && actionItems.isEmpty && openQuestions.isEmpty && references.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case suggestedTitle, summary, decisions, actionItems, openQuestions, references, template, customTemplateName, followUpEmail
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        suggestedTitle = try c.decodeIfPresent(String.self, forKey: .suggestedTitle) ?? ""
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        decisions = try c.decodeIfPresent([MeetingDecision].self, forKey: .decisions) ?? []
        actionItems = try c.decodeIfPresent([ActionItem].self, forKey: .actionItems) ?? []
        openQuestions = try c.decodeIfPresent([OpenQuestion].self, forKey: .openQuestions) ?? []
        references = try c.decodeIfPresent([String].self, forKey: .references) ?? []
        template = try c.decodeIfPresent(MeetingTemplate.self, forKey: .template) ?? .general
        customTemplateName = try c.decodeIfPresent(String.self, forKey: .customTemplateName)
        followUpEmail = try c.decodeIfPresent(FollowUpEmail.self, forKey: .followUpEmail)
    }
}

struct ChatTurn: Identifiable, Codable, Sendable {
    let id: UUID
    let question: String
    var text: String
    var citations: [Int]
    var images: [String]
    var pendingStatus: String?
    var isError: Bool

    enum CodingKeys: String, CodingKey {
        case id, question, text, citations, images
    }

    init(
        id: UUID = UUID(),
        question: String,
        text: String = "",
        citations: [Int] = [],
        images: [String] = [],
        pendingStatus: String? = nil,
        isError: Bool = false
    ) {
        self.id = id
        self.question = question
        self.text = text
        self.citations = citations
        self.images = images
        self.pendingStatus = pendingStatus
        self.isError = isError
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        question = try c.decode(String.self, forKey: .question)
        text = try c.decode(String.self, forKey: .text)
        citations = try c.decodeIfPresent([Int].self, forKey: .citations) ?? []
        images = try c.decodeIfPresent([String].self, forKey: .images) ?? []
        pendingStatus = nil
        isError = false
    }
}
