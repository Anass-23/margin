import Foundation
import Darwin
import IOKit
import Metal

enum AppleGPU {
    // MTLDevice is thread-safe per Apple Metal docs (conforms to Sendable in macOS 26 SDK, not macOS 15 SDK).
    #if compiler(>=6.2)
    static let device = MTLCreateSystemDefaultDevice()
    #else
    nonisolated(unsafe) static let device = MTLCreateSystemDefaultDevice()
    #endif
    static let name = device?.name ?? "Apple GPU"
    static let recommendedMaxMemory: UInt64 = device?.recommendedMaxWorkingSetSize ?? 0

    struct Metrics: Sendable {
        let deviceUtilization: Double?
        let rendererUtilization: Double?
        let tilerUtilization: Double?
        let inUseMemory: UInt64?
        let allocMemory: UInt64?
        let appMetalMemory: UInt64
    }

    static func sample() -> Metrics {
        let appMetal = UInt64(device?.currentAllocatedSize ?? 0)
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return Metrics(deviceUtilization: nil, rendererUtilization: nil, tilerUtilization: nil, inUseMemory: nil, allocMemory: nil, appMetalMemory: appMetal)
        }
        defer { IOObjectRelease(iterator) }
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }
            let property = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)
            guard let counters = property?.takeRetainedValue() as? [String: Any] else { continue }
            func pct(_ key: String) -> Double? {
                guard let n = counters[key] as? NSNumber else { return nil }
                let v = n.doubleValue
                return (0...100).contains(v) ? v : nil
            }
            func mem(_ key: String) -> UInt64? {
                guard let n = counters[key] as? NSNumber, n.int64Value >= 0 else { return nil }
                return n.uint64Value
            }
            let dev = pct("Device Utilization %")
            let ren = pct("Renderer Utilization %")
            let til = pct("Tiler Utilization %")
            let inUse = mem("In use system memory")
            let alloc = mem("Alloc system memory")
            if dev != nil || ren != nil || inUse != nil {
                return Metrics(deviceUtilization: dev, rendererUtilization: ren, tilerUtilization: til, inUseMemory: inUse, allocMemory: alloc, appMetalMemory: appMetal)
            }
        }
        return Metrics(deviceUtilization: nil, rendererUtilization: nil, tilerUtilization: nil, inUseMemory: nil, allocMemory: nil, appMetalMemory: appMetal)
    }
}

enum SystemMetrics {
    static let coreCount = ProcessInfo.processInfo.activeProcessorCount
    static let totalMemory = ProcessInfo.processInfo.physicalMemory

    struct CPUTicks: Sendable {
        let user: UInt64
        let system: UInt64
        let idle: UInt64
        let nice: UInt64
        var total: UInt64 { user + system + idle + nice }
        var active: UInt64 { user + system + nice }
    }

    static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return CPUTicks(
            user: UInt64(info.cpu_ticks.0),
            system: UInt64(info.cpu_ticks.1),
            idle: UInt64(info.cpu_ticks.2),
            nice: UInt64(info.cpu_ticks.3)
        )
    }

    static func systemMemoryUsed() -> UInt64? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let pageSize = UInt64(getpagesize())
        let appPages = UInt64(max(0, Int64(vm.internal_page_count) - Int64(vm.purgeable_count)))
        let wired = UInt64(vm.wire_count)
        let compressed = UInt64(vm.compressor_page_count)
        return (appPages + wired + compressed) * pageSize
    }

    static func appResidentMemory() -> UInt64? {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let code = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return code == KERN_SUCCESS ? info.resident_size : nil
    }

    static func freeDiskBytes(for url: URL = URL.applicationSupportDirectory) -> Int64? {
        var fresh = url
        while fresh.path != "/" && !FileManager.default.fileExists(atPath: fresh.path) {
            fresh = fresh.deletingLastPathComponent()
        }
        fresh.removeAllCachedResourceValues()
        if let values = try? fresh.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]) {
            if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
                return important
            }
            if let standard = values.volumeAvailableCapacity, standard > 0 {
                return Int64(standard)
            }
        }
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: fresh.path),
           let freeNumber = attrs[.systemFreeSize] as? NSNumber {
            return freeNumber.int64Value
        }
        return nil
    }
}
