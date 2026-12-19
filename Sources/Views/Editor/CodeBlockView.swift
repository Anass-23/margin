import SwiftUI
import AppKit

final class CodeTextView: NSTextView {
    override func insertTab(_ sender: Any?) {
        insertText("    ", replacementRange: selectedRange())
    }
}

private struct SyntaxCodeEditor: NSViewRepresentable {
    @Binding var code: String
    let language: CodeLanguage
    @Binding var measuredHeight: CGFloat
    @Environment(\.colorScheme) private var scheme

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> CodeTextView {
        let tv = CodeTextView()
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainerInset = NSSize(width: 2, height: 4)
        tv.textContainer?.lineFragmentPadding = 4
        tv.textContainer?.widthTracksTextView = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.string = code
        context.coordinator.lastScheme = scheme
        context.coordinator.lastLanguage = language
        context.coordinator.applyHighlighting(tv)
        DispatchQueue.main.async { context.coordinator.recalculateHeight(tv) }
        return tv
    }

    func updateNSView(_ tv: CodeTextView, context: Context) {
        context.coordinator.parent = self
        let textChanged = tv.string != code
        let styleChanged = context.coordinator.lastScheme != scheme || context.coordinator.lastLanguage != language
        if textChanged {
            let sel = tv.selectedRange()
            tv.string = code
            let maxLoc = (code as NSString).length
            tv.setSelectedRange(NSRange(location: min(sel.location, maxLoc), length: 0))
        }
        if textChanged || styleChanged {
            context.coordinator.lastScheme = scheme
            context.coordinator.lastLanguage = language
            context.coordinator.applyHighlighting(tv)
            DispatchQueue.main.async { context.coordinator.recalculateHeight(tv) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SyntaxCodeEditor
        var lastScheme: ColorScheme = .light
        var lastLanguage: CodeLanguage = .plain
        private var highlighting = false

        init(_ parent: SyntaxCodeEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard !highlighting, let tv = notification.object as? NSTextView else { return }
            if parent.code != tv.string {
                parent.code = tv.string
            }
            applyHighlighting(tv)
            recalculateHeight(tv)
        }

        func applyHighlighting(_ tv: NSTextView) {
            guard let storage = tv.textStorage else { return }
            highlighting = true
            defer { highlighting = false }

            let sel = tv.selectedRange()
            let pal = SyntaxHighlighter.Palette.forScheme(lastScheme)
            let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
            let para = NSMutableParagraphStyle()
            para.lineSpacing = 4
            tv.insertionPointColor = pal.base
            tv.typingAttributes = [.font: font, .foregroundColor: pal.base, .paragraphStyle: para]

            SyntaxHighlighter.highlight(storage, language: lastLanguage, scheme: lastScheme)

            let len = (storage.string as NSString).length
            if sel.location <= len {
                tv.setSelectedRange(sel)
            }
        }

        func recalculateHeight(_ tv: NSTextView) {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let rect = lm.usedRect(for: tc)
            let target = max(62, ceil(rect.height) + 16)
            if abs(parent.measuredHeight - target) > 1 {
                parent.measuredHeight = target
            }
        }
    }
}

/// Official Devicon language icon loaded from bundled PNGs.
@MainActor
struct LanguageIcon: View {
    let language: CodeLanguage
    var size: CGFloat = 15
    @Environment(\.colorScheme) private var scheme

    private static var cache = [String: NSImage]()

    private static func image(for lang: CodeLanguage) -> NSImage? {
        let key = "lang-\(lang.rawValue)"
        if let hit = cache[key] { return hit }
        guard let url = Bundle.main.url(forResource: key, withExtension: "png"),
              let img = NSImage(contentsOf: url) else { return nil }
        cache[key] = img
        return img
    }

    var body: some View {
        if language == .auto {
            Image(systemName: "bolt.horizontal.fill")
                .font(.system(size: size * 0.78, weight: .medium))
                .foregroundStyle(Theme.pillIndigo)
                .frame(width: size, height: size)
        } else if let img = Self.image(for: language) {
            let needsDarkInvert = scheme == .dark && (language == .rust)
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .modifier(ConditionalInvert(active: needsDarkInvert))
                .frame(width: size, height: size)
        } else {
            Image(systemName: "doc.plaintext")
                .font(.system(size: size * 0.8, weight: .medium))
                .foregroundStyle(Theme.muted)
                .frame(width: size, height: size)
        }
    }
}

private struct ConditionalInvert: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active { content.colorInvert() } else { content }
    }
}

/// Interactive syntax-highlighted code snippet card with local buffered editing for 120 FPS typing.
struct CodeBlockCard: View {
    let snippet: NoteCode
    let onCommit: (NoteCode) -> Void
    var canMoveUp: Bool = false
    var canMoveDown: Bool = false
    var onMoveUp: () -> Void = {}
    var onMoveDown: () -> Void = {}
    let onDelete: () -> Void

    @State private var localCode: String
    @State private var localLanguage: String
    @State private var height: CGFloat = 72
    @State private var showLangPicker = false
    @State private var copied = false
    @State private var commitTask: Task<Void, Never>?

    init(
        snippet: NoteCode,
        onCommit: @escaping (NoteCode) -> Void,
        canMoveUp: Bool = false,
        canMoveDown: Bool = false,
        onMoveUp: @escaping () -> Void = {},
        onMoveDown: @escaping () -> Void = {},
        onDelete: @escaping () -> Void
    ) {
        self.snippet = snippet
        self.onCommit = onCommit
        self.canMoveUp = canMoveUp
        self.canMoveDown = canMoveDown
        self.onMoveUp = onMoveUp
        self.onMoveDown = onMoveDown
        self.onDelete = onDelete
        self._localCode = State(initialValue: snippet.code)
        self._localLanguage = State(initialValue: snippet.language)
    }

    private var selectedLang: CodeLanguage {
        CodeLanguage.fromTag(localLanguage)
    }

    private var effectiveLang: CodeLanguage {
        selectedLang == .auto ? CodeLanguage.detect(localCode) : selectedLang
    }

    private var langDisplay: String {
        if selectedLang == .auto {
            return effectiveLang == .plain ? "Auto" : "Auto · \(effectiveLang.label)"
        }
        return selectedLang.label
    }

    private func scheduleCommit() {
        commitTask?.cancel()
        let current = NoteCode(id: snippet.id, language: localLanguage, code: localCode)
        commitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            onCommit(current)
        }
    }

    private func flushCommit() {
        commitTask?.cancel()
        commitTask = nil
        if localCode != snippet.code || localLanguage != snippet.language {
            onCommit(NoteCode(id: snippet.id, language: localLanguage, code: localCode))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Compact code header
            HStack(spacing: 8) {
                Button { showLangPicker.toggle() } label: {
                    HStack(spacing: 6) {
                        LanguageIcon(language: effectiveLang == .plain && selectedLang == .auto ? .auto : effectiveLang, size: 14)
                        Text(langDisplay)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Theme.subtle)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Theme.surface, in: Capsule())
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showLangPicker, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("SYNTAX LANGUAGE")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(Theme.subtle)
                            .padding(.horizontal, 10)
                            .padding(.top, 4)
                            .padding(.bottom, 2)
                        ForEach(CodeLanguage.allCases) { lang in
                            HoverRow(selected: selectedLang == lang) {
                                localLanguage = lang.rawValue
                                showLangPicker = false
                                flushCommit()
                            } content: {
                                HStack(spacing: 9) {
                                    LanguageIcon(language: lang, size: 15)
                                    Text(lang.label)
                                        .font(.system(size: 12.5, weight: selectedLang == lang ? .semibold : .medium))
                                        .foregroundStyle(Theme.ink)
                                    Spacer()
                                    if selectedLang == lang {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Theme.subtle)
                                    }
                                }
                            }
                        }
                    }
                    .padding(6)
                    .frame(width: 196)
                    .background(Theme.card)
                }

                Spacer()

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(localCode, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .medium))
                        Text(copied ? "Copied" : "Copy")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(copied ? Theme.live : Theme.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.surface, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Copy code")

                if canMoveUp {
                    IconToolbarButton(icon: "arrow.up", help: "Move code block up", action: onMoveUp)
                }
                if canMoveDown {
                    IconToolbarButton(icon: "arrow.down", help: "Move code block down", action: onMoveDown)
                }
                IconToolbarButton(icon: "trash", help: "Delete code block", action: onDelete)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.surface.opacity(0.65))

            Rectangle().fill(Theme.border).frame(height: 1)

            ZStack(alignment: .topLeading) {
                if localCode.isEmpty {
                    Text("Paste or write code… (language auto-detects)")
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(Theme.subtle.opacity(0.75))
                        .padding(.top, 4)
                        .padding(.leading, 6)
                        .allowsHitTesting(false)
                }
                SyntaxCodeEditor(
                    code: Binding(
                        get: { localCode },
                        set: { localCode = $0; scheduleCommit() }
                    ),
                    language: effectiveLang,
                    measuredHeight: $height
                )
                .frame(height: max(62, height))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Theme.sidebar)
        }
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Theme.borderStrong, lineWidth: 1))
        .onChange(of: snippet.code) { _, newValue in
            if commitTask == nil && localCode != newValue { localCode = newValue }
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

/// Read-only syntax-highlighted code block for Preview mode & Ask AI Markdown answers.
struct ReadOnlyCodeCard: View {
    let code: String
    let languageTag: String
    @Environment(\.colorScheme) private var scheme
    @State private var copied = false

    private var effectiveLang: CodeLanguage {
        let parsed = CodeLanguage.fromTag(languageTag)
        return parsed == .auto ? CodeLanguage.detect(code) : parsed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                LanguageIcon(language: effectiveLang, size: 14)
                Text(effectiveLang.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.muted)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10))
                        Text(copied ? "Copied" : "Copy").font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(copied ? Theme.live : Theme.muted)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Theme.surface.opacity(0.7))

            Rectangle().fill(Theme.border).frame(height: 1)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(SyntaxHighlighter.attributedString(for: code, language: effectiveLang, scheme: scheme))
                    .textSelection(.enabled)
                    .padding(12)
            }
            .background(Theme.sidebar)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
    }
}
