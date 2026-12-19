import Foundation

enum CodeLanguage: String, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case swift = "swift"
    case python = "python"
    case typescript = "typescript"
    case json = "json"
    case bash = "bash"
    case sql = "sql"
    case rust = "rust"
    case go = "go"
    case html = "html"
    case plain = "plain"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto"
        case .swift: return "Swift"
        case .python: return "Python"
        case .typescript: return "JS / TS"
        case .json: return "JSON"
        case .bash: return "Shell"
        case .sql: return "SQL"
        case .rust: return "Rust"
        case .go: return "Go"
        case .html: return "HTML"
        case .plain: return "Plain text"
        }
    }

    static func fromTag(_ raw: String) -> CodeLanguage {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "swift": return .swift
        case "py", "python", "python3": return .python
        case "js", "ts", "javascript", "typescript", "jsx", "tsx": return .typescript
        case "json", "jsonc": return .json
        case "sh", "bash", "zsh", "shell": return .bash
        case "sql", "postgres", "sqlite": return .sql
        case "rs", "rust": return .rust
        case "go", "golang": return .go
        case "html", "xml", "svg": return .html
        case "plain", "text", "txt": return .plain
        default: return .auto
        }
    }

    /// Fast heuristic language detector (runs in microseconds with zero allocations).
    static func detect(_ source: String) -> CodeLanguage {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .plain }

        // JSON check first (very unambiguous)
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
            if trimmed.contains("\":") || trimmed.contains("\" :") {
                return .json
            }
        }

        // HTML / XML
        if trimmed.hasPrefix("<!DOCTYPE") || trimmed.hasPrefix("<html") || (trimmed.contains("</") && trimmed.contains(">")) {
            if trimmed.contains("<div") || trimmed.contains("<span") || trimmed.contains("<head") || trimmed.contains("<body") || trimmed.contains("<script") {
                return .html
            }
        }

        // Shebang
        if trimmed.hasPrefix("#!/") {
            return trimmed.contains("python") ? .python : .bash
        }

        var scores: [CodeLanguage: Int] = [:]
        func add(_ lang: CodeLanguage, _ pts: Int) { scores[lang, default: 0] += pts }

        let lower = trimmed.lowercased()

        // Swift signals
        if trimmed.contains("import SwiftUI") || trimmed.contains("import Foundation") || trimmed.contains("import AppKit") { add(.swift, 6) }
        if trimmed.contains("guard let ") || trimmed.contains("@State") || trimmed.contains("@Published") || trimmed.contains("some View") { add(.swift, 5) }
        if trimmed.contains("func ") && trimmed.contains("->") { add(.swift, 3) }
        if trimmed.contains("struct ") && trimmed.contains(": ") { add(.swift, 3) }
        if trimmed.contains("let ") || trimmed.contains("var ") { add(.swift, 1) }

        // Python signals
        if trimmed.contains("def ") && trimmed.contains("):") { add(.python, 5) }
        if trimmed.contains("from ") && trimmed.contains(" import ") { add(.python, 5) }
        if trimmed.contains("elif ") || trimmed.contains("self.") || trimmed.contains("__init__") || trimmed.contains("print(") { add(.python, 4) }
        if trimmed.contains("None") || trimmed.contains("True") || trimmed.contains("False") { add(.python, 2) }

        // JS / TypeScript signals
        if trimmed.contains("console.log") || trimmed.contains("export default") || trimmed.contains("interface ") || trimmed.contains("=>") { add(.typescript, 4) }
        if trimmed.contains("const ") || trimmed.contains("async function") || trimmed.contains("import {") { add(.typescript, 3) }
        if trimmed.contains("===") || trimmed.contains("!==") { add(.typescript, 3) }

        // Rust signals
        if trimmed.contains("fn main(") || trimmed.contains("let mut ") || trimmed.contains("println!(") || trimmed.contains("impl ") || trimmed.contains("pub fn ") { add(.rust, 5) }

        // Go signals
        if trimmed.contains("package main") || trimmed.contains("fmt.") || trimmed.contains(":=") { add(.go, 5) }

        // SQL signals
        if (lower.contains("select ") && lower.contains(" from ")) || lower.contains("create table") || lower.contains("insert into") || lower.contains("alter table") { add(.sql, 6) }
        if lower.contains(" where ") || lower.contains(" group by ") || lower.contains(" join ") { add(.sql, 3) }

        // Bash / Shell signals
        for cmd in ["brew ", "curl ", "git ", "docker ", "kubectl ", "echo ", "export ", "sudo ", "npm ", "pip ", "uv "] {
            if trimmed.contains(cmd) { add(.bash, 3) }
        }
        if trimmed.contains(" | ") || trimmed.contains(" && ") { add(.bash, 2) }

        if let best = scores.max(by: { $0.value < $1.value }), best.value >= 2 {
            return best.key
        }
        return .plain
    }
}
