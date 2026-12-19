import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers

struct NoteFileRow: View {
    let filename: String
    let url: URL
    let isPDF: Bool
    let sizeLabel: String
    let onPreview: () -> Void
    let onOpenExternal: () -> Void
    let onDelete: () -> Void
    @State private var hovered = false

    private var pdfThumbnail: NSImage? {
        guard isPDF else { return nil }
        return AttachmentPreviewCache.pdfThumbnail(for: url)
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onPreview) {
                HStack(spacing: 12) {
                    if let thumb = pdfThumbnail {
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 34, height: 42)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.border, lineWidth: 1))
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7)
                                .fill(Theme.surface)
                                .frame(width: 34, height: 34)
                            Image(systemName: isPDF ? "doc.richtext" : "doc")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Theme.muted)
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(filename)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(isPDF ? "PDF Document" : (url.pathExtension.isEmpty ? "File" : url.pathExtension.uppercased()))
                            if !sizeLabel.isEmpty {
                                Text("·")
                                Text(sizeLabel)
                            }
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.subtle)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            IconToolbarButton(icon: "eye", help: "Quick preview in app", action: onPreview)
            IconToolbarButton(icon: "arrow.up.right.square", help: "Open in Preview", action: onOpenExternal)
            IconToolbarButton(icon: "trash", help: "Remove file", action: onDelete)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(hovered ? Theme.hover : Theme.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
        .onHover { hovered = $0 }
    }
}

/// Universal in-app quick preview overlay for Images, multi-page PDFs (PDFKit), and text/code files,
/// with a one-click "Open in Preview" button.
struct FilePreviewOverlay: View {
    let url: URL
    let onClose: () -> Void

    private var ext: String { url.pathExtension.lowercased() }
    private var isImage: Bool { ["png", "jpg", "jpeg", "heic", "webp", "gif", "tiff", "bmp"].contains(ext) }
    private var isPDF: Bool { ext == "pdf" }
    private var isText: Bool { ["txt", "md", "markdown", "json", "csv", "swift", "py", "js", "ts", "html", "css", "yml", "yaml", "xml", "log"].contains(ext) }

    var body: some View {
        ZStack {
            Color.black.opacity(0.76)
                .ignoresSafeArea()
                .onTapGesture { onClose() }

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text(url.lastPathComponent)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                    Spacer()
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label("Open in Preview", systemImage: "arrow.up.right.square")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(.white.opacity(0.16), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)

                Group {
                    if isImage, let img = AttachmentPreviewCache.image(for: url) {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
                            .padding(.horizontal, 36)
                            .padding(.bottom, 28)
                    } else if isPDF {
                        PDFKitViewer(url: url)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
                            .padding(.horizontal, 36)
                            .padding(.bottom, 28)
                    } else if isText, let content = try? String(contentsOf: url, encoding: .utf8) {
                        ScrollView {
                            Text(content)
                                .font(.system(size: 13, design: ext == "md" || ext == "txt" ? .default : .monospaced))
                                .foregroundStyle(Theme.ink)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(24)
                        }
                        .frame(maxWidth: 760, maxHeight: 620)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 36)
                        .padding(.bottom, 28)
                    } else {
                        VStack(spacing: 14) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                .resizable()
                                .frame(width: 64, height: 64)
                            Text(url.lastPathComponent)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                            Button {
                                NSWorkspace.shared.open(url)
                            } label: {
                                Label("Open with default app", systemImage: "arrow.up.right.square")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(.white, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
    }
}

struct PDFKitViewer: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = NSColor(calibratedRed: 0.14, green: 0.14, blue: 0.15, alpha: 1)
        view.document = PDFDocument(url: url)
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url {
            view.document = PDFDocument(url: url)
        }
    }
}

struct InlineImageBlock: View {
    let image: NSImage
    let filename: String
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onExpand: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onDelete: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 560, maxHeight: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(hovered ? Theme.borderStrong : Theme.border, lineWidth: 1)
                    )
                    .onTapGesture(count: 2) { onExpand() }

                if hovered {
                    HStack(spacing: 3) {
                        IconToolbarButton(icon: "arrow.up.left.and.arrow.down.right", help: "Expand image", action: onExpand)
                        if canMoveUp {
                            IconToolbarButton(icon: "arrow.up", help: "Move up", action: onMoveUp)
                        }
                        if canMoveDown {
                            IconToolbarButton(icon: "arrow.down", help: "Move down", action: onMoveDown)
                        }
                        IconToolbarButton(icon: "trash", help: "Remove image", action: onDelete)
                    }
                    .padding(3)
                    .background(Theme.card.opacity(0.95), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.borderStrong, lineWidth: 1))
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                    .padding(6)
                    .transition(.opacity)
                }
            }
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
            Spacer(minLength: 0)
        }
    }
}

/// Interactive gap zone between document blocks:
/// - Hovering between two non-text blocks (e.g. Table ↔ Image) reveals a clickable "+ Add text" inserter.
/// - Dragging a file over any gap highlights a crisp green insertion line showing exact placement.
struct BlockGapZone: View {
    let allowAddText: Bool
    let onAddText: () -> Void
    let onDropFiles: ([URL]) -> Void

    @State private var hovered = false
    @State private var dropTargeted = false

    var body: some View {
        ZStack {
            if dropTargeted {
                HStack(spacing: 0) {
                    Circle()
                        .fill(Theme.gpu)
                        .frame(width: 7, height: 7)
                    Rectangle()
                        .fill(Theme.gpu)
                        .frame(height: 2)
                    Text("Drop here")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.gpu, in: Capsule())
                        .padding(.leading, 6)
                }
                .transition(.opacity)
            } else if allowAddText && hovered {
                Button(action: onAddText) {
                    HStack(spacing: 8) {
                        Rectangle().fill(Theme.borderStrong).frame(height: 1)
                        HStack(spacing: 4) {
                            Image(systemName: "plus").font(.system(size: 9.5, weight: .bold))
                            Text("Add text").font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Theme.surface, in: Capsule())
                        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                        Rectangle().fill(Theme.borderStrong).frame(height: 1)
                    }
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: dropTargeted ? 24 : (allowAddText ? 20 : 12))
        .contentShape(Rectangle())
        .onTapGesture {
            if allowAddText { onAddText() }
        }
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: hovered)
        .animation(.easeOut(duration: 0.12), value: dropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            var accepted = false
            for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL?
                    if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        url = item as? URL
                    }
                    if let url {
                        Task { @MainActor in onDropFiles([url]) }
                    }
                }
            }
            return accepted
        }
    }
}
