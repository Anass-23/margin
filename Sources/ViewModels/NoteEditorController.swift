import AppKit
import Observation

enum NoteFormatAction {
    case h1, h2, bold, italic, code, bullet, numbered, checklist, quote, divider
}

@MainActor
@Observable
final class NoteEditorController {
    @ObservationIgnored weak var textView: NSTextView?

    var currentCursorOffset: Int? {
        textView?.selectedRange().location
    }

    func apply(_ action: NoteFormatAction) {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
        switch action {
        case .bold: toggleInline(tv, marker: "**", placeholder: "bold")
        case .italic: toggleInline(tv, marker: "*", placeholder: "italic")
        case .code: toggleInline(tv, marker: "`", placeholder: "code")
        case .h1: toggleLinePrefix(tv, prefix: "# ")
        case .h2: toggleLinePrefix(tv, prefix: "## ")
        case .bullet: toggleLinePrefix(tv, prefix: "- ")
        case .checklist: toggleLinePrefix(tv, prefix: "- [ ] ")
        case .quote: toggleLinePrefix(tv, prefix: "> ")
        case .numbered: toggleNumberedList(tv)
        case .divider: insertBlock(tv, "\n---\n")
        }
    }

    private func toggleInline(_ tv: NSTextView, marker: String, placeholder: String) {
        let ns = tv.string as NSString
        let range = tv.selectedRange()
        let mLen = (marker as NSString).length

        if range.length > 0 {
            let selected = ns.substring(with: range)
            if selected.hasPrefix(marker) && selected.hasSuffix(marker) && selected.count >= marker.count * 2 {
                let inner = String(selected.dropFirst(marker.count).dropLast(marker.count))
                replace(tv, range: range, with: inner, select: NSRange(location: range.location, length: (inner as NSString).length))
                return
            }
            if range.location >= mLen && range.location + range.length + mLen <= ns.length {
                let outer = NSRange(location: range.location - mLen, length: range.length + mLen * 2)
                let outerText = ns.substring(with: outer)
                if outerText.hasPrefix(marker) && outerText.hasSuffix(marker) {
                    replace(tv, range: outer, with: selected, select: NSRange(location: outer.location, length: (selected as NSString).length))
                    return
                }
            }
            let wrapped = marker + selected + marker
            replace(tv, range: range, with: wrapped, select: NSRange(location: range.location + mLen, length: (selected as NSString).length))
        } else {
            let inserted = marker + placeholder + marker
            replace(tv, range: range, with: inserted, select: NSRange(location: range.location + mLen, length: (placeholder as NSString).length))
        }
    }

    private static let knownLinePrefixes = ["### ", "## ", "# ", "- [ ] ", "- [x] ", "- [X] ", "- ", "* ", "> "]

    private func toggleLinePrefix(_ tv: NSTextView, prefix: String) {
        transformSelectedLines(tv) { lines in
            let allHavePrefix = lines.allSatisfy { $0.hasPrefix(prefix) }
            return lines.map { line in
                allHavePrefix ? String(line.dropFirst(prefix.count)) : prefix + Self.stripLinePrefix(line)
            }
        }
    }

    private func toggleNumberedList(_ tv: NSTextView) {
        transformSelectedLines(tv) { lines in
            let allNumbered = lines.allSatisfy { $0.range(of: #"^\d+\.\s+"#, options: .regularExpression) != nil }
            return lines.enumerated().map { idx, line in
                if allNumbered {
                    return line.replacingOccurrences(of: #"^\d+\.\s+"#, with: "", options: .regularExpression)
                }
                return "\(idx + 1). \(Self.stripLinePrefix(line))"
            }
        }
    }

    private func transformSelectedLines(_ tv: NSTextView, transform: ([String]) -> [String]) {
        let ns = tv.string as NSString
        let lineRange = ns.lineRange(for: tv.selectedRange())
        let block = ns.substring(with: lineRange)
        let trailingNewline = block.hasSuffix("\n")
        let trimmedBlock = trailingNewline ? String(block.dropLast()) : block
        let updated = transform(trimmedBlock.components(separatedBy: "\n"))
        let result = updated.joined(separator: "\n") + (trailingNewline ? "\n" : "")
        let newCursor = lineRange.location + (result as NSString).length - (trailingNewline ? 1 : 0)
        replace(tv, range: lineRange, with: result, select: NSRange(location: newCursor, length: 0))
    }

    private static func stripLinePrefix(_ line: String) -> String {
        var clean = line
        for p in knownLinePrefixes where clean.hasPrefix(p) {
            clean = String(clean.dropFirst(p.count))
            break
        }
        if let numRange = clean.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
            clean.removeSubrange(numRange)
        }
        return clean
    }

    private func insertBlock(_ tv: NSTextView, _ snippet: String) {
        let range = tv.selectedRange()
        replace(tv, range: range, with: snippet, select: NSRange(location: range.location + (snippet as NSString).length, length: 0))
    }

    private func replace(_ tv: NSTextView, range: NSRange, with string: String, select: NSRange) {
        if tv.shouldChangeText(in: range, replacementString: string) {
            tv.textStorage?.replaceCharacters(in: range, with: string)
            tv.didChangeText()
            tv.setSelectedRange(select)
        }
    }
}
