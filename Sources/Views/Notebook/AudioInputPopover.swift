import SwiftUI
import AppKit

/// Custom, native-feeling popover for choosing audio capture mode, call source, and microphone.
struct AudioInputPopover: View {
    let session: RecordingSession
    var primaryActionTitle: String? = nil
    var primaryActionIcon: String = "mic.fill"
    var onPrimaryAction: (() -> Void)? = nil
    @State private var showAllApps = false

    private var canRunPrimaryAction: Bool {
        !(session.captureMode == .appAndMic && session.selection == nil && session.detectedCall == nil)
    }

    private var filteredApps: [RunningAppInfo] {
        if showAllApps { return session.apps }
        let smart = session.apps.filter { app in
            session.detectedCallPIDs.contains(app.pid)
            || session.activeAudioPIDs.contains(app.pid)
            || CallDetector.isCallOrBrowserApp(bundleID: app.bundleID)
            || session.selection == app.pid
        }
        return smart.isEmpty ? session.apps : smart
    }

    private var hasHiddenApps: Bool {
        let smartCount = session.apps.filter { app in
            session.detectedCallPIDs.contains(app.pid)
            || session.activeAudioPIDs.contains(app.pid)
            || CallDetector.isCallOrBrowserApp(bundleID: app.bundleID)
            || session.selection == app.pid
        }.count
        return smartCount > 0 && smartCount < session.apps.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header + Live Call Detection badge
            HStack(spacing: 8) {
                Text("Audio input")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 6)
                if let call = session.detectedCall {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(call.isMicActive ? Theme.live : Theme.live.opacity(0.75))
                            .frame(width: 6, height: 6)
                        Text(call.displayLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.live)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Theme.live.opacity(0.12), in: Capsule())
                    .fixedSize()
                }
            }

            // Custom 3-mode segmented control
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 3) {
                    ForEach(AudioCaptureMode.allCases) { mode in
                        let active = session.captureMode == mode
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) {
                                session.captureMode = mode
                            }
                            if mode == .appAndMic && session.apps.isEmpty {
                                Task { await session.loadApps() }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: mode.icon)
                                    .font(.system(size: 11, weight: .medium))
                                Text(mode.shortLabel)
                                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(active ? Theme.ink : Theme.muted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6.5)
                            .padding(.horizontal, 6)
                            .background(
                                Capsule()
                                    .fill(active ? Theme.card : Color.clear)
                                    .shadow(color: active ? .black.opacity(0.06) : .clear, radius: 2, y: 1)
                            )
                            .overlay(
                                Capsule()
                                    .stroke(active ? Theme.border : Color.clear, lineWidth: 1)
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Theme.surface, in: Capsule())
                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))

                Text(session.captureMode.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.subtle)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Specific App selector (only when One app mode is active)
            if session.captureMode == .appAndMic {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("CALL APP")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(Theme.subtle)
                        Spacer()
                        if hasHiddenApps {
                            Button {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    showAllApps.toggle()
                                }
                            } label: {
                                Text(showAllApps ? "Calls only" : "All apps")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Theme.muted)
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            Task { await session.loadApps() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10, weight: .medium))
                                Text("Refresh")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(Theme.muted)
                        }
                        .buttonStyle(.plain)
                        .disabled(session.isScanningApps || session.isBusyTransitioning)
                    }

                    if session.apps.isEmpty {
                        HStack(spacing: 8) {
                            if session.isScanningApps {
                                ProgressView().controlSize(.small)
                                Text("Scanning open apps…")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.subtle)
                            } else {
                                Text("No eligible app windows found.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.subtle)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border, lineWidth: 1))
                    } else {
                        ScrollView(showsIndicators: true) {
                            VStack(spacing: 2) {
                                ForEach(filteredApps) { app in
                                    let selected = session.selection == app.pid
                                    let detected = session.detectedCalls.first { $0.pid == app.pid }
                                    let playingAudio = session.activeAudioPIDs.contains(app.pid)
                                    HoverRow(selected: selected) {
                                        session.selection = app.pid
                                    } content: {
                                        HStack(spacing: 8) {
                                            if let icon = CallDetector.appIcon(for: app.pid) {
                                                Image(nsImage: icon)
                                                    .resizable()
                                                    .frame(width: 16, height: 16)
                                                    .clipShape(RoundedRectangle(cornerRadius: 3.5))
                                            } else {
                                                Image(systemName: "app.fill")
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(Theme.muted)
                                                    .frame(width: 16, height: 16)
                                            }
                                            Text(app.name)
                                                .font(.system(size: 12.5, weight: selected ? .medium : .regular))
                                                .foregroundStyle(Theme.ink)
                                                .lineLimit(1)
                                            if let detected {
                                                Text(detected.isConfirmedLive ? "Live call" : "Call")
                                                    .font(.system(size: 9.5, weight: .semibold))
                                                    .foregroundStyle(Theme.live)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1.5)
                                                    .background(Theme.live.opacity(0.12), in: Capsule())
                                                    .fixedSize()
                                            } else if playingAudio {
                                                HStack(spacing: 3) {
                                                    Image(systemName: "speaker.wave.2.fill")
                                                        .font(.system(size: 8.5))
                                                    Text("Audio")
                                                        .font(.system(size: 9.5, weight: .semibold))
                                                }
                                                .foregroundStyle(Theme.gpu)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(Theme.gpu.opacity(0.12), in: Capsule())
                                                .fixedSize()
                                            }
                                            Spacer(minLength: 4)
                                            if selected {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .foregroundStyle(Theme.ink)
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(4)
                        }
                        .frame(maxHeight: 156)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border, lineWidth: 1))
                    }
                }
            }

            // Microphone selector (CoreAudio HAL devices, instant live updates on Bluetooth/USB plug-in)
            VStack(alignment: .leading, spacing: 6) {
                Text("MICROPHONE")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(Theme.subtle)

                MicrophoneDeviceList(session: session, maxHeight: 148)
            }

            if session.captureMode != .micOnly {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.subtle)
                    Text("Uses macOS System Audio Recording")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.subtle)
                    Spacer()
                    Button("Permissions") {
                        session.openSystemAudioSettings()
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.muted)
                    .buttonStyle(.plain)
                }
            }
            if let primaryActionTitle, let onPrimaryAction {
                Divider()
                    .overlay(Theme.border)

                Button {
                    onPrimaryAction()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: primaryActionIcon)
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(primaryActionTitle)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(AccentPillStyle(color: Theme.recordRed))
                .disabled(!canRunPrimaryAction)
            }
        }
        .padding(16)
        .frame(width: 324)
        .background(Theme.card)
        .onAppear {
            session.refreshDevices()
            if session.captureMode == .appAndMic && session.apps.isEmpty {
                Task { await session.loadApps() }
            }
        }
    }
}

/// Shared CoreAudio HAL microphone device list used in both the audio dock popover and Settings -> Audio & Privacy.
struct MicrophoneDeviceList: View {
    @Bindable var session: RecordingSession
    var maxHeight: CGFloat? = nil
    var embedded: Bool = false

    var body: some View {
        Group {
            if let maxHeight {
                ScrollView(showsIndicators: true) {
                    deviceRows
                        .padding(4)
                }
                .frame(maxHeight: maxHeight)
            } else {
                deviceRows
                    .padding(6)
            }
        }
        .background(embedded ? Color.clear : Theme.surface, in: RoundedRectangle(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(embedded ? Color.clear : Theme.border, lineWidth: 1)
        )
        .onAppear {
            session.refreshDevices()
        }
    }

    private var deviceRows: some View {
        VStack(spacing: 2) {
            micRow(
                id: "",
                name: "System default",
                subtitle: session.defaultInputName,
                isBluetooth: false,
                sampleRate: nil
            )
            ForEach(session.inputDevices) { device in
                micRow(
                    id: device.uid,
                    name: device.name,
                    subtitle: nil,
                    isBluetooth: device.isBluetooth,
                    sampleRate: device.sampleRate
                )
            }
        }
    }

    private func micRow(id: String, name: String, subtitle: String?, isBluetooth: Bool, sampleRate: Double?) -> some View {
        let selected = session.microphone == id
        let rateLabel: String? = sampleRate.map { r in
            let khz = r / 1000.0
            if abs(khz.rounded() - khz) < 0.05 {
                return "\(Int(khz.rounded())) kHz"
            }
            return String(format: "%.1f kHz", khz)
        }
        return HoverRow(selected: selected) {
            session.microphone = id
        } content: {
            HStack(spacing: 8) {
                Image(systemName: id.isEmpty ? "waveform.circle" : (isBluetooth ? "headphones" : "mic"))
                    .font(.system(size: 12))
                    .foregroundStyle(selected ? Theme.ink : Theme.muted)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(.system(size: 12.5, weight: selected ? .medium : .regular))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.subtle)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let rateLabel {
                    Text(rateLabel)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.subtle)
                        .fixedSize()
                }
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                }
            }
        }
    }
}
