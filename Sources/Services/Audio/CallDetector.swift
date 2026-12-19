import AppKit
import CoreAudio
import CoreGraphics
import Foundation
import Synchronization

struct RunningAppInfo: Identifiable, Hashable, Sendable {
    let pid: pid_t
    let name: String
    let bundleID: String

    var id: pid_t { pid }
}

struct DetectedCall: Equatable, Identifiable, Sendable {
    let pid: pid_t
    let appName: String
    let displayLabel: String
    let bundleID: String
    let isMicActive: Bool
    let isAudioOutputActive: Bool
    let isBrowserCall: Bool
    /// True when CoreAudio confirms active call IO (bidirectional input+output, telephony daemon,
    /// or conferencing app actively capturing mic). False for speculative hints.
    let isConfirmedLive: Bool

    var id: pid_t { pid }
}

/// Snapshot emitted by `CallMonitor` on CoreAudio / Workspace state transitions.
struct AudioEnvironmentSnapshot: Equatable, Sendable {
    let detectedCalls: [DetectedCall]
    let activeAudioPIDs: Set<pid_t>
    let inputDevices: [AudioInputDevice]
    let defaultInputName: String?
}

/// Event-driven, zero-permission CoreAudio HAL call & device monitor.
///
/// Replaces 5-second main-thread polling with native HAL property listeners:
/// - `kAudioHardwarePropertyProcessObjectList` (audio clients joining/leaving)
/// - `kAudioProcessPropertyIsRunningInput` & `kAudioProcessPropertyIsRunningOutput` (exact millisecond a call starts/ends!)
/// - `kAudioHardwarePropertyDevices` & `DefaultInputDevice` (Bluetooth/USB mic hot-plug)
/// - `NSWorkspace` app launch/terminate notifications
///
/// Safety (@unchecked Sendable): All mutable state (`systemSubscriptions`, `processSubscriptions`,
/// `workspaceObservers`, `debounceWork`, `safetyTimer`, `isStarted`, `lastSnapshot`) is confined
/// exclusively to the serial `queue` (`Margin.callMonitor`), verified with `dispatchPrecondition`.
final class CallMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Margin.callMonitor", qos: .utility)
    private var systemSubscriptions: [AudioPropertySubscription] = []
    private var processSubscriptions: [AudioObjectID: [AudioPropertySubscription]] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    private var debounceWork: DispatchWorkItem?
    private var safetyTimer: DispatchSourceTimer?
    private var isStarted = false
    private var lastSnapshot: AudioEnvironmentSnapshot?
    /// Concrete struct wrapper so `Synchronization.Mutex` does not store a raw closure type as its
    /// generic `Value` (preventing Swift 6 `withLock` inout reabstraction-thunk accumulation).
    private struct SnapshotHandlerBox: Sendable {
        var handler: (@Sendable (AudioEnvironmentSnapshot) -> Void)?
    }

    private let _onUpdate = Mutex(SnapshotHandlerBox(handler: nil))

    var onUpdate: (@Sendable (AudioEnvironmentSnapshot) -> Void)? {
        get { _onUpdate.withLock { $0.handler } }
        set { _onUpdate.withLock { $0.handler = newValue } }
    }

    deinit {
        stop()
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.isStarted else { return }
            self.isStarted = true
            self.installSystemListeners()
            self.refreshProcessListenersAndEmit(force: true)

            // Low-frequency safety reconcile (15s) in case a third-party driver misses a HAL notification
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + .seconds(15), repeating: .seconds(15))
            timer.setEventHandler { [weak self] in
                self?.refreshProcessListenersAndEmit(force: false)
            }
            self.safetyTimer = timer
            timer.resume()
        }
    }

    func triggerRefresh() {
        queue.async { [weak self] in
            self?.refreshProcessListenersAndEmit(force: true)
        }
    }

    func stop() {
        queue.sync {
            guard isStarted else { return }
            isStarted = false
            debounceWork?.cancel()
            debounceWork = nil
            safetyTimer?.cancel()
            safetyTimer = nil
            for s in systemSubscriptions { s.invalidate() }
            systemSubscriptions.removeAll()
            for subs in processSubscriptions.values {
                for s in subs { s.invalidate() }
            }
            processSubscriptions.removeAll()
            let nc = NSWorkspace.shared.notificationCenter
            for obs in workspaceObservers { nc.removeObserver(obs) }
            workspaceObservers.removeAll()
        }
    }

    private func installSystemListeners() {
        dispatchPrecondition(condition: .onQueue(queue))
        let onProcessesChanged: @Sendable () -> Void = { [weak self] in
            self?.scheduleRefresh(rebindProcesses: true)
        }
        let onDevicesChanged: @Sendable () -> Void = { [weak self] in
            self?.scheduleRefresh(rebindProcesses: false)
        }

        if let s = AudioPropertySubscription(
            objectID: CoreAudioHAL.systemObject,
            selector: kAudioHardwarePropertyProcessObjectList,
            queue: queue,
            handler: onProcessesChanged
        ) {
            systemSubscriptions.append(s)
        }
        if let s = AudioPropertySubscription(
            objectID: CoreAudioHAL.systemObject,
            selector: kAudioHardwarePropertyDevices,
            queue: queue,
            handler: onDevicesChanged
        ) {
            systemSubscriptions.append(s)
        }
        if let s = AudioPropertySubscription(
            objectID: CoreAudioHAL.systemObject,
            selector: kAudioHardwarePropertyDefaultInputDevice,
            queue: queue,
            handler: onDevicesChanged
        ) {
            systemSubscriptions.append(s)
        }
        if let s = AudioPropertySubscription(
            objectID: CoreAudioHAL.systemObject,
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            queue: queue,
            handler: onDevicesChanged
        ) {
            systemSubscriptions.append(s)
        }

        let nc = NSWorkspace.shared.notificationCenter
        let launchObs = nc.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async { [weak self] in
                self?.scheduleRefresh(rebindProcesses: true)
            }
        }
        let termObs = nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async { [weak self] in
                self?.scheduleRefresh(rebindProcesses: true)
            }
        }
        workspaceObservers = [launchObs, termObs]
    }

    private func scheduleRefresh(rebindProcesses: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard isStarted else { return }
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isStarted else { return }
            if rebindProcesses {
                self.refreshProcessListenersAndEmit(force: false)
            } else {
                self.emitSnapshot(force: false)
            }
        }
        debounceWork = work
        queue.asyncAfter(deadline: .now() + .milliseconds(140), execute: work)
    }

    private func refreshProcessListenersAndEmit(force: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        let currentObjects = Set(CoreAudioHAL.getObjectIDList(
            CoreAudioHAL.systemObject,
            selector: kAudioHardwarePropertyProcessObjectList
        ))

        // Remove subscriptions for exited audio clients
        for (obj, subs) in processSubscriptions where !currentObjects.contains(obj) {
            for s in subs { s.invalidate() }
            processSubscriptions.removeValue(forKey: obj)
        }

        // Subscribe to IsRunningInput & IsRunningOutput on every newly connected audio client
        let myPID = getpid()
        for obj in currentObjects where processSubscriptions[obj] == nil {
            let pid = pid_t(CoreAudioHAL.getInt32(obj, selector: kAudioProcessPropertyPID) ?? 0)
            if pid == myPID { continue }
            var subs = [AudioPropertySubscription]()
            if let sIn = AudioPropertySubscription(
                objectID: obj,
                selector: kAudioProcessPropertyIsRunningInput,
                queue: queue,
                handler: { [weak self] in self?.scheduleRefresh(rebindProcesses: false) }
            ) {
                subs.append(sIn)
            }
            if let sOut = AudioPropertySubscription(
                objectID: obj,
                selector: kAudioProcessPropertyIsRunningOutput,
                queue: queue,
                handler: { [weak self] in self?.scheduleRefresh(rebindProcesses: false) }
            ) {
                subs.append(sOut)
            }
            if !subs.isEmpty {
                processSubscriptions[obj] = subs
            }
        }

        emitSnapshot(force: force)
    }

    private func emitSnapshot(force: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        let snapshot = CallDetector.snapshot()
        if force || snapshot != lastSnapshot {
            lastSnapshot = snapshot
            onUpdate?(snapshot)
        }
    }
}

/// CoreAudio-backed macOS call & audio-client detector (zero Screen Recording permission required).
///
/// Uses CoreAudio HAL per-process `IsRunningInput` + `IsRunningOutput` flags and BSD process-tree
/// ancestry (`ppid`) to detect live calls across Teams (`modulehost`), Zoom, WhatsApp, FaceTime,
/// iPhone Continuity Phone (`avconferenced` / `callservicesd`), Slack Huddles, Discord, and all
/// browser WebRTC calls (Google Meet, Teams Web, Zoom Web in Chrome/Safari/Arc/Edge/Brave/Firefox).
enum CallDetector {
    private static let nativeCallBundleIDs: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams": "Teams",
        "com.microsoft.teams2": "Teams",
        "com.hnc.Discord": "Discord",
        "com.hnc.DiscordPTB": "Discord",
        "com.hnc.DiscordCanary": "Discord",
        "com.tinyspeck.slackmacgap": "Slack",
        "com.apple.FaceTime": "FaceTime",
        "com.apple.mobilephone": "Phone",
        "com.cisco.webexmeetingsapp": "Webex",
        "net.whatsapp.WhatsApp": "WhatsApp",
        "app.tuple.app": "Tuple",
        "co.around.Around": "Around",
        "com.loom.desktop": "Loom",
        "ru.keepcoder.Telegram": "Telegram",
        "org.whispersystems.signal-desktop": "Signal",
        "com.facebook.archon": "Messenger",
    ]

    private static let excludedBundleIDs: Set<String> = [
        "com.apple.finder",
    ]

    private static let browserBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "company.thebrowser.Browser",   // Arc
        "company.thebrowser.dia",       // Dia
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "com.kagi.kagimacOS",           // Orion
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
    ]

    private static let browserCallKeywords: [(needle: String, label: String)] = [
        ("meet -", "Google Meet"),
        ("google meet", "Google Meet"),
        ("meet.google.com", "Google Meet"),
        ("microsoft teams", "Teams"),
        ("zoom meeting", "Zoom"),
        ("zoom workplace", "Zoom"),
        ("huddle", "Slack Huddle"),
        ("discord", "Discord"),
        ("whereby", "Whereby"),
        ("jitsi meet", "Jitsi"),
        ("riverside", "Riverside"),
        ("daily.co", "Daily"),
    ]

    /// Captures a consistent snapshot of active calls, apps outputting audio, and connected input devices.
    static func snapshot() -> AudioEnvironmentSnapshot {
        let processes = CoreAudioHAL.allAudioProcesses()
        let running = NSWorkspace.shared.runningApplications
        let byPID = Dictionary(
            running.filter { $0.processIdentifier > 0 }.map { ($0.processIdentifier, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let myPID = getpid()

        // Aggregate per-owning-app audio activity across parent + all child helpers / daemons
        struct AppAudioActivity {
            var app: NSRunningApplication
            var hasInput = false
            var hasOutput = false
            var isTelephonyDaemon = false
        }

        var activityByAppPID = [pid_t: AppAudioActivity]()
        var activeAudioPIDs = Set<pid_t>()

        func recordActivity(for app: NSRunningApplication, input: Bool, output: Bool, daemon: Bool = false) {
            let pid = app.processIdentifier
            guard pid != myPID else { return }
            var entry = activityByAppPID[pid] ?? AppAudioActivity(app: app)
            if input { entry.hasInput = true }
            if output { entry.hasOutput = true; activeAudioPIDs.insert(pid) }
            if daemon { entry.isTelephonyDaemon = true }
            activityByAppPID[pid] = entry
        }

        for proc in processes {
            guard proc.isRunningInput || proc.isRunningOutput else { continue }
            if proc.pid == myPID || CoreAudioHAL.isDescendant(proc.pid, of: myPID) { continue }

            // 1. Apple telephony daemons (FaceTime & Continuity iPhone Phone calls)
            if CoreAudioHAL.isAppleTelephonyDaemon(proc) {
                let targetApp = running.first { $0.bundleIdentifier == "com.apple.FaceTime" }
                    ?? running.first { $0.bundleIdentifier == "com.apple.mobilephone" }
                if let targetApp {
                    recordActivity(for: targetApp, input: proc.isRunningInput, output: proc.isRunningOutput, daemon: true)
                } else {
                    // Phone / FaceTime call running via daemon even without visible UI app
                    activeAudioPIDs.insert(proc.pid)
                }
                continue
            }

            // 2. Direct match or BSD parent-tree walk (maps Teams ModuleHost, Chrome Helper, Electron helpers!)
            if let owner = CoreAudioHAL.owningRegularApp(for: proc.pid, runningByPID: byPID) {
                recordActivity(for: owner, input: proc.isRunningInput, output: proc.isRunningOutput)
                continue
            }

            // 3. WebKit XPC helpers -> Safari
            if proc.bundleID.hasPrefix("com.apple.WebKit") {
                if let safari = running.first(where: {
                    $0.bundleIdentifier == "com.apple.Safari" || $0.bundleIdentifier == "com.apple.SafariTechnologyPreview"
                }) {
                    recordActivity(for: safari, input: proc.isRunningInput, output: proc.isRunningOutput)
                }
                continue
            }

            // 4. Bundle-ID prefix fallback (e.g., com.microsoft.teams2.modulehost -> com.microsoft.teams2)
            if !proc.bundleID.isEmpty {
                if let owner = running.first(where: { app in
                    guard app.activationPolicy == .regular, let mainID = app.bundleIdentifier, !mainID.isEmpty else {
                        return false
                    }
                    return proc.bundleID == mainID || proc.bundleID.hasPrefix(mainID + ".")
                }) {
                    recordActivity(for: owner, input: proc.isRunningInput, output: proc.isRunningOutput)
                }
            }
        }

        // Optional browser tab label enrichment (only populates when macOS allows window titles)
        var browserTitleHints = [pid_t: String]()
        if let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for info in windowList {
                guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                      browserTitleHints[pid] == nil,
                      let app = byPID[pid],
                      let bundleID = app.bundleIdentifier,
                      browserBundleIDs.contains(bundleID),
                      let title = info[kCGWindowName as String] as? String,
                      !title.isEmpty else { continue }
                let lower = title.lowercased()
                if let match = browserCallKeywords.first(where: { lower.contains($0.needle) }) {
                    browserTitleHints[pid] = match.label
                }
            }
        }

        // Build confirmed live calls sorted by signal strength (bidirectional calls & telephony first!)
        var detected = [DetectedCall]()
        for (_, act) in activityByAppPID {
            let bundleID = act.app.bundleIdentifier ?? ""
            let isBrowser = browserBundleIDs.contains(bundleID)
            let knownName = nativeCallBundleIDs[bundleID]
            let isKnownCallApp = knownName != nil || isCallPWA(bundleID: bundleID)
            let appName = act.app.localizedName ?? knownName ?? "Call"

            let isBidirectional = act.hasInput && act.hasOutput
            let isConfirmed: Bool
            if act.isTelephonyDaemon {
                isConfirmed = true
            } else if isBidirectional {
                // Any app simultaneously reading mic + playing speaker is in a live call (Meet, Teams, Zoom, WhatsApp, Discord...)
                isConfirmed = true
            } else if isKnownCallApp && act.hasInput {
                // Known call app actively holding the microphone (even if remote peer is muted/quiet)
                isConfirmed = true
            } else if isBrowser && act.hasInput {
                // Browser tab actively holding the microphone (Google Meet / Zoom Web / Teams Web)
                isConfirmed = true
            } else {
                isConfirmed = false
            }

            guard isConfirmed else { continue }

            let displayLabel: String
            if let tabHint = browserTitleHints[act.app.processIdentifier] {
                displayLabel = "\(tabHint) · \(appName)"
            } else if let knownName {
                displayLabel = knownName
            } else if isBrowser {
                displayLabel = "Web Call · \(appName)"
            } else {
                displayLabel = appName
            }

            detected.append(DetectedCall(
                pid: act.app.processIdentifier,
                appName: appName,
                displayLabel: displayLabel,
                bundleID: bundleID,
                isMicActive: act.hasInput,
                isAudioOutputActive: act.hasOutput,
                isBrowserCall: isBrowser,
                isConfirmedLive: true
            ))
        }

        // Also handle Continuity iPhone / FaceTime daemon running without a regular UI app window
        let hasAppleCallAlready = detected.contains {
            $0.bundleID == "com.apple.FaceTime" || $0.bundleID == "com.apple.mobilephone"
        }
        if !hasAppleCallAlready {
            if let daemon = processes.first(where: { CoreAudioHAL.isAppleTelephonyDaemon($0) && ($0.isRunningInput || $0.isRunningOutput) }) {
                detected.append(DetectedCall(
                    pid: daemon.pid,
                    appName: "Phone / FaceTime",
                    displayLabel: "Phone Call",
                    bundleID: "com.apple.FaceTime",
                    isMicActive: daemon.isRunningInput,
                    isAudioOutputActive: daemon.isRunningOutput,
                    isBrowserCall: false,
                    isConfirmedLive: true
                ))
            }
        }

        // Sort: bidirectional active calls first, then telephony/known call apps, then alphabetical
        detected.sort { lhs, rhs in
            let lBi = lhs.isMicActive && lhs.isAudioOutputActive
            let rBi = rhs.isMicActive && rhs.isAudioOutputActive
            if lBi != rBi { return lBi }
            if lhs.isAudioOutputActive != rhs.isAudioOutputActive { return lhs.isAudioOutputActive }
            return lhs.displayLabel.localizedCaseInsensitiveCompare(rhs.displayLabel) == .orderedAscending
        }

        let devices = CoreAudioHAL.inputDevices()
        let defaultName = devices.first(where: \.isDefault)?.name
            ?? CoreAudioHAL.defaultInputDeviceID().flatMap { CoreAudioHAL.deviceName(for: $0) }

        return AudioEnvironmentSnapshot(
            detectedCalls: detected,
            activeAudioPIDs: activeAudioPIDs,
            inputDevices: devices,
            defaultInputName: defaultName
        )
    }

    static func appIcon(for pid: pid_t) -> NSImage? {
        NSRunningApplication(processIdentifier: pid)?.icon
    }

    static func isRegularUserApp(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        guard app.activationPolicy == .regular else { return false }
        if let bundle = app.bundleIdentifier, excludedBundleIDs.contains(bundle) { return false }
        return true
    }

    static func isCallOrBrowserApp(bundleID: String) -> Bool {
        if nativeCallBundleIDs[bundleID] != nil || browserBundleIDs.contains(bundleID) {
            return true
        }
        return isCallPWA(bundleID: bundleID)
    }

    private static func isCallPWA(bundleID: String) -> Bool {
        bundleID.contains(".app.")
            && (bundleID.localizedCaseInsensitiveContains("meet") || bundleID.localizedCaseInsensitiveContains("teams"))
    }
}
