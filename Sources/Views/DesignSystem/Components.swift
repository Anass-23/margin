import SwiftUI

/// Wrapping flow layout for citation pills, metadata chips, and quick-prompt chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var alignment: HorizontalAlignment = .leading

    private struct Row {
        var indices: [Int] = []
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for (idx, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if !current.indices.isEmpty && needed > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.indices.append(idx)
            current.sizes.append(size)
            current.width = current.indices.count == 1 ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
        }
        if !current.indices.isEmpty {
            rows.append(current)
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let widestRow = rows.map(\.width).max() ?? 0
        let totalHeight = rows.enumerated().reduce(CGFloat(0)) { acc, pair in
            acc + pair.element.height + (pair.offset > 0 ? spacing : 0)
        }
        return CGSize(
            width: maxWidth.isFinite ? min(maxWidth, widestRow) : widestRow,
            height: totalHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY

        for row in rows {
            var x: CGFloat
            switch alignment {
            case .center:
                x = bounds.minX + max(0, (bounds.width - row.width) / 2)
            case .trailing:
                x = bounds.maxX - row.width
            default:
                x = bounds.minX
            }

            for (idx, size) in zip(row.indices, row.sizes) {
                let itemY = y + (row.height - size.height) / 2
                subviews[idx].place(at: CGPoint(x: x, y: itemY), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }
}

struct ObsidianPillStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .foregroundStyle(Theme.obsidianFg)
            .background(Theme.obsidian, in: Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.82 : 1) : 0.38)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SoftPillStyle: ButtonStyle {
    var active: Bool = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 15)
            .padding(.vertical, 8)
            .foregroundStyle(active ? Theme.ink : Theme.muted)
            .background(active ? Theme.card : Theme.surface, in: Capsule())
            .overlay(Capsule().stroke(active ? Theme.borderStrong : Theme.border, lineWidth: 1))
            .shadow(color: active ? .black.opacity(0.06) : .clear, radius: 4, y: 1)
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.45)
    }
}

struct AccentPillStyle: ButtonStyle {
    var color: Color
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 8.5)
            .foregroundStyle(.white)
            .background(color, in: Capsule())
            .shadow(color: color.opacity(enabled ? 0.28 : 0), radius: 8, y: 3)
            .opacity(enabled ? (configuration.isPressed ? 0.84 : 1) : 0.42)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Clean color-tinted squircle icon badge used in empty states.
struct PlayfulEmptyBadge: View {
    let icon: String
    let color: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(color.opacity(0.12))
                .frame(width: 42, height: 42)
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(color.opacity(0.24), lineWidth: 1)
                )

            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(color)
        }
    }
}

extension MeetingViewMode {
    var accentColor: Color {
        switch self {
        case .summary: return Theme.rose
        case .emailFollowUp: return Theme.pillBlue
        case .actionItems: return Theme.pillGreen
        case .notes: return Theme.pillAmber
        case .transcript: return Theme.crimson
        }
    }
}

extension MeetingTemplate {
    var accentColor: Color {
        switch self {
        case .general: return Theme.rose
        case .engineering: return Theme.pillBlue
        case .oneOnOne: return Theme.pillPink
        case .brainstorm: return Theme.pillAmber
        }
    }
}

struct MetaChip: View {
    let icon: String
    let text: String
    var iconColor: Color? = nil

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(iconColor ?? Theme.muted)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.ink.opacity(0.85))
        }
        .padding(.horizontal, 10.5)
        .padding(.vertical, 5)
        .background(Theme.surface, in: Capsule())
        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
    }
}

struct HoverRow<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 7.5)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selected ? Theme.selected : (hovered ? Theme.hover : .clear))
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovered = $0 }
    }
}

struct IconToolbarButton: View {
    let icon: String
    let help: String
    var active: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? Theme.ink : Theme.muted)
                .frame(width: 30, height: 30)
                .background(
                    Circle()
                        .fill(active ? Theme.selected : (hovered ? Theme.hover : .clear))
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(active ? .isSelected : [])
        .onHover { hovered = $0 }
    }
}

/// Whisper-quiet monochrome sparkline for sidebar GPU activity.
struct MicroSparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { geo in
            if values.count >= 2 {
                let w = geo.size.width
                let h = geo.size.height
                let step = w / CGFloat(values.count - 1)
                Path { path in
                    for (i, v) in values.enumerated() {
                        let clamped = min(100, max(0, v)) / 100
                        let x = CGFloat(i) * step
                        let y = h - CGFloat(clamped) * (h - 2) - 1
                        if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                        else { path.addLine(to: CGPoint(x: x, y: y)) }
                    }
                }
                .stroke(Theme.ink.opacity(0.45), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
            } else {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: geo.size.height - 1))
                    path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height - 1))
                }
                .stroke(Theme.borderStrong, style: StrokeStyle(lineWidth: 1, lineCap: .round))
            }
        }
    }
}

/// Compact menu row with SF Symbol icon, optional color tint, hover highlight, and destructive option.
struct MenuRow: View {
    let icon: String
    let title: String
    var iconColor: Color? = nil
    var trailingIcon: String? = nil
    var trailingText: String? = nil
    var destructive: Bool = false
    var disabled: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button {
            if !disabled { action() }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(
                        destructive ? Theme.recordRed : (disabled ? Theme.subtle : (iconColor ?? Theme.muted))
                    )
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(destructive ? Theme.recordRed : (disabled ? Theme.subtle : Theme.ink))
                    .lineLimit(1)
                Spacer(minLength: 12)
                if let trailingText {
                    Text(trailingText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.subtle)
                }
                if let trailingIcon {
                    Image(systemName: trailingIcon)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.subtle)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        disabled ? .clear :
                        (hovered ? (destructive ? Theme.recordRed.opacity(0.10) : Theme.hover) : .clear)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovered = $0 }
    }
}

/// Reusable Apple-native vocabulary input and removable chip list for acronyms, product names, and people.
struct VocabularyChipsEditor: View {
    @Binding var terms: [String]
    @Binding var draft: String
    var placeholder: String = "Add terms, comma-separated (e.g. CoreAudio, TSan, Ollama)"
    var caption: String? = nil

    private var canAdd: Bool {
        !VocabularyPromptBuilder.parse(draft).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                TextField(placeholder, text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7.5)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            .stroke(Theme.borderStrong, lineWidth: 1)
                    )
                    .onSubmit {
                        commitDraft()
                    }

                Button("Add") {
                    commitDraft()
                }
                .buttonStyle(SoftPillStyle())
                .disabled(!canAdd)
            }

            if !terms.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(terms, id: \.self) { term in
                        HStack(spacing: 5) {
                            Text(term)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)

                            Button {
                                removeTerm(term)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(Theme.subtle)
                                    .frame(width: 14, height: 14)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help("Remove \(term)")
                            .accessibilityLabel("Remove \(term)")
                        }
                        .padding(.leading, 9)
                        .padding(.trailing, 6)
                        .padding(.vertical, 4.5)
                        .background(Theme.surface, in: Capsule())
                        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                    }

                    if terms.count >= 3 {
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) {
                                terms = []
                            }
                        } label: {
                            Text("Clear all")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.subtle)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4.5)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let caption, !caption.isEmpty {
                Text(caption)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func commitDraft() {
        let parsed = VocabularyPromptBuilder.parse(draft)
        guard !parsed.isEmpty else { return }
        withAnimation(.easeOut(duration: 0.14)) {
            terms = VocabularyPromptBuilder.deduplicate(terms + parsed)
        }
        draft = ""
    }

    private func removeTerm(_ term: String) {
        withAnimation(.easeOut(duration: 0.14)) {
            terms.removeAll { $0 == term }
        }
    }
}

extension View {
    /// Applies Apple's native soft top scroll-edge effect on macOS 26+ while compiling cleanly for macOS 15 release targets.
    @ViewBuilder
    func softTopScrollEdgeEffect() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
