import Foundation

struct Project: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    var projectDescription: String
    var colorID: String?
    var icon: String?
    var vocabulary: [String]

    init(
        id: UUID,
        name: String,
        projectDescription: String = "",
        colorID: String? = nil,
        icon: String? = nil,
        vocabulary: [String] = []
    ) {
        self.id = id
        self.name = name
        self.projectDescription = projectDescription
        self.colorID = colorID
        self.icon = icon
        self.vocabulary = vocabulary
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case projectDescription = "description"
        case colorID
        case icon
        case vocabulary
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        projectDescription = try c.decodeIfPresent(String.self, forKey: .projectDescription) ?? ""
        colorID = try c.decodeIfPresent(String.self, forKey: .colorID)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        vocabulary = try c.decodeIfPresent([String].self, forKey: .vocabulary) ?? []
    }
}

struct NoteTable: Codable, Identifiable, Sendable {
    var id: UUID
    var title: String
    var headers: [String]
    var rows: [[String]]

    init(id: UUID = UUID(), title: String = "", headers: [String] = ["Column 1", "Column 2", "Column 3"], rows: [[String]] = [["", "", ""], ["", "", ""]]) {
        self.id = id
        self.title = title
        self.headers = headers
        self.rows = rows
    }

    func markdown() -> String {
        var out = [String]()
        if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.append("### " + title)
        }
        let cols = max(1, headers.count)
        let head = (0..<cols).map { i in
            let text = headers.indices.contains(i) ? headers[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return text.isEmpty ? "Col \(i + 1)" : text.replacingOccurrences(of: "|", with: "\\|")
        }
        out.append("| " + head.joined(separator: " | ") + " |")
        out.append("| " + Array(repeating: "---", count: cols).joined(separator: " | ") + " |")
        for row in rows {
            let cells = (0..<cols).map { i in
                (row.indices.contains(i) ? row[i] : "").replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
            }
            out.append("| " + cells.joined(separator: " | ") + " |")
        }
        return out.joined(separator: "\n")
    }
}

struct NoteCode: Codable, Identifiable, Sendable {
    var id: UUID
    var language: String
    var code: String

    init(id: UUID = UUID(), language: String = "auto", code: String = "") {
        self.id = id
        self.language = language
        self.code = code
    }

    var resolvedLanguage: String {
        let parsed = CodeLanguage.fromTag(language)
        let effective = parsed == .auto ? CodeLanguage.detect(code) : parsed
        return effective == .plain ? "" : effective.rawValue
    }

    func markdown() -> String {
        "```\(resolvedLanguage)\n\(code)\n```"
    }
}

enum NoteBlock: Codable, Identifiable, Sendable {
    case text(id: UUID, content: String)
    case table(NoteTable)
    case file(id: UUID, filename: String)
    case code(NoteCode)

    var id: UUID {
        switch self {
        case .text(let id, _): return id
        case .table(let t): return t.id
        case .file(let id, _): return id
        case .code(let c): return c.id
        }
    }

    var isText: Bool {
        if case .text = self { return true }
        return false
    }
}

struct MeetingDetails: Codable, Sendable {
    var title = ""
    var project: UUID?
    var writing = ""
    var tables: [NoteTable] = []
    var blocks: [NoteBlock] = [.text(id: UUID(), content: "")]

    init(title: String = "", project: UUID? = nil, writing: String = "", tables: [NoteTable] = [], blocks: [NoteBlock]? = nil) {
        self.title = title
        self.project = project
        self.writing = writing
        self.tables = tables
        if let blocks, !blocks.isEmpty {
            self.blocks = blocks
        } else {
            var initial: [NoteBlock] = [.text(id: UUID(), content: writing)]
            for t in tables { initial.append(.table(t)) }
            if !tables.isEmpty { initial.append(.text(id: UUID(), content: "")) }
            self.blocks = initial
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        project = try c.decodeIfPresent(UUID.self, forKey: .project)
        writing = try c.decodeIfPresent(String.self, forKey: .writing) ?? ""
        tables = try c.decodeIfPresent([NoteTable].self, forKey: .tables) ?? []
        if let decodedBlocks = try c.decodeIfPresent([NoteBlock].self, forKey: .blocks), !decodedBlocks.isEmpty {
            blocks = decodedBlocks
        } else {
            var migrated: [NoteBlock] = [.text(id: UUID(), content: writing)]
            for t in tables { migrated.append(.table(t)) }
            if !tables.isEmpty { migrated.append(.text(id: UUID(), content: "")) }
            blocks = migrated
        }
    }

    mutating func mergeAdjacentTextBlocks() {
        var merged = [NoteBlock]()
        for block in blocks {
            if case .text(_, let right) = block,
               let last = merged.last,
               case .text(let leftID, let left) = last {
                let combined: String
                if left.isEmpty { combined = right }
                else if right.isEmpty { combined = left }
                else { combined = left + "\n" + right }
                merged[merged.count - 1] = .text(id: leftID, content: combined)
            } else {
                merged.append(block)
            }
        }
        if !merged.isEmpty { blocks = merged }
    }

    mutating func syncDerived() {
        if blocks.isEmpty {
            blocks = [.text(id: UUID(), content: "")]
        }
        // Keep `writing` synced for search; clear legacy `tables` so `Meeting.json` avoids duplicating `.table` blocks
        writing = blocks.compactMap { block -> String? in
            if case .text(_, let text) = block { return text }
            return nil
        }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        tables = []
    }
}
