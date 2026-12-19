import CoreAudio
import Foundation
import AppKit
import Darwin

/// Describes a physical or virtual audio input device enumerated from CoreAudio HAL.
struct AudioInputDevice: Identifiable, Hashable, Sendable {
    let deviceID: AudioObjectID
    let uid: String
    let name: String
    let sampleRate: Double
    let isDefault: Bool
    let isBluetooth: Bool

    var id: String { uid }
}

/// Snapshot of a client process currently registered with the CoreAudio HAL.
struct AudioProcessSnapshot: Sendable {
    let objectID: AudioObjectID
    let pid: pid_t
    let parentPID: pid_t
    let bundleID: String
    let executablePath: String
    let isRunning: Bool
    let isRunningInput: Bool
    let isRunningOutput: Bool
}

/// RAII wrapper around `AudioObjectAddPropertyListenerBlock` so CoreAudio HAL listeners
/// are always deterministically removed without leaking closures.
///
/// Safety (@unchecked Sendable): Created and invalidated exclusively on the owning serial `queue`.
final class AudioPropertySubscription: @unchecked Sendable {
    private let objectID: AudioObjectID
    private let address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private var block: AudioObjectPropertyListenerBlock?

    init?(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        queue: DispatchQueue,
        handler: @escaping @Sendable () -> Void
    ) {
        self.objectID = objectID
        self.address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        self.queue = queue
        let listenerBlock: AudioObjectPropertyListenerBlock = { _, _ in
            handler()
        }
        var addr = self.address
        let status = AudioObjectAddPropertyListenerBlock(objectID, &addr, queue, listenerBlock)
        guard status == noErr else { return nil }
        self.block = listenerBlock
    }

    func invalidate() {
        guard let block else { return }
        self.block = nil
        var addr = address
        AudioObjectRemovePropertyListenerBlock(objectID, &addr, queue, block)
    }

    deinit {
        invalidate()
    }
}

/// Type-safe, memory-safe CoreAudio HAL wrappers and process-tree resolution utilities.
enum CoreAudioHAL {
    static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    /// Real-time-safe monotonic uptime in seconds (reads hardware timer directly via C vDSO,
    /// zero Objective-C dispatch or allocations — safe to call from CoreAudio HAL IOProcs).
    @inline(__always)
    static func monotonicUptime() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000.0
    }

    // MARK: - Primitive Property Readers

    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func getUInt32(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32? {
        var addr = address(selector, scope: scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func getInt32(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> Int32? {
        var addr = address(selector, scope: scope)
        var value: Int32 = 0
        var size = UInt32(MemoryLayout<Int32>.size)
        guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func getFloat64(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> Float64? {
        var addr = address(selector, scope: scope)
        var value: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func getAudioObjectID(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectID? {
        var addr = address(selector, scope: scope)
        var value = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &value) == noErr,
              value != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return value
    }

    static func getString(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> String? {
        var addr = address(selector, scope: scope)
        var cfValue: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &cfValue) == noErr,
              let retained = cfValue?.takeRetainedValue() else { return nil }
        return retained as String
    }

    static func getObjectIDList(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID] {
        var addr = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(objectID, &addr, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var values = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &values) == noErr else {
            return []
        }
        return values
    }

    static func getASBD(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioStreamBasicDescription? {
        var addr = address(selector, scope: scope)
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &asbd) == noErr else { return nil }
        return asbd
    }

    /// Returns the per-buffer channel counts for a device's input or output `AudioBufferList` layout.
    static func streamBufferChannelCounts(
        deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> [Int] {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, raw) == noErr else {
            return []
        }
        let ablPtr = raw.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        return buffers.map { Int($0.mNumberChannels) }
    }

    // MARK: - Devices

    static func defaultInputDeviceID() -> AudioObjectID? {
        getAudioObjectID(systemObject, selector: kAudioHardwarePropertyDefaultInputDevice)
    }

    static func defaultOutputDeviceID() -> AudioObjectID? {
        getAudioObjectID(systemObject, selector: kAudioHardwarePropertyDefaultOutputDevice)
    }

    static func deviceUID(for deviceID: AudioObjectID) -> String? {
        getString(deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    static func deviceName(for deviceID: AudioObjectID) -> String? {
        getString(deviceID, selector: kAudioObjectPropertyName)
    }

    static func nominalSampleRate(for deviceID: AudioObjectID) -> Double? {
        getFloat64(deviceID, selector: kAudioDevicePropertyNominalSampleRate)
    }

    static func isDeviceAlive(_ deviceID: AudioObjectID) -> Bool {
        (getUInt32(deviceID, selector: kAudioDevicePropertyDeviceIsAlive) ?? 0) != 0
    }

    static func isDeviceRunningSomewhere(_ deviceID: AudioObjectID) -> Bool {
        (getUInt32(deviceID, selector: kAudioDevicePropertyDeviceIsRunningSomewhere) ?? 0) != 0
    }

    static func transportType(for deviceID: AudioObjectID) -> UInt32 {
        getUInt32(deviceID, selector: kAudioDevicePropertyTransportType) ?? 0
    }

    static func deviceID(forUID uid: String) -> AudioObjectID? {
        guard !uid.isEmpty else { return nil }
        for id in getObjectIDList(systemObject, selector: kAudioHardwarePropertyDevices) {
            if deviceUID(for: id) == uid {
                return id
            }
        }
        return nil
    }

    /// Returns all real audio input devices currently attached to the Mac (excluding Margin's own private taps).
    static func inputDevices() -> [AudioInputDevice] {
        let defaultID = defaultInputDeviceID()
        let all = getObjectIDList(systemObject, selector: kAudioHardwarePropertyDevices)
        var result = [AudioInputDevice]()
        var seenUIDs = Set<String>()

        for id in all {
            guard isDeviceAlive(id) else { continue }
            let inputBuffers = streamBufferChannelCounts(deviceID: id, scope: kAudioDevicePropertyScopeInput)
            let totalInputChannels = inputBuffers.reduce(0, +)
            guard totalInputChannels > 0 else { continue }

            guard let uid = deviceUID(for: id), !uid.isEmpty,
                  !uid.hasPrefix("local.margin.tap."),
                  seenUIDs.insert(uid).inserted else { continue }

            let name = deviceName(for: id) ?? "Microphone"
            let rate = nominalSampleRate(for: id) ?? 48000
            let transport = transportType(for: id)
            let isBT = (transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE)

            result.append(AudioInputDevice(
                deviceID: id,
                uid: uid,
                name: name,
                sampleRate: rate,
                isDefault: id == defaultID,
                isBluetooth: isBT
            ))
        }

        return result.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - Process Objects & Process Tree Resolution

    static func parentPID(of pid: pid_t) -> pid_t {
        guard pid > 1 else { return 0 }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard ret == size else { return 0 }
        return pid_t(info.pbi_ppid)
    }

    static func executablePath(for pid: pid_t) -> String {
        guard pid > 0 else { return "" }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return "" }
        let slice = buffer.prefix(min(Int(length), buffer.count)).prefix { $0 != 0 }
        return String(decoding: slice, as: UTF8.self)
    }

    static func allAudioProcesses() -> [AudioProcessSnapshot] {
        let objectIDs = getObjectIDList(systemObject, selector: kAudioHardwarePropertyProcessObjectList)
        var snapshots = [AudioProcessSnapshot]()
        snapshots.reserveCapacity(objectIDs.count)

        for obj in objectIDs {
            let pid = pid_t(getInt32(obj, selector: kAudioProcessPropertyPID) ?? 0)
            guard pid > 0 else { continue }
            let bundle = getString(obj, selector: kAudioProcessPropertyBundleID) ?? ""
            let isRun = (getUInt32(obj, selector: kAudioProcessPropertyIsRunning) ?? 0) != 0
            let isIn = (getUInt32(obj, selector: kAudioProcessPropertyIsRunningInput) ?? 0) != 0
            let isOut = (getUInt32(obj, selector: kAudioProcessPropertyIsRunningOutput) ?? 0) != 0
            let ppid = parentPID(of: pid)
            let path = executablePath(for: pid)

            snapshots.append(AudioProcessSnapshot(
                objectID: obj,
                pid: pid,
                parentPID: ppid,
                bundleID: bundle,
                executablePath: path,
                isRunning: isRun,
                isRunningInput: isIn,
                isRunningOutput: isOut
            ))
        }
        return snapshots
    }

    /// Walks up the BSD process parent chain (up to 8 levels) to find whether `pid` is a descendant of `ancestorPID`.
    static func isDescendant(_ pid: pid_t, of ancestorPID: pid_t) -> Bool {
        guard pid > 0, ancestorPID > 0 else { return false }
        var current = pid
        for _ in 0..<8 {
            if current == ancestorPID { return true }
            let parent = parentPID(of: current)
            if parent <= 1 || parent == current { return false }
            current = parent
        }
        return false
    }

    /// Walks up the BSD process parent chain to locate the owning regular user-facing `NSRunningApplication`, if any.
    static func owningRegularApp(for pid: pid_t, runningByPID: [pid_t: NSRunningApplication]) -> NSRunningApplication? {
        var current = pid
        for _ in 0..<8 {
            if let app = runningByPID[current], app.activationPolicy == .regular {
                return app
            }
            let parent = parentPID(of: current)
            if parent <= 1 || parent == current { break }
            current = parent
        }
        return nil
    }

    /// Matches every CoreAudio process object belonging to an app (including child helpers, WebKit GPU,
    /// Electron helpers, Teams ModuleHost, and Apple call daemons `avconferenced` / `callservicesd`).
    static func audioProcessObjects(
        matchingPID targetPID: pid_t,
        bundleID: String,
        in processes: [AudioProcessSnapshot]? = nil
    ) -> [AudioObjectID] {
        let list = processes ?? allAudioProcesses()
        var matched = [AudioObjectID]()
        var seen = Set<AudioObjectID>()

        let isAppleCallApp = (bundleID == "com.apple.FaceTime" || bundleID == "com.apple.mobilephone")
        let isSafari = (bundleID == "com.apple.Safari" || bundleID == "com.apple.SafariTechnologyPreview")

        for proc in list {
            var hit = false
            if targetPID > 0 && (proc.pid == targetPID || proc.parentPID == targetPID || isDescendant(proc.pid, of: targetPID)) {
                hit = true
            }
            if !hit && !bundleID.isEmpty {
                if proc.bundleID == bundleID || proc.bundleID.hasPrefix(bundleID + ".") {
                    hit = true
                } else if isSafari && proc.bundleID.hasPrefix("com.apple.WebKit") {
                    hit = true
                } else if isAppleCallApp && isAppleTelephonyDaemon(proc) {
                    hit = true
                }
            }
            if hit && seen.insert(proc.objectID).inserted {
                matched.append(proc.objectID)
            }
        }
        return matched
    }

    static func isAppleTelephonyDaemon(_ proc: AudioProcessSnapshot) -> Bool {
        let b = proc.bundleID
        if b == "com.apple.avconferenced"
            || b == "com.apple.TelephonyUtilities"
            || b == "com.apple.FaceTime"
            || b == "com.apple.mobilephone" {
            return true
        }
        let exe = (proc.executablePath as NSString).lastPathComponent
        return exe == "avconferenced" || exe == "callservicesd"
    }

    /// Related bundle IDs used for macOS 26 `CATapDescription.bundleIDs` so helper processes
    /// spawned *after* recording starts are automatically captured by CoreAudio.
    static func relatedBundleIDs(for bundleID: String) -> [String] {
        guard !bundleID.isEmpty else { return [] }
        var ids: [String] = [bundleID]
        switch bundleID {
        case "com.apple.Safari", "com.apple.SafariTechnologyPreview":
            ids.append("com.apple.WebKit.GPU")
        case "com.apple.FaceTime", "com.apple.mobilephone":
            ids.append(contentsOf: ["com.apple.avconferenced", "com.apple.TelephonyUtilities", "com.apple.FaceTime"])
        case "com.microsoft.teams2":
            ids.append(contentsOf: ["com.microsoft.teams2.modulehost", "com.microsoft.teams2.helper"])
        case "com.google.Chrome":
            ids.append(contentsOf: ["com.google.Chrome.helper", "com.google.Chrome.helper.renderer"])
        case "com.brave.Browser":
            ids.append(contentsOf: ["com.brave.Browser.helper", "com.brave.Browser.helper.renderer"])
        case "company.thebrowser.Browser":
            ids.append(contentsOf: ["company.thebrowser.Browser.helper"])
        case "com.microsoft.edgemac":
            ids.append(contentsOf: ["com.microsoft.edgemac.helper"])
        case "com.tinyspeck.slackmacgap":
            ids.append(contentsOf: ["com.tinyspeck.slackmacgap.helper"])
        case "com.hnc.Discord", "com.hnc.DiscordPTB", "com.hnc.DiscordCanary":
            ids.append(bundleID + ".helper")
        default:
            break
        }
        return Array(Set(ids))
    }

    /// Returns whether any *external* (non-Margin) process is currently actively outputting audio.
    static func hasExternalAudioOutput(excludingPID myPID: pid_t = getpid()) -> Bool {
        let list = allAudioProcesses()
        for proc in list where proc.isRunningOutput {
            if proc.pid == myPID || isDescendant(proc.pid, of: myPID) { continue }
            return true
        }
        return false
    }
}
