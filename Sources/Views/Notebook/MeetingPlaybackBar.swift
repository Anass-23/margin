import SwiftUI

/// Dedicated leaf view observing `AudioPlayerController` so 20 Hz playback ticks never re-evaluate
/// parent window or text-editor views.
struct MeetingPlaybackBar: View {
    let player: AudioPlayerController
    let onTogglePlay: () -> Void
    let onSeek: (TimeInterval) -> Void
    var recordingSession: RecordingSession? = nil
    var onContinueRecording: (() -> Void)? = nil

    @State private var isScrubbing = false
    @State private var scrubFraction: Double = 0
    @State private var hoverFraction: Double?
    @State private var playHovered = false
    @State private var speedHovered = false
    @State private var continueHovered = false
    @State private var showContinuePopover = false

    private var displayedProgress: Double {
        isScrubbing ? scrubFraction : player.progress
    }

    private var displayedTime: TimeInterval {
        if isScrubbing, player.duration > 0 {
            return scrubFraction * player.duration
        }
        return player.currentTime
    }

    private var bars: [Float] {
        if !player.waveform.isEmpty {
            return player.waveform
        }
        // Gentle placeholder silhouette while async waveform extraction completes (~10-25ms)
        return (0..<AudioPlayerController.barCount).map { i in
            let wave = 0.24 + 0.14 * sin(Double(i) * 0.45)
            return Float(wave)
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            // Play / Pause button
            Button(action: onTogglePlay) {
                Image(systemName: player.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .offset(x: player.playing ? 0 : 0.8)
                    .frame(width: 28, height: 28)
                    .background(
                        Circle().fill(playHovered ? Theme.hover : Color.clear)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { playHovered = $0 }
            .help(player.playing ? "Pause meeting playback" : "Play meeting recording")
            .accessibilityLabel(player.playing ? "Pause playback" : "Play recording")

            // Interactive real waveform scrubber
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let height = geo.size.height
                let activeBars = bars
                let activeProgress = displayedProgress
                let hoverFrac = hoverFraction

                Canvas { context, size in
                    let count = activeBars.count
                    guard count > 0 else { return }
                    let spacing: CGFloat = 2.0
                    let totalSpacing = spacing * CGFloat(max(0, count - 1))
                    let barWidth = max(1.8, (size.width - totalSpacing) / CGFloat(count))
                    let midY = size.height / 2

                    for i in 0..<count {
                        let x = CGFloat(i) * (barWidth + spacing)
                        let centerFrac = (x + barWidth / 2) / size.width
                        let amp = CGFloat(min(1, max(0.10, activeBars[i])))
                        let barHeight = max(3.5, amp * (size.height - 4))
                        let rect = CGRect(
                            x: x,
                            y: midY - barHeight / 2,
                            width: barWidth,
                            height: barHeight
                        )
                        let path = Path(roundedRect: rect, cornerRadius: barWidth / 2)

                        let isPlayed = centerFrac <= activeProgress
                        let isHoverPreview = !isPlayed && hoverFrac != nil && centerFrac <= (hoverFrac ?? 0)
                        if isPlayed {
                            context.fill(path, with: .color(Theme.crimson))
                        } else if isHoverPreview {
                            context.fill(path, with: .color(Theme.crimson.opacity(0.40)))
                        } else {
                            context.fill(path, with: .color(Theme.subtle.opacity(0.36)))
                        }
                    }

                    // Crisp playhead needle while playing, scrubbing, or hovering
                    let markerFrac = isScrubbing ? activeProgress : hoverFrac
                    if let frac = markerFrac {
                        let mx = min(max(1, CGFloat(frac) * size.width), size.width - 1)
                        let needle = Path(roundedRect: CGRect(x: mx - 0.75, y: 1, width: 1.5, height: size.height - 2), cornerRadius: 0.75)
                        context.fill(needle, with: .color(Theme.ink.opacity(isScrubbing ? 0.95 : 0.45)))
                    }
                }
                .frame(width: width, height: height)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc):
                        hoverFraction = min(1, max(0, Double(loc.x / width)))
                    case .ended:
                        hoverFraction = nil
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let frac = min(1, max(0, Double(value.location.x / width)))
                            isScrubbing = true
                            scrubFraction = frac
                        }
                        .onEnded { value in
                            let frac = min(1, max(0, Double(value.location.x / width)))
                            isScrubbing = false
                            if player.duration > 0 {
                                onSeek(frac * player.duration)
                            }
                        }
                )
            }
            .frame(width: 224, height: 26)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Meeting audio timeline")
            .accessibilityValue("\(AudioPlayerController.formatTime(displayedTime)) of \(player.formattedDuration)")

            // Time readout (current time, plus subtle total duration on hover or when known)
            HStack(spacing: 3) {
                Text(AudioPlayerController.formatTime(displayedTime))
                    .foregroundStyle(isScrubbing || player.playing ? Theme.ink : Theme.muted)
                if player.duration > 0 {
                    Text("/ \(player.formattedDuration)")
                        .foregroundStyle(Theme.subtle)
                }
            }
            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .fixedSize()

            // Playback rate cycler (1x / 1.25x / 1.5x / 2x / 0.75x)
            Button {
                player.cyclePlaybackRate()
            } label: {
                Text(player.playbackRateLabel)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(abs(player.playbackRate - 1.0) > 0.01 ? Theme.ink : Theme.muted)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(speedHovered || abs(player.playbackRate - 1.0) > 0.01 ? Theme.surface : Color.clear)
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { speedHovered = $0 }
            .help("Change playback speed (1x, 1.25x, 1.5x, 2x, 0.75x)")
            .accessibilityLabel("Playback speed")
            .accessibilityValue(player.playbackRateLabel)

            if let onContinueRecording {
                Rectangle()
                    .fill(Theme.border)
                    .frame(width: 1, height: 14)

                Button {
                    if let session = recordingSession {
                        session.refreshDevices()
                        session.refreshCallDetection()
                        showContinuePopover.toggle()
                    } else {
                        onContinueRecording()
                    }
                } label: {
                    Image(systemName: "mic.badge.plus")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(continueHovered || showContinuePopover ? Theme.recordRed : Theme.muted)
                        .frame(width: 26, height: 26)
                        .background(
                            Circle().fill(continueHovered || showContinuePopover ? Theme.recordRed.opacity(0.10) : Color.clear)
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { continueHovered = $0 }
                .help("Continue recording into this meeting")
                .accessibilityLabel("Continue recording into this meeting")
                .popover(isPresented: $showContinuePopover, arrowEdge: .top) {
                    if let session = recordingSession {
                        AudioInputPopover(
                            session: session,
                            primaryActionTitle: "Continue recording",
                            primaryActionIcon: "mic.fill",
                            onPrimaryAction: {
                                showContinuePopover = false
                                onContinueRecording()
                            }
                        )
                    }
                }
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
        .background(Theme.card, in: Capsule())
        .overlay(Capsule().stroke(Theme.borderStrong, lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 20, y: 8)
    }
}
