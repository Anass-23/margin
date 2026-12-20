import SwiftUI
import AppKit

/// Native 12-color palette + arbitrary `#RRGGBB` custom hex colors from macOS ColorPicker.
enum ProjectColorOption: String, CaseIterable, Identifiable, Sendable {
    case red, orange, yellow, green, sky, blue
    case indigo, pink, purple, sand, gray, blush

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .red:    return Color(red: 1.00, green: 0.27, blue: 0.23)
        case .orange: return Color(red: 1.00, green: 0.62, blue: 0.04)
        case .yellow: return Color(red: 1.00, green: 0.84, blue: 0.04)
        case .green:  return Color(red: 0.19, green: 0.82, blue: 0.35)
        case .sky:    return Color(red: 0.44, green: 0.78, blue: 1.00)
        case .blue:   return Color(red: 0.04, green: 0.52, blue: 1.00)
        case .indigo: return Color(red: 0.37, green: 0.36, blue: 0.90)
        case .pink:   return Color(red: 0.98, green: 0.14, blue: 0.23) // Crimson Red
        case .purple: return Color(red: 0.75, green: 0.35, blue: 0.95)
        case .sand:   return Color(red: 0.76, green: 0.62, blue: 0.43)
        case .gray:   return Color(red: 0.50, green: 0.54, blue: 0.58)
        case .blush:  return Color(red: 0.90, green: 0.72, blue: 0.68)
        }
    }

    static let row1: [ProjectColorOption] = [.red, .orange, .yellow, .green, .sky, .blue]
    static let row2: [ProjectColorOption] = [.indigo, .pink, .purple, .sand, .gray, .blush]

    static func resolve(_ id: String?) -> Color? {
        guard let id, !id.isEmpty else { return nil }
        if let opt = ProjectColorOption(rawValue: id) {
            return opt.color
        }
        return parseHex(id)
    }

    static func parseHex(_ hex: String) -> Color? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let rgb = UInt32(cleaned, radix: 16) else { return nil }
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    static func hexString(from color: Color) -> String {
        let nsColor = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color)
        let r = Int(round(min(1, max(0, nsColor.redComponent)) * 255))
        let g = Int(round(min(1, max(0, nsColor.greenComponent)) * 255))
        let b = Int(round(min(1, max(0, nsColor.blueComponent)) * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

extension Project {
    var resolvedColor: Color? {
        ProjectColorOption.resolve(colorID)
    }

    func resolvedIcon(active: Bool) -> String {
        if let icon, !icon.isEmpty { return icon }
        return active ? "folder.fill" : "folder"
    }

    /// Renders a non-template, full-color SF Symbol `NSImage` for native AppKit `NSMenu` / `.contextMenu` items,
    /// since macOS `Menu` converts template `Image(systemName:)` to monochrome.
    @MainActor
    func menuIconImage(pointSize: CGFloat = 13) -> NSImage? {
        guard let tint = resolvedColor else { return nil }
        let symbolName = resolvedIcon(active: true)
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        guard let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: name)?
            .withSymbolConfiguration(config) else {
            return nil
        }
        let targetSize = NSSize(width: 16, height: 16)
        let nsColor = NSColor(tint)
        let rendered = NSImage(size: targetSize, flipped: false) { rect in
            let drawSize = base.size
            let drawRect = NSRect(
                x: (rect.width - drawSize.width) / 2,
                y: (rect.height - drawSize.height) / 2,
                width: drawSize.width,
                height: drawSize.height
            )
            base.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            nsColor.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
        rendered.isTemplate = false
        return rendered
    }
}

/// Native macOS sheet to create or customize a project's Name, Description, Color, Icon, and Vocabulary.
struct ProjectEditorSheet: View {
    let title: String
    let confirmTitle: String
    @State private var name: String
    @State private var projectDescription: String
    @State private var selectedColorID: String?
    @State private var selectedIcon: String?
    @State private var vocabulary: [String]
    @State private var vocabularyDraft = ""
    @State private var showIconPicker = false

    let onCancel: () -> Void
    let onSave: (String, String, String?, String?, [String]) -> Void

    private static let availableIcons: [String] = [
        "folder.fill", "briefcase.fill", "rocket.fill", "lightbulb.fill",
        "bolt.fill", "star.fill", "heart.fill", "flame.fill",
        "cpu.fill", "hammer.fill", "book.fill", "person.2.fill",
        "globe", "target", "leaf.fill", "face.smiling"
    ]

    init(
        title: String,
        confirmTitle: String,
        initialName: String = "",
        initialDescription: String = "",
        initialColorID: String? = nil,
        initialIcon: String? = nil,
        initialVocabulary: [String] = [],
        onCancel: @escaping () -> Void,
        onSave: @escaping (String, String, String?, String?, [String]) -> Void
    ) {
        self.title = title
        self.confirmTitle = confirmTitle
        _name = State(initialValue: initialName)
        _projectDescription = State(initialValue: initialDescription)
        _selectedColorID = State(initialValue: initialColorID)
        _selectedIcon = State(initialValue: initialIcon)
        _vocabulary = State(initialValue: VocabularyPromptBuilder.deduplicate(initialVocabulary))
        self.onCancel = onCancel
        self.onSave = onSave
    }

    private var activeTint: Color {
        ProjectColorOption.resolve(selectedColorID) ?? Theme.muted
    }

    private var previewIconName: String {
        selectedIcon ?? "folder.fill"
    }

    private var canSubmit: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func saveProject() {
        let merged = VocabularyPromptBuilder.deduplicate(
            vocabulary + VocabularyPromptBuilder.parse(vocabularyDraft)
        )
        onSave(name, projectDescription, selectedColorID, selectedIcon, merged)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Header
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(Theme.ink)
                Text("Organize related meetings and share context with Whisper and Ollama.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
            }

            // Unified Identity Card: Icon badge + Name + Color strip
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Button {
                        showIconPicker.toggle()
                    } label: {
                        ZStack(alignment: .bottomTrailing) {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(selectedColorID != nil ? activeTint.opacity(0.16) : Theme.card)
                                .frame(width: 46, height: 46)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(selectedColorID != nil ? activeTint.opacity(0.38) : Theme.borderStrong, lineWidth: 1)
                                )
                                .overlay {
                                    Image(systemName: previewIconName)
                                        .font(.system(size: 18, weight: .medium))
                                        .foregroundStyle(selectedColorID != nil ? activeTint : Theme.ink)
                                }

                            Circle()
                                .fill(Theme.card)
                                .frame(width: 16, height: 16)
                                .overlay(Circle().stroke(Theme.borderStrong, lineWidth: 0.75))
                                .overlay {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 7.5, weight: .bold))
                                        .foregroundStyle(Theme.muted)
                                }
                                .offset(x: 3, y: 3)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Choose project icon")
                    .accessibilityLabel("Choose project icon")
                    .popover(isPresented: $showIconPicker, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 6), count: 4), spacing: 6) {
                                ForEach(Self.availableIcons, id: \.self) { iconName in
                                    let isPicked = previewIconName == iconName
                                    Button {
                                        selectedIcon = iconName == "folder.fill" ? nil : iconName
                                        showIconPicker = false
                                    } label: {
                                        Image(systemName: iconName)
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundStyle(isPicked ? (selectedColorID != nil ? activeTint : Theme.ink) : Theme.muted)
                                            .frame(width: 34, height: 34)
                                            .background(
                                                Circle().fill(isPicked ? (selectedColorID != nil ? activeTint.opacity(0.16) : Theme.selected) : Theme.surface)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(10)
                        .background(Theme.card)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Project name")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.muted)

                        TextField("e.g. Core Architecture, Product Launch", text: $name)
                            .textFieldStyle(.plain)
                            .font(.system(size: 14, weight: .medium))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                    .stroke(Theme.borderStrong, lineWidth: 1)
                            )
                            .onSubmit {
                                if canSubmit {
                                    saveProject()
                                }
                            }
                    }
                }

                Divider()
                    .overlay(Theme.border)

                // Single tidy color row + custom picker
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        ForEach(ProjectColorOption.allCases) { option in
                            colorDot(option)
                        }
                    }

                    Spacer(minLength: 4)

                    ColorPicker(
                        selection: Binding(
                            get: { ProjectColorOption.resolve(selectedColorID) ?? Theme.crimson },
                            set: { newColor in
                                selectedColorID = ProjectColorOption.hexString(from: newColor)
                            }
                        ),
                        supportsOpacity: false
                    ) {
                        EmptyView()
                    }
                    .labelsHidden()
                    .help("Pick a custom color")
                    .accessibilityLabel("Custom project color")

                    if selectedColorID != nil {
                        Button("Reset") {
                            selectedColorID = nil
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.subtle)
                    }
                }
            }
            .padding(14)
            .background(Theme.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Theme.border, lineWidth: 1)
            )

            // Optional Project Description
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Description")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text("Optional")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.subtle)
                }

                TextField(
                    "What is this project about? (goals, product area, or team)",
                    text: $projectDescription,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .lineLimit(2...4)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .stroke(Theme.borderStrong, lineWidth: 1)
                )

                Text("Shared with Ollama so summaries, follow-up emails, and Ask Margin understand this project's background.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Vocabulary & Acronyms
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Vocabulary & acronyms")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    if !vocabulary.isEmpty {
                        Text("\(vocabulary.count)")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.muted)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Theme.surface, in: Capsule())
                    } else {
                        Text("Optional")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.subtle)
                    }
                }

                Text("Add internal product names, acronyms, system names, or teammate names that Whisper might mishear. Applied automatically to transcription and summaries for every meeting in this project.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                VocabularyChipsEditor(
                    terms: $vocabulary,
                    draft: $vocabularyDraft,
                    placeholder: "e.g. CoreAudio, whisper.cpp, TSan, Ollama"
                )
                .padding(.top, 2)
            }

            // Footer
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(SoftPillStyle())
                    .keyboardShortcut(.cancelAction)
                Button(confirmTitle) {
                    saveProject()
                }
                .buttonStyle(ObsidianPillStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 500)
        .background(Theme.card)
    }

    private func colorDot(_ option: ProjectColorOption) -> some View {
        let isSelected = selectedColorID == option.rawValue
        return Button {
            selectedColorID = isSelected ? nil : option.rawValue
        } label: {
            ZStack {
                Circle()
                    .fill(option.color)
                    .frame(width: 19, height: 19)
                if isSelected {
                    Circle()
                        .fill(.white)
                        .frame(width: 6.5, height: 6.5)
                        .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(option.rawValue.capitalized)
        .accessibilityLabel("\(option.rawValue.capitalized) color")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
