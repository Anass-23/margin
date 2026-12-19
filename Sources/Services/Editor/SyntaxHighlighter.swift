import AppKit
import SwiftUI

/// Precompiled, zero-dependency syntax highlighter following Xcode's Light/Dark color tokens.
enum SyntaxHighlighter {
    private static let stringRegex = try! NSRegularExpression(pattern: #"("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')"#)
    private static let numberRegex = try! NSRegularExpression(pattern: #"\b\d+(?:\.\d+)?\b"#)
    private static let typeRegex = try! NSRegularExpression(pattern: #"\b[A-Z][A-Za-z0-9_]*\b"#)
    private static let attrRegex = try! NSRegularExpression(pattern: #"@[A-Za-z_][A-Za-z0-9_]*"#)
    private static let slashCommentRegex = try! NSRegularExpression(pattern: #"//[^\n]*|/\*[\s\S]*?\*/"#)
    private static let hashCommentRegex = try! NSRegularExpression(pattern: #"#[^\n]*"#)
    private static let sqlCommentRegex = try! NSRegularExpression(pattern: #"--[^\n]*"#)
    private static let jsonKeyRegex = try! NSRegularExpression(pattern: #""(?:\\.|[^"\\])*"(?=\s*:)"#)
    private static let htmlTagRegex = try! NSRegularExpression(pattern: #"</?[A-Za-z][A-Za-z0-9-]*"#)

    private static let keywordRegexes: [CodeLanguage: NSRegularExpression] = {
        let map: [CodeLanguage: [String]] = [
            .swift: ["import", "struct", "class", "enum", "actor", "protocol", "extension", "func", "var", "let", "if", "else", "guard", "switch", "case", "default", "for", "while", "in", "return", "throw", "throws", "try", "catch", "async", "await", "private", "public", "internal", "static", "final", "mutating", "defer", "init", "self", "Self", "nil", "true", "false", "some", "any", "where", "weak", "typealias"],
            .python: ["import", "from", "as", "def", "class", "return", "if", "elif", "else", "for", "while", "in", "try", "except", "finally", "with", "yield", "lambda", "pass", "break", "continue", "async", "await", "None", "True", "False", "and", "or", "not", "is", "raise", "global", "nonlocal"],
            .typescript: ["import", "export", "default", "from", "const", "let", "var", "function", "return", "if", "else", "switch", "case", "for", "while", "of", "in", "async", "await", "try", "catch", "finally", "throw", "new", "class", "interface", "type", "enum", "extends", "implements", "public", "private", "readonly", "null", "undefined", "true", "false", "this"],
            .json: ["true", "false", "null"],
            .bash: ["if", "then", "else", "elif", "fi", "for", "do", "done", "while", "case", "esac", "export", "local", "echo", "cd", "set", "return", "exit", "true", "false"],
            .sql: ["SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE", "CREATE", "TABLE", "ALTER", "DROP", "JOIN", "LEFT", "RIGHT", "INNER", "ON", "GROUP", "BY", "ORDER", "LIMIT", "AS", "AND", "OR", "NOT", "NULL", "PRIMARY", "KEY", "INDEX", "DISTINCT", "COUNT", "HAVING"],
            .rust: ["fn", "let", "mut", "pub", "struct", "enum", "impl", "trait", "for", "in", "if", "else", "match", "loop", "while", "return", "use", "mod", "crate", "self", "Self", "async", "await", "where", "const", "static", "true", "false", "Some", "None", "Ok", "Err"],
            .go: ["package", "import", "func", "var", "const", "type", "struct", "interface", "map", "chan", "if", "else", "switch", "case", "default", "for", "range", "return", "go", "defer", "select", "nil", "true", "false"],
            .html: ["DOCTYPE", "html", "head", "body", "div", "span", "script", "style", "meta", "link"],
        ]
        var result = [CodeLanguage: NSRegularExpression]()
        for (lang, words) in map {
            let pattern = "\\b(" + words.joined(separator: "|") + ")\\b"
            let options: NSRegularExpression.Options = (lang == .sql) ? [.caseInsensitive] : []
            if let rx = try? NSRegularExpression(pattern: pattern, options: options) {
                result[lang] = rx
            }
        }
        return result
    }()

    struct Palette {
        let base: NSColor
        let keyword: NSColor
        let type: NSColor
        let string: NSColor
        let number: NSColor
        let comment: NSColor
        let attribute: NSColor

        static func forScheme(_ scheme: ColorScheme) -> Palette {
            if scheme == .dark {
                return Palette(
                    base: NSColor(calibratedRed: 0.90, green: 0.90, blue: 0.92, alpha: 1),
                    keyword: NSColor(calibratedRed: 0.99, green: 0.42, blue: 0.64, alpha: 1),
                    type: NSColor(calibratedRed: 0.43, green: 0.85, blue: 0.86, alpha: 1),
                    string: NSColor(calibratedRed: 0.99, green: 0.51, blue: 0.44, alpha: 1),
                    number: NSColor(calibratedRed: 0.82, green: 0.75, blue: 0.41, alpha: 1),
                    comment: NSColor(calibratedRed: 0.49, green: 0.54, blue: 0.58, alpha: 1),
                    attribute: NSColor(calibratedRed: 0.75, green: 0.58, blue: 0.98, alpha: 1)
                )
            } else {
                return Palette(
                    base: NSColor(calibratedRed: 0.13, green: 0.13, blue: 0.14, alpha: 1),
                    keyword: NSColor(calibratedRed: 0.68, green: 0.14, blue: 0.54, alpha: 1),
                    type: NSColor(calibratedRed: 0.07, green: 0.45, blue: 0.55, alpha: 1),
                    string: NSColor(calibratedRed: 0.77, green: 0.10, blue: 0.09, alpha: 1),
                    number: NSColor(calibratedRed: 0.11, green: 0.25, blue: 0.81, alpha: 1),
                    comment: NSColor(calibratedRed: 0.42, green: 0.47, blue: 0.52, alpha: 1),
                    attribute: NSColor(calibratedRed: 0.44, green: 0.26, blue: 0.66, alpha: 1)
                )
            }
        }
    }

    static func highlight(_ storage: NSTextStorage, language: CodeLanguage, scheme: ColorScheme) {
        let str = storage.string
        let full = NSRange(location: 0, length: (str as NSString).length)
        guard full.length > 0 else { return }

        let pal = Palette.forScheme(scheme)
        let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        let boldFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4

        storage.beginEditing()
        storage.setAttributes([.font: font, .foregroundColor: pal.base, .paragraphStyle: para], range: full)

        guard language != .plain else {
            storage.endEditing()
            return
        }

        // Types & Attributes
        if [.swift, .typescript, .rust, .go, .python].contains(language) {
            for m in typeRegex.matches(in: str, range: full) {
                storage.addAttribute(.foregroundColor, value: pal.type, range: m.range)
            }
            for m in attrRegex.matches(in: str, range: full) {
                storage.addAttribute(.foregroundColor, value: pal.attribute, range: m.range)
            }
        }

        // HTML tags
        if language == .html {
            for m in htmlTagRegex.matches(in: str, range: full) {
                storage.addAttribute(.foregroundColor, value: pal.keyword, range: m.range)
            }
        }

        // Numbers
        for m in numberRegex.matches(in: str, range: full) {
            storage.addAttribute(.foregroundColor, value: pal.number, range: m.range)
        }

        // Keywords
        if let kwRx = keywordRegexes[language] {
            for m in kwRx.matches(in: str, range: full) {
                storage.addAttributes([.foregroundColor: pal.keyword, .font: boldFont], range: m.range)
            }
        }

        // Strings (override keywords inside strings)
        for m in stringRegex.matches(in: str, range: full) {
            storage.addAttributes([.foregroundColor: pal.string, .font: font], range: m.range)
        }

        // JSON keys
        if language == .json {
            for m in jsonKeyRegex.matches(in: str, range: full) {
                storage.addAttributes([.foregroundColor: pal.type, .font: font], range: m.range)
            }
        }

        // Comments (highest precedence)
        let commentRx: NSRegularExpression? = switch language {
        case .python, .bash: hashCommentRegex
        case .sql: sqlCommentRegex
        case .swift, .typescript, .rust, .go: slashCommentRegex
        default: nil
        }
        if let commentRx {
            for m in commentRx.matches(in: str, range: full) {
                storage.addAttributes([.foregroundColor: pal.comment, .font: font], range: m.range)
            }
        }

        storage.endEditing()
    }

    static func attributedString(for code: String, language: CodeLanguage, scheme: ColorScheme) -> AttributedString {
        let storage = NSTextStorage(string: code)
        highlight(storage, language: language, scheme: scheme)
        return (try? AttributedString(storage, including: \.appKit)) ?? AttributedString(code)
    }
}
