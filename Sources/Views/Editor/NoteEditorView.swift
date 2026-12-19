import SwiftUI
import AppKit

final class SmartNoteTextView: NSTextView {
    var onFocus: (() -> Void)?
    var onPasteImage: ((NSImage, Int) -> Void)?
    var onDropFiles: (([URL], Int) -> Void)?
    var onDeleteBackwardAtStart: (() -> Void)?
    var onDeleteForwardAtEnd: (() -> Void)?
    private var dropLineY: CGFloat? {
        didSet { if oldValue != dropLineY { needsDisplay = true } }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus?() }
        return ok
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if hasFileURLs(sender.draggingPasteboard) {
            updateDropIndicator(at: sender.draggingLocation)
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if hasFileURLs(sender.draggingPasteboard) {
            updateDropIndicator(at: sender.draggingLocation)
            return .copy
        }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropLineY = nil
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if hasFileURLs(sender.draggingPasteboard) {
            return true
        }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropLineY = nil
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            let point = convert(sender.draggingLocation, from: nil)
            let dropOffset = characterIndexForInsertion(at: point)
            onDropFiles?(urls, dropOffset)
            return true
        }
        return super.performDragOperation(sender)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let y = dropLineY else { return }
        let color = NSColor(calibratedRed: 0.18, green: 0.72, blue: 0.42, alpha: 1)
        color.setFill()
        // Left anchor circle + crisp 2px horizontal drop indicator line
        let dot = NSBezierPath(ovalIn: NSRect(x: 0, y: y - 3, width: 6, height: 6))
        dot.fill()
        let line = NSBezierPath(roundedRect: NSRect(x: 6, y: y - 1, width: max(0, bounds.width - 8), height: 2), xRadius: 1, yRadius: 1)
        line.fill()
    }

    private func updateDropIndicator(at windowPoint: NSPoint) {
        let local = convert(windowPoint, from: nil)
        guard let lm = layoutManager, let tc = textContainer else {
            dropLineY = max(3, min(bounds.height - 3, local.y))
            return
        }
        lm.ensureLayout(for: tc)
        if string.isEmpty {
            dropLineY = 4
            return
        }
        let charIdx = characterIndexForInsertion(at: local)
        let glyphCount = lm.numberOfGlyphs
        guard glyphCount > 0 else { dropLineY = 4; return }
        let glyphIdx = min(lm.glyphIndexForCharacter(at: min(charIdx, (string as NSString).length - 1)), glyphCount - 1)
        let lineRect = lm.lineFragmentRect(forGlyphAt: glyphIdx, effectiveRange: nil)
        let y = (local.y < lineRect.midY) ? lineRect.minY : lineRect.maxY
        dropLineY = max(3, min(bounds.height - 3, y + textContainerOrigin.y))
    }

    private func hasFileURLs(_ pb: NSPasteboard) -> Bool {
        pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        let offset = selectedRange().location
        if pb.string(forType: .string) == nil, let img = NSImage(pasteboard: pb) {
            onPasteImage?(img, offset)
            return
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let first = urls.first,
           let img = NSImage(contentsOf: first) {
            onPasteImage?(img, offset)
            return
        }
        super.paste(sender)
    }

    override func deleteBackward(_ sender: Any?) {
        let sel = selectedRange()
        if sel.location == 0 && sel.length == 0 {
            onDeleteBackwardAtStart?()
            return
        }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        let sel = selectedRange()
        let len = (string as NSString).length
        if sel.location == len && sel.length == 0 {
            onDeleteForwardAtEnd?()
            return
        }
        super.deleteForward(sender)
    }

    override func insertNewline(_ sender: Any?) {
        let ns = string as NSString
        let sel = selectedRange()
        guard sel.length == 0 else {
            super.insertNewline(sender)
            return
        }
        let lineRange = ns.lineRange(for: sel)
        let currentLine = ns.substring(with: lineRange).trimmingCharacters(in: .newlines)

        for prefix in ["- [ ] ", "- [x] ", "- [X] "] where currentLine.hasPrefix(prefix) {
            let rest = currentLine.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty { clearLine(lineRange) } else { insertText("\n- [ ] ", replacementRange: sel) }
            return
        }

        for prefix in ["- ", "* "] where currentLine.hasPrefix(prefix) {
            let rest = currentLine.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty { clearLine(lineRange) } else { insertText("\n" + prefix, replacementRange: sel) }
            return
        }

        if currentLine.hasPrefix("> ") {
            let rest = currentLine.dropFirst(2).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty { clearLine(lineRange) } else { insertText("\n> ", replacementRange: sel) }
            return
        }

        if let match = currentLine.range(of: #"^(\d+)\.\s+"#, options: .regularExpression) {
            let prefixStr = String(currentLine[match])
            let numStr = prefixStr.prefix(while: \.isNumber)
            let rest = currentLine[match.upperBound...].trimmingCharacters(in: .whitespaces)
            if rest.isEmpty {
                clearLine(lineRange)
            } else if let n = Int(numStr) {
                insertText("\n\(n + 1). ", replacementRange: sel)
            } else {
                super.insertNewline(sender)
            }
            return
        }

        super.insertNewline(sender)
    }

    private func clearLine(_ lineRange: NSRange) {
        let ns = string as NSString
        let hasNewline = ns.substring(with: lineRange).hasSuffix("\n")
        let replaceRange = NSRange(location: lineRange.location, length: lineRange.length - (hasNewline ? 1 : 0))
        if shouldChangeText(in: replaceRange, replacementString: "") {
            textStorage?.replaceCharacters(in: replaceRange, with: "")
            didChangeText()
            setSelectedRange(NSRange(location: replaceRange.location, length: 0))
        }
    }
}

/// Isolated text block view with local buffered text & height so typing runs at native 120 FPS without re-rendering the whole window.
struct TextBlockView: View {
    let externalText: String
    let onCommit: (String) -> Void
    let placeholder: String
    let minHeight: CGFloat
    let controller: NoteEditorController
    var shouldAutoFocus: Bool = false
    var onDidAutoFocus: () -> Void = {}
    let onFocus: () -> Void
    let onPasteImage: (NSImage, Int) -> Void
    let onDropFiles: ([URL], Int) -> Void
    var onDeleteBackwardAtStart: () -> Void = {}
    var onDeleteForwardAtEnd: () -> Void = {}

    @State private var localText: String
    @State private var height: CGFloat
    @State private var commitTask: Task<Void, Never>?

    init(
        text: String,
        onCommit: @escaping (String) -> Void,
        placeholder: String,
        minHeight: CGFloat,
        controller: NoteEditorController,
        shouldAutoFocus: Bool = false,
        onDidAutoFocus: @escaping () -> Void = {},
        onFocus: @escaping () -> Void,
        onPasteImage: @escaping (NSImage, Int) -> Void,
        onDropFiles: @escaping ([URL], Int) -> Void,
        onDeleteBackwardAtStart: @escaping () -> Void = {},
        onDeleteForwardAtEnd: @escaping () -> Void = {}
    ) {
        self.externalText = text
        self.onCommit = onCommit
        self.placeholder = placeholder
        self.minHeight = minHeight
        self.controller = controller
        self.shouldAutoFocus = shouldAutoFocus
        self.onDidAutoFocus = onDidAutoFocus
        self.onFocus = onFocus
        self.onPasteImage = onPasteImage
        self.onDropFiles = onDropFiles
        self.onDeleteBackwardAtStart = onDeleteBackwardAtStart
        self.onDeleteForwardAtEnd = onDeleteForwardAtEnd
        self._localText = State(initialValue: text)
        self._height = State(initialValue: minHeight)
    }

    private func scheduleCommit(_ value: String) {
        localText = value
        commitTask?.cancel()
        commitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            onCommit(value)
        }
    }

    private func flushCommit() {
        commitTask?.cancel()
        commitTask = nil
        if localText != externalText {
            onCommit(localText)
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if localText.isEmpty && !placeholder.isEmpty {
                Text(placeholder)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.subtle.opacity(0.75))
                    .padding(.top, 2)
                    .padding(.leading, 3)
                    .allowsHitTesting(false)
            }
            RichNoteEditor(
                text: Binding(
                    get: { localText },
                    set: { scheduleCommit($0) }
                ),
                measuredHeight: $height,
                minHeight: minHeight,
                controller: controller,
                shouldAutoFocus: shouldAutoFocus,
                onDidAutoFocus: onDidAutoFocus,
                onFocus: onFocus,
                onEndEditing: { flushCommit() },
                onPasteImage: { img, offset in
                    flushCommit()
                    onPasteImage(img, offset)
                },
                onDropFiles: { urls, offset in
                    flushCommit()
                    onDropFiles(urls, offset)
                },
                onDeleteBackwardAtStart: {
                    flushCommit()
                    onDeleteBackwardAtStart()
                },
                onDeleteForwardAtEnd: {
                    flushCommit()
                    onDeleteForwardAtEnd()
                }
            )
            .frame(height: max(minHeight, height))
        }
        .onChange(of: externalText) { _, newValue in
            if commitTask == nil && localText != newValue {
                localText = newValue
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .marginFlushPendingEdits)) { _ in
            flushCommit()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            flushCommit()
        }
        .onDisappear { flushCommit() }
    }
}

struct RichNoteEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    var minHeight: CGFloat = 44
    var controller: NoteEditorController
    var shouldAutoFocus: Bool = false
    var onDidAutoFocus: () -> Void = {}
    var onFocus: () -> Void = {}
    var onEndEditing: () -> Void = {}
    var onPasteImage: (NSImage, Int) -> Void = { _, _ in }
    var onDropFiles: ([URL], Int) -> Void = { _, _ in }
    var onDeleteBackwardAtStart: () -> Void = {}
    var onDeleteForwardAtEnd: () -> Void = {}
    @Environment(\.colorScheme) private var scheme

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> SmartNoteTextView {
        let tv = SmartNoteTextView()
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainerInset = NSSize(width: 0, height: 2)
        tv.textContainer?.lineFragmentPadding = 2
        tv.textContainer?.widthTracksTextView = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.registerForDraggedTypes([.fileURL])
        tv.onFocus = { [weak tv] in
            if let tv { controller.textView = tv }
            onFocus()
        }
        tv.onPasteImage = onPasteImage
        tv.onDropFiles = onDropFiles
        tv.onDeleteBackwardAtStart = onDeleteBackwardAtStart
        tv.onDeleteForwardAtEnd = onDeleteForwardAtEnd
        tv.string = text
        context.coordinator.lastScheme = scheme
        context.coordinator.applyLiveStyling(tv, scheme: scheme)
        if controller.textView == nil { controller.textView = tv }
        DispatchQueue.main.async { context.coordinator.recalculateHeight(tv) }
        return tv
    }

    func updateNSView(_ tv: SmartNoteTextView, context: Context) {
        context.coordinator.parent = self
        tv.onFocus = { [weak tv] in
            if let tv { controller.textView = tv }
            onFocus()
        }
        tv.onPasteImage = onPasteImage
        tv.onDropFiles = onDropFiles
        tv.onDeleteBackwardAtStart = onDeleteBackwardAtStart
        tv.onDeleteForwardAtEnd = onDeleteForwardAtEnd

        let schemeChanged = context.coordinator.lastScheme != scheme
        let textChanged = tv.string != text

        // Only mutate NSTextView when text or color scheme actually changed (prevents flicker during sibling edits!)
        if textChanged {
            let selected = tv.selectedRange()
            tv.string = text
            let maxLoc = (text as NSString).length
            tv.setSelectedRange(NSRange(location: min(selected.location, maxLoc), length: 0))
        }
        if textChanged || schemeChanged {
            context.coordinator.lastScheme = scheme
            context.coordinator.applyLiveStyling(tv, scheme: scheme)
            DispatchQueue.main.async { context.coordinator.recalculateHeight(tv) }
        }
        if shouldAutoFocus {
            DispatchQueue.main.async {
                tv.window?.makeFirstResponder(tv)
                controller.textView = tv
                onDidAutoFocus()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private static let boldRegex = try! NSRegularExpression(pattern: #"\*\*(.+?)\*\*"#)
        private static let codeRegex = try! NSRegularExpression(pattern: #"`([^`]+)`"#)

        var parent: RichNoteEditor
        var lastScheme: ColorScheme = .light
        private var styling = false

        init(_ parent: RichNoteEditor) { self.parent = parent }

        func textDidEndEditing(_ notification: Notification) {
            parent.onEndEditing()
        }

        func textDidChange(_ notification: Notification) {
            guard !styling, let tv = notification.object as? NSTextView else { return }
            let current = tv.string
            if parent.text != current {
                parent.text = current
            }
            applyLiveStyling(tv, scheme: lastScheme)
            recalculateHeight(tv)
        }

        /// Lightweight live Markdown styling (headings, bold, italic, code, quotes) right inside the editor.
        func applyLiveStyling(_ tv: NSTextView, scheme: ColorScheme) {
            guard let storage = tv.textStorage else { return }
            styling = true
            defer { styling = false }

            let ink = scheme == .dark
                ? NSColor(calibratedRed: 0.945, green: 0.945, blue: 0.935, alpha: 1)
                : NSColor(calibratedRed: 0.08, green: 0.08, blue: 0.075, alpha: 1)
            let muted = scheme == .dark
                ? NSColor(calibratedRed: 0.52, green: 0.52, blue: 0.50, alpha: 1)
                : NSColor(calibratedRed: 0.56, green: 0.56, blue: 0.54, alpha: 1)
            let baseFont = NSFont.systemFont(ofSize: 15)
            let para = NSMutableParagraphStyle()
            para.lineSpacing = 5

            tv.insertionPointColor = ink
            tv.typingAttributes = [.font: baseFont, .foregroundColor: ink, .paragraphStyle: para]

            let str = storage.string as NSString
            let full = NSRange(location: 0, length: str.length)
            guard full.length > 0 else { return }

            let savedSelection = tv.selectedRange()
            storage.beginEditing()
            storage.setAttributes([.font: baseFont, .foregroundColor: ink, .paragraphStyle: para], range: full)

            // Line-level styles (Headings, Quotes, List markers)
            var idx = 0
            while idx < str.length {
                let lineRange = str.lineRange(for: NSRange(location: idx, length: 0))
                let line = str.substring(with: lineRange)
                if line.hasPrefix("# ") {
                    storage.addAttribute(.font, value: NSFont.systemFont(ofSize: 22, weight: .bold), range: lineRange)
                    storage.addAttribute(.foregroundColor, value: muted, range: NSRange(location: lineRange.location, length: 2))
                } else if line.hasPrefix("## ") {
                    storage.addAttribute(.font, value: NSFont.systemFont(ofSize: 18, weight: .semibold), range: lineRange)
                    storage.addAttribute(.foregroundColor, value: muted, range: NSRange(location: lineRange.location, length: 3))
                } else if line.hasPrefix("### ") {
                    storage.addAttribute(.font, value: NSFont.systemFont(ofSize: 16, weight: .semibold), range: lineRange)
                    storage.addAttribute(.foregroundColor, value: muted, range: NSRange(location: lineRange.location, length: 4))
                } else if line.hasPrefix("> ") {
                    let italicDesc = baseFont.fontDescriptor.withSymbolicTraits(.italic)
                    if let italicFont = NSFont(descriptor: italicDesc, size: 15) {
                        storage.addAttribute(.font, value: italicFont, range: lineRange)
                    }
                    storage.addAttribute(.foregroundColor, value: muted, range: lineRange)
                }
                idx = NSMaxRange(lineRange)
            }

            // Inline styles (**bold**, *italic*, `code`)
            for m in Self.boldRegex.matches(in: storage.string, range: full) {
                storage.addAttribute(.font, value: NSFont.systemFont(ofSize: 15, weight: .semibold), range: m.range(at: 1))
                storage.addAttribute(.foregroundColor, value: muted, range: NSRange(location: m.range.location, length: 2))
                storage.addAttribute(.foregroundColor, value: muted, range: NSRange(location: NSMaxRange(m.range) - 2, length: 2))
            }
            let mono = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
            for m in Self.codeRegex.matches(in: storage.string, range: full) {
                storage.addAttribute(.font, value: mono, range: m.range(at: 1))
                storage.addAttribute(.foregroundColor, value: muted, range: NSRange(location: m.range.location, length: 1))
                storage.addAttribute(.foregroundColor, value: muted, range: NSRange(location: NSMaxRange(m.range) - 1, length: 1))
            }

            storage.endEditing()
            if savedSelection.location <= str.length {
                tv.setSelectedRange(savedSelection)
            }
        }

        func recalculateHeight(_ tv: NSTextView) {
            guard let layout = tv.layoutManager, let container = tv.textContainer else { return }
            layout.ensureLayout(for: container)
            let rect = layout.usedRect(for: container)
            let target = max(parent.minHeight, ceil(rect.height) + 14)
            if abs(parent.measuredHeight - target) > 1 {
                parent.measuredHeight = target
            }
        }
    }
}
