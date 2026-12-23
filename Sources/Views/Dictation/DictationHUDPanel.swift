import AppKit
import SwiftUI

/// Non-activating floating HUD panel that shows live dictation waveform & status above any app
/// without ever stealing keyboard focus from Mail, Gmail, Notes, Slack, or the active editor.
@MainActor
final class DictationHUDPanel: NSPanel {
    private var hostingView: NSHostingView<DictationHUDView>?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 56),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        ignoresMouseEvents = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(controller: GlobalDictationController) {
        let rootView = DictationHUDView(controller: controller)
        if let hostingView {
            hostingView.rootView = rootView
        } else {
            let hosting = NSHostingView(rootView: rootView)
            hosting.sizingOptions = [.intrinsicContentSize]
            contentView = hosting
            self.hostingView = hosting
        }

        hostingView?.layoutSubtreeIfNeeded()
        let fittedSize = hostingView?.fittingSize ?? NSSize(width: 260, height: 48)
        let targetWidth = max(180, min(420, fittedSize.width))
        let targetHeight = max(44, min(64, fittedSize.height))

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        if let screen {
            let visible = screen.visibleFrame
            let x = visible.midX - (targetWidth / 2)
            let y = visible.minY + 28
            setFrame(NSRect(x: round(x), y: round(y), width: targetWidth, height: targetHeight), display: true)
        }

        alphaValue = 1
        orderFrontRegardless()
    }

    func hideAnimated() {
        guard isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            self.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.alphaValue < 0.05 else { return }
                self.orderOut(nil)
            }
        })
    }
}

private struct DictationHUDView: View {
    let controller: GlobalDictationController

    var body: some View {
        HStack(spacing: 10) {
            switch controller.state {
            case .idle:
                EmptyView()

            case .listening:
                HStack(spacing: 8) {
                    Circle()
                        .fill(Theme.crimson)
                        .frame(width: 8, height: 8)

                    Text(controller.formattedElapsed)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                        .monospacedDigit()

                    waveformBars

                    Button {
                        controller.cancelDictation()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 22, height: 22)
                            .background(Theme.surface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Cancel (Esc)")

                    Button {
                        controller.finishDictation()
                    } label: {
                        Text("Done")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.obsidianFg)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(Theme.obsidian, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

            case .transcribing:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.8)
                    Text("Transcribing…")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.ink)
                }

            case .polishing:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.8)
                    Text("Polishing with Ollama…")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.ink)
                }

            case .completed(let message):
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.live)
                    Text(message)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                }

            case .error(let message):
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Theme.borderStrong.opacity(0.75), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.18), radius: 14, y: 6)
        .padding(6)
        .fixedSize()
    }

    private var waveformBars: some View {
        HStack(spacing: 2.5) {
            ForEach(Array(controller.levelHistory.enumerated()), id: \.offset) { _, lvl in
                Capsule()
                    .fill(Theme.crimson)
                    .frame(width: 2.5, height: max(4, CGFloat(lvl) * 18))
            }
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.08), value: controller.levelHistory)
    }
}
