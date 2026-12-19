import SwiftUI

/// Deterministic soft-tinted native macOS accent colors for speaker and `@Owner` mentions.
enum OwnerBadgeColor {
    private static let palette: [Color] = [
        Color(red: 0.28, green: 0.62, blue: 0.96), // Sky blue
        Color(red: 0.34, green: 0.74, blue: 0.36), // Leaf green
        Color(red: 0.88, green: 0.56, blue: 0.24), // Warm amber
        Color(red: 0.68, green: 0.46, blue: 0.94), // Soft violet
        Color(red: 0.20, green: 0.72, blue: 0.74), // Ocean teal
        Color(red: 0.90, green: 0.42, blue: 0.54)  // Coral rose
    ]

    static func color(for name: String) -> Color {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return Theme.muted }
        var hash: UInt64 = 5381
        for byte in cleaned.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return palette[Int(hash % UInt64(palette.count))]
    }
}

/// Native macOS-style document view & template popover anchored to the top toolbar switcher.
struct DocumentViewPopover: View {
    @Bindable var store: NoteStore
    @Binding var isPresented: Bool
    @Binding var showingNewTemplate: Bool
    @State private var showingAllTemplates = false

    private var openActionCount: Int {
        store.report?.actionItems.filter { !$0.completed }.count ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(MeetingViewMode.allCases) { mode in
                let isSelected = store.viewMode == mode
                let badge: String? = (mode == .actionItems && openActionCount > 0) ? "\(openActionCount)" : mode.shortcutLabel
                MenuRow(
                    icon: mode.icon,
                    title: mode.rawValue,
                    iconColor: mode.accentColor,
                    trailingIcon: isSelected ? "checkmark" : nil,
                    trailingText: isSelected ? nil : badge
                ) {
                    store.viewMode = mode
                    isPresented = false
                }
            }

            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
                .padding(.vertical, 5)

            MenuRow(
                icon: "rectangle.stack",
                title: "All templates",
                iconColor: Theme.pillPink,
                trailingIcon: showingAllTemplates ? "chevron.down" : "chevron.right",
                trailingText: showingAllTemplates ? nil : store.activeTemplateName
            ) {
                withAnimation(.easeOut(duration: 0.14)) {
                    showingAllTemplates.toggle()
                }
            }

            if showingAllTemplates {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(MeetingTemplate.allCases) { tpl in
                        let active = store.activeCustomTemplateID == nil && store.selectedTemplate == tpl
                        MenuRow(
                            icon: tpl.icon,
                            title: tpl.rawValue,
                            iconColor: tpl.accentColor,
                            trailingIcon: active ? "checkmark" : nil,
                            disabled: store.processingAI
                        ) {
                            store.activeCustomTemplateID = nil
                            store.selectedTemplate = tpl
                            isPresented = false
                            if store.report != nil || store.hasAudio || !store.draft.writing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Task { await store.process(withNotes: true, template: tpl) }
                            }
                        }
                    }

                    if !store.customTemplates.isEmpty {
                        Rectangle()
                            .fill(Theme.border)
                            .frame(height: 1)
                            .padding(.vertical, 3)
                            .padding(.horizontal, 6)

                        ForEach(store.customTemplates) { custom in
                            let active = store.activeCustomTemplateID == custom.id
                            HStack(spacing: 2) {
                                MenuRow(
                                    icon: custom.icon,
                                    title: custom.name,
                                    trailingIcon: active ? "checkmark" : nil,
                                    disabled: store.processingAI
                                ) {
                                    store.activeCustomTemplateID = custom.id
                                    isPresented = false
                                    if store.report != nil || store.hasAudio || !store.draft.writing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        Task { await store.process(withNotes: true) }
                                    }
                                }
                                Button {
                                    store.deleteCustomTemplate(id: custom.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Theme.subtle)
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.plain)
                                .help("Delete template")
                                .accessibilityLabel("Delete \(custom.name) template")
                            }
                        }
                    }
                }
                .padding(.leading, 10)
                .padding(.vertical, 2)
            }

            MenuRow(
                icon: "plus",
                title: "New template",
                disabled: store.processingAI
            ) {
                isPresented = false
                showingNewTemplate = true
            }

            MenuRow(
                icon: "arrow.clockwise",
                title: regenerateLabel,
                disabled: store.processingAI || store.isViewingActiveRecording || !canRegenerate
            ) {
                isPresented = false
                Task {
                    if store.viewMode == .emailFollowUp {
                        let tone = store.report?.followUpEmail?.tone ?? .concise
                        await store.generateFollowUpEmail(tone: tone)
                    } else if store.viewMode == .transcript && store.hasAudio {
                        await store.process(withNotes: false, forceRetranscribe: true)
                    } else {
                        await store.process(withNotes: true)
                    }
                }
            }
        }
        .padding(7)
        .frame(width: 246)
        .background(Theme.card)
    }

    private var regenerateLabel: String {
        switch store.viewMode {
        case .emailFollowUp:
            return store.report?.followUpEmail == nil ? "Draft follow-up email" : "Regenerate email"
        case .transcript:
            return store.passages.isEmpty ? "Transcribe audio" : "Re-transcribe"
        case .summary, .actionItems, .notes:
            return store.report == nil ? "Generate summary" : "Regenerate"
        }
    }

    private var canRegenerate: Bool {
        if store.viewMode == .transcript {
            return store.hasAudio
        }
        return store.hasAudio
            || !store.passages.isEmpty
            || !store.draft.writing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Clean native modal sheet to create a custom local AI summary template.
struct NewTemplateSheet: View {
    @Binding var isPresented: Bool
    let onCreate: (String, String, String) -> Void

    @State private var name = ""
    @State private var selectedIcon = "doc.text"
    @State private var guidance = ""

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !guidance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("New template")
                    .font(.system(size: 17, weight: .semibold))
                    .tracking(-0.2)
                Text("Guide how local AI structures your meeting summary, decisions, and action items.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("NAME")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(Theme.subtle)

                TextField("e.g. Customer Discovery, Weekly Sync", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.borderStrong, lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("ICON")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(Theme.subtle)

                HStack(spacing: 6) {
                    ForEach(CustomTemplate.availableIcons, id: \.self) { icon in
                        let selected = selectedIcon == icon
                        Button {
                            selectedIcon = icon
                        } label: {
                            Image(systemName: icon)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(selected ? Theme.obsidianFg : Theme.muted)
                                .frame(width: 32, height: 32)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(selected ? Theme.obsidian : Theme.surface)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(selected ? Color.clear : Theme.border, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("INSTRUCTIONS")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(Theme.subtle)

                TextEditor(text: $guidance)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(height: 96)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.borderStrong, lineWidth: 1))
                    .overlay(alignment: .topLeading) {
                        if guidance.isEmpty {
                            Text("Focus on customer pain points, requested features, pricing objections, and next follow-up dates…")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.subtle)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .allowsHitTesting(false)
                        }
                    }
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { isPresented = false }
                    .buttonStyle(SoftPillStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Create template") {
                    onCreate(name, selectedIcon, guidance)
                    isPresented = false
                }
                .buttonStyle(ObsidianPillStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(22)
        .frame(width: 420)
        .background(Theme.card)
    }
}
