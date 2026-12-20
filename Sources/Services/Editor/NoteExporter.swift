import Foundation

/// Pure value-type Markdown exporter for meeting notes, briefs, Q&A, and transcripts.
@MainActor
enum NoteExporter {
    nonisolated static func isImageFilename(_ filename: String) -> Bool {
        let ext = (filename as NSString).pathExtension.lowercased()
        return ["png", "jpg", "jpeg", "heic", "webp", "gif", "tiff", "bmp"].contains(ext)
    }

    nonisolated static func isPDFFilename(_ filename: String) -> Bool {
        (filename as NSString).pathExtension.lowercased() == "pdf"
    }

    static func markdown(
        draft: MeetingDetails,
        title: String,
        date: Date,
        report: MeetingReport?,
        unplacedAttachments: [String],
        answers: [ChatTurn],
        passages: [Passage],
        includeTranscript: Bool = true,
        isImage: (String) -> Bool = NoteExporter.isImageFilename
    ) -> String {
        let resolvedTitle = draft.title.isEmpty ? (title.isEmpty ? "Untitled meeting" : title) : draft.title
        var lines = ["# " + resolvedTitle]
        let stamp = date.formatted(date: .abbreviated, time: .shortened)
        lines.append("_" + stamp + "_")

        let hasBlockContent = draft.blocks.contains { block in
            switch block {
            case .text(_, let t): return !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .table, .file, .code: return true
            }
        }
        if hasBlockContent {
            lines.append("\n## Your notes\n")
            for block in draft.blocks {
                switch block {
                case .text(_, let t):
                    let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { lines.append(trimmed + "\n") }
                case .table(let table):
                    lines.append(table.markdown() + "\n")
                case .code(let snippet):
                    if !snippet.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        lines.append(snippet.markdown() + "\n")
                    }
                case .file(_, let file):
                    if isImage(file) {
                        lines.append("![\(file)](Attachments/\(file))\n")
                    } else {
                        lines.append("- [\(file)](Attachments/\(file))\n")
                    }
                }
            }
        }

        if let report, !report.isEmpty {
            lines.append("\n## Meeting brief (\(report.template.rawValue))\n")
            if !report.summary.isEmpty {
                lines.append(report.summary + "\n")
            }
            if !report.decisions.isEmpty {
                lines.append("\n### Decisions\n")
                for d in report.decisions {
                    let ref = includeTranscript ? (d.passage.flatMap { passages.indices.contains($0) ? " (`\(passages[$0].source) · \(passages[$0].stamp)`)" : nil } ?? "") : ""
                    let why = d.rationale.isEmpty ? "" : ": \(d.rationale)"
                    lines.append("- **[\(d.status.label)]** \(d.title)\(why)\(ref)")
                }
            }
            if !report.actionItems.isEmpty {
                lines.append("\n### Action items\n")
                for a in report.actionItems {
                    let box = a.completed ? "[x]" : "[ ]"
                    var meta = [String]()
                    if !a.owner.isEmpty { meta.append(a.owner) }
                    if !a.dueDate.isEmpty { meta.append("due \(a.dueDate)") }
                    let metaStr = meta.isEmpty ? "" : " _(\(meta.joined(separator: " · ")))_"
                    let ref = includeTranscript ? (a.passage.flatMap { passages.indices.contains($0) ? " (`\(passages[$0].source) · \(passages[$0].stamp)`)" : nil } ?? "") : ""
                    lines.append("- \(box) \(a.task)\(metaStr)\(ref)")
                }
            }
            if !report.openQuestions.isEmpty {
                lines.append("\n### Open questions\n")
                for q in report.openQuestions {
                    let ctx = q.context.isEmpty ? "" : ": \(q.context)"
                    lines.append("- \(q.question)\(ctx)")
                }
            }
            if !report.references.isEmpty {
                lines.append("\n### Tools & references\n")
                lines.append(report.references.map { "`\($0)`" }.joined(separator: " · "))
            }
        }

        if !unplacedAttachments.isEmpty {
            lines.append("\n## Attachments\n")
            for file in unplacedAttachments {
                if isImage(file) {
                    lines.append("![\(file)](Attachments/\(file))")
                } else {
                    lines.append("- [\(file)](Attachments/\(file))")
                }
            }
        }

        let completedAnswers = answers.filter { $0.pendingStatus == nil && !$0.isError }
        if !completedAnswers.isEmpty {
            lines.append("\n## AI Q&A\n")
            for item in completedAnswers {
                lines.append("### \(item.question)\n")
                lines.append(item.text + "\n")
            }
        }

        if includeTranscript, !passages.isEmpty {
            lines.append("\n## Transcript\n")
            for p in passages {
                lines.append("**\(p.source) · \(p.stamp)**\n\(p.text)\n")
            }
        }

        return lines.joined(separator: "\n")
    }
}
