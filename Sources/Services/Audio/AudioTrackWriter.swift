@preconcurrency import AVFoundation
import Accelerate
import Darwin
import Foundation
import OSLog
import Synchronization

/// Single-shot atomic gate for `AVAudioConverterInputBlock` so streaming `.haveData` → `.noDataNow`
/// conversion never mutates a captured variable across a `@Sendable` boundary.
final class OneShotAudioGate: Sendable {
    private let supplied = Atomic(false)

    func takeOnce() -> Bool {
        !supplied.exchange(true, ordering: .relaxed)
    }
}

/// Reusable zero-allocation atomic gate for steady-state `AVAudioConverter` streaming blocks.
private final class ReusableAudioGate: Sendable {
    private let supplied = Atomic(false)

    func reset() {
        supplied.store(false, ordering: .relaxed)
    }

    func takeOnce() -> Bool {
        !supplied.exchange(true, ordering: .relaxed)
    }
}

/// Crash-recovery journal persisted inside a meeting folder while recording is active.
struct RecordingJournal: Codable, Equatable, Sendable {
    static let fileName = "SessionJournal.json"

    var state: String
    var startedAt: Date

    static func url(in directory: URL) -> URL {
        directory.appendingPathComponent(fileName)
    }

    func write(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        try data.write(to: Self.url(in: directory), options: .atomic)
    }

    static func remove(from directory: URL) {
        try? FileManager.default.removeItem(at: url(in: directory))
    }
}

/// Thread-safe, strictly bounded 60-second in-memory 16 kHz mono Float32 audio feed shared between
/// `AudioTrackWriter` (producer) and `LiveWhisper` (consumer).
///
/// Caps per-track storage to `960,000` samples (`60.0 s` = `3.84 MB` per track, `<= 7.68 MB` dual-track)
/// using an O(1) circular buffer so memory stays strictly `<= 8 MB` with zero `memmove` stalls even
/// across a 10-hour recording when live transcription is disabled or behind real time.
final class LiveAudioFeed: Sendable {
    static let sampleRate: Double = 16000
    static let maxDurationSeconds: Double = 60.0
    static let maxFrames: Int = Int(sampleRate * maxDurationSeconds) // 960,000 samples (3.84 MB/track)

    private struct Channel: Sendable {
        var baseFrame: Int64 = 0
        var droppedFrames: Int64 = 0
        var lastLoggedDroppedFrames: Int64 = 0
        var storage: [Float] = []
        var head: Int = 0
        var count: Int = 0

        mutating func ensureCapacity(for additional: Int) {
            let desired = min(LiveAudioFeed.maxFrames, count + additional)
            guard desired > storage.count else { return }
            let nextCap = min(
                LiveAudioFeed.maxFrames,
                max(16_000, max(storage.count * 2, desired))
            )
            var next = [Float](repeating: 0, count: nextCap)
            if count > 0, !storage.isEmpty {
                let firstPart = min(count, storage.count - head)
                next.withUnsafeMutableBufferPointer { dst in
                    storage.withUnsafeBufferPointer { src in
                        guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return }
                        memcpy(dstBase, srcBase.advanced(by: head), firstPart * MemoryLayout<Float>.size)
                        let rem = count - firstPart
                        if rem > 0 {
                            memcpy(dstBase.advanced(by: firstPart), srcBase, rem * MemoryLayout<Float>.size)
                        }
                    }
                }
            }
            storage = next
            head = 0
        }

        mutating func evictIfNeeded(for incomingCount: Int) -> Int64 {
            guard count + incomingCount > LiveAudioFeed.maxFrames else { return 0 }
            let overflow = (count + incomingCount) - LiveAudioFeed.maxFrames
            let dropFromExisting = min(overflow, count)
            if dropFromExisting > 0 && !storage.isEmpty {
                head = (head + dropFromExisting) % storage.count
                count -= dropFromExisting
            }
            let totalEvicted = Int64(overflow)
            baseFrame += totalEvicted
            droppedFrames += totalEvicted
            return totalEvicted
        }

        mutating func appendBuffer(_ src: UnsafePointer<Float>, incomingCount: Int) {
            guard incomingCount > 0 else { return }
            if incomingCount >= LiveAudioFeed.maxFrames {
                if storage.count < LiveAudioFeed.maxFrames {
                    storage = [Float](repeating: 0, count: LiveAudioFeed.maxFrames)
                }
                let evicted = Int64(count) + Int64(incomingCount - LiveAudioFeed.maxFrames)
                baseFrame += evicted
                droppedFrames += evicted
                let tailStart = incomingCount - LiveAudioFeed.maxFrames
                storage.withUnsafeMutableBufferPointer { dst in
                    guard let dstBase = dst.baseAddress else { return }
                    memcpy(dstBase, src.advanced(by: tailStart), LiveAudioFeed.maxFrames * MemoryLayout<Float>.size)
                }
                head = 0
                count = LiveAudioFeed.maxFrames
                return
            }

            ensureCapacity(for: incomingCount)
            _ = evictIfNeeded(for: incomingCount)

            let cap = storage.count
            let writeStart = (head + count) % cap
            let firstPart = min(incomingCount, cap - writeStart)
            storage.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                memcpy(dstBase.advanced(by: writeStart), src, firstPart * MemoryLayout<Float>.size)
                let rem = incomingCount - firstPart
                if rem > 0 {
                    memcpy(dstBase, src.advanced(by: firstPart), rem * MemoryLayout<Float>.size)
                }
            }
            count += incomingCount
        }

        mutating func appendZeros(_ frames: Int) {
            guard frames > 0 else { return }
            if frames >= LiveAudioFeed.maxFrames {
                if storage.count < LiveAudioFeed.maxFrames {
                    storage = [Float](repeating: 0, count: LiveAudioFeed.maxFrames)
                } else {
                    storage.withUnsafeMutableBufferPointer { dst in
                        guard let dstBase = dst.baseAddress else { return }
                        vDSP_vclr(dstBase, 1, vDSP_Length(LiveAudioFeed.maxFrames))
                    }
                }
                let evicted = Int64(count) + Int64(frames - LiveAudioFeed.maxFrames)
                baseFrame += evicted
                droppedFrames += evicted
                head = 0
                count = LiveAudioFeed.maxFrames
                return
            }

            ensureCapacity(for: frames)
            _ = evictIfNeeded(for: frames)

            let cap = storage.count
            let writeStart = (head + count) % cap
            let firstPart = min(frames, cap - writeStart)
            storage.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                vDSP_vclr(dstBase.advanced(by: writeStart), 1, vDSP_Length(firstPart))
                let rem = frames - firstPart
                if rem > 0 {
                    vDSP_vclr(dstBase, 1, vDSP_Length(rem))
                }
            }
            count += frames
        }
    }

    private let channels = Mutex<[String: Channel]>([:])

    func append(track: String, samples: UnsafePointer<Float>, count: Int) {
        guard count > 0 else { return }
        let rawAddress = UInt(bitPattern: samples)
        var logDropTotal: Int64?
        channels.withLock { state in
            var ch = state[track] ?? Channel()
            if let ptr = UnsafePointer<Float>(bitPattern: rawAddress) {
                ch.appendBuffer(ptr, incomingCount: count)
            }
            if ch.droppedFrames > ch.lastLoggedDroppedFrames,
               (ch.lastLoggedDroppedFrames == 0 || ch.droppedFrames - ch.lastLoggedDroppedFrames >= Int64(Self.sampleRate * 10.0)) {
                ch.lastLoggedDroppedFrames = ch.droppedFrames
                logDropTotal = ch.droppedFrames
            }
            state[track] = ch
        }
        if let logDropTotal {
            AppLog.whisper.warning("LiveAudioFeed capped at 60s on track \(track, privacy: .public); evicted \(logDropTotal, privacy: .public) oldest live frames (disk CAF unaffected)")
        }
    }

    func appendSilence(track: String, frames: Int) {
        guard frames > 0 else { return }
        var logDropTotal: Int64?
        channels.withLock { state in
            var ch = state[track] ?? Channel()
            ch.appendZeros(frames)
            if ch.droppedFrames > ch.lastLoggedDroppedFrames,
               (ch.lastLoggedDroppedFrames == 0 || ch.droppedFrames - ch.lastLoggedDroppedFrames >= Int64(Self.sampleRate * 10.0)) {
                ch.lastLoggedDroppedFrames = ch.droppedFrames
                logDropTotal = ch.droppedFrames
            }
            state[track] = ch
        }
        if let logDropTotal {
            AppLog.whisper.warning("LiveAudioFeed capped at 60s on track \(track, privacy: .public); evicted \(logDropTotal, privacy: .public) oldest live frames (disk CAF unaffected)")
        }
    }

    func totalFrames(for track: String) -> Int64 {
        channels.withLock { state in
            guard let ch = state[track] else { return 0 }
            return ch.baseFrame + Int64(ch.count)
        }
    }

    func droppedFrames(for track: String) -> Int64 {
        channels.withLock { state in
            state[track]?.droppedFrames ?? 0
        }
    }

    func bufferedFrameCount(for track: String) -> Int {
        channels.withLock { state in
            state[track]?.count ?? 0
        }
    }

    /// Reads up to `maxFrames` starting at absolute timeline frame `fromFrame`.
    /// Returns `(actualStartFrame, samples)`.
    func readSlice(track: String, fromFrame: Int64, maxFrames: Int) -> (startFrame: Int64, samples: [Float])? {
        guard maxFrames > 0 else { return nil }
        return channels.withLock { state in
            guard let ch = state[track], ch.count > 0, !ch.storage.isEmpty else { return nil }
            let clampedStart = max(fromFrame, ch.baseFrame)
            let delta = clampedStart - ch.baseFrame
            guard delta >= 0, delta < Int64(ch.count) else { return nil }
            let localOffset = Int(delta)
            let readCount = min(maxFrames, ch.count - localOffset)
            guard readCount > 0 else { return nil }

            var slice = [Float](repeating: 0, count: readCount)
            let cap = ch.storage.count
            let startIdx = (ch.head + localOffset) % cap
            let firstPart = min(readCount, cap - startIdx)
            slice.withUnsafeMutableBufferPointer { dst in
                ch.storage.withUnsafeBufferPointer { src in
                    guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return }
                    memcpy(dstBase, srcBase.advanced(by: startIdx), firstPart * MemoryLayout<Float>.size)
                    let rem = readCount - firstPart
                    if rem > 0 {
                        memcpy(dstBase.advanced(by: firstPart), srcBase, rem * MemoryLayout<Float>.size)
                    }
                }
            }
            return (clampedStart, slice)
        }
    }

    /// Discards committed audio older than `frame` so memory stays bounded.
    func trim(track: String, beforeFrame frame: Int64) {
        channels.withLock { state in
            guard var ch = state[track], ch.count > 0, !ch.storage.isEmpty else { return }
            let dropCount = frame - ch.baseFrame
            guard dropCount >= Int64(Self.sampleRate * 4.0) else { return }
            let actualDrop = Int(min(dropCount, Int64(ch.count)))
            ch.head = (ch.head + actualDrop) % ch.storage.count
            ch.count -= actualDrop
            ch.baseFrame += Int64(actualDrop)
            state[track] = ch
        }
    }
}

/// Crash-safe POSIX `.caf` track writer + zero-allocation single-pass 48 kHz / 16 kHz resampler.
final class AudioTrackWriter {
    static let diskSampleRate: Double = 48000
    static let liveSampleRate: Double = LiveAudioFeed.sampleRate
    static let cafHeaderBytes: Int = 68
    private static let dataChunkSizeOffset: off_t = 56 // "caff"(4)+ver(2)+flg(2)+"desc"(4)+sz(8)+desc(32)+"data"(4)
    static let lowDiskWarningThresholdBytes: Int64 = 1_000_000_000 // 1 GB
    static let criticalDiskStopThresholdBytes: Int64 = 200_000_000 // 200 MB
    static let periodicSyncIntervalSeconds: Double = 5.0
    private static let defaultScratchCapacity: AVAudioFrameCount = 8192

    let trackName: String
    let url: URL
    private let liveFeed: LiveAudioFeed?
    private let diskFormat: AVAudioFormat
    private let liveFormat: AVAudioFormat

    var diskSpaceProvider: @Sendable (URL) -> Int64? = { SystemMetrics.freeDiskBytes(for: $0) }
    var onLowDiskWarning: (@Sendable (String?) -> Void)?

    private var fd: Int32 = -1
    private var isFinalized = false
    private var recordingStartUptime: Double = 0
    private var lastFsyncUptime: Double = 0
    private(set) var fsyncCount: Int = 0
    private(set) var totalPCMBytes: UInt64 = 0
    private(set) var writtenDiskFrames: Int64 = 0
    private(set) var writtenLiveFrames: Int64 = 0

    // Persistent single-pass streaming converters & pre-allocated scratch buffers
    private var inputFormat: AVAudioFormat?
    private var resampleInputRate: Double = 0
    private var resampleInputBuffer: AVAudioPCMBuffer?
    private var diskOutputBuffer: AVAudioPCMBuffer?
    private var liveOutputBuffer: AVAudioPCMBuffer?

    private var toDiskConverter: AVAudioConverter?
    private var activeDiskConverterRate: Double = 0
    private var hasFedDiskConverter = false

    private var toLiveConverter: AVAudioConverter?
    private var activeLiveConverterRate: Double = 0
    private var hasFedLiveConverter = false

    private let converterGate = ReusableAudioGate()
    private(set) var steadyStateBufferAllocations: Int = 0
    private var hasProcessedFirstChunk = false

    private let zeroChunk = [Float](repeating: 0, count: 4800) // 100ms @ 48 kHz
    private(set) var nonZeroFrameCount: Int64 = 0
    private(set) var peakLevelObserved: Float = 0
    private(set) var lastChunkPeak: Float = 0

    init(trackName: String, url: URL, liveFeed: LiveAudioFeed?) {
        self.trackName = trackName
        self.url = url
        self.liveFeed = liveFeed
        self.diskFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.diskSampleRate,
            channels: 1,
            interleaved: true
        )!
        self.liveFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.liveSampleRate,
            channels: 1,
            interleaved: true
        )!
    }

    deinit {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }

    /// Opens the `.caf` file via raw POSIX `fd`, writes the 68-byte `-1` streaming CAF header,
    /// `fsync`s immediately, and pre-allocates reusable resampling scratch buffers.
    func open(recordingStartUptime: Double) throws {
        guard fd < 0 else { return }
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if let freeBytes = diskSpaceProvider(dir) {
            if freeBytes < Self.criticalDiskStopThresholdBytes {
                throw AudioCaptureError.diskFull
            } else if freeBytes < Self.lowDiskWarningThresholdBytes {
                onLowDiskWarning?("Low disk space (<1 GB remaining)")
            } else {
                onLowDiskWarning?(nil)
            }
        }

        let openedFD = url.path.withCString { cPath in
            Darwin.open(cPath, O_CREAT | O_TRUNC | O_RDWR, mode_t(0o644))
        }
        guard openedFD >= 0 else {
            let err = errno
            if err == ENOSPC {
                throw AudioCaptureError.diskFull
            }
            throw AudioCaptureError.interrupted("Could not open \(trackName) audio file (errno \(err)).")
        }

        let header = Self.buildCAFHeaderBytes(sampleRate: Self.diskSampleRate)
        do {
            try header.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                try Self.writeAll(fd: openedFD, base: base, byteCount: raw.count)
            }
        } catch {
            Darwin.close(openedFD)
            try? FileManager.default.removeItem(at: url)
            throw error
        }

        _ = Darwin.fsync(openedFD)

        self.fd = openedFD
        self.isFinalized = false
        self.recordingStartUptime = recordingStartUptime
        self.lastFsyncUptime = recordingStartUptime > 0 ? recordingStartUptime : CoreAudioHAL.monotonicUptime()
        self.fsyncCount = 1
        self.totalPCMBytes = 0
        self.writtenDiskFrames = 0
        self.writtenLiveFrames = 0
        self.nonZeroFrameCount = 0
        self.peakLevelObserved = 0
        self.lastChunkPeak = 0
        self.steadyStateBufferAllocations = 0
        self.hasProcessedFirstChunk = false
        self.hasFedDiskConverter = false
        self.hasFedLiveConverter = false

        // Pre-allocate scratch buffers for standard 48 kHz capture so even chunk #1 allocates 0 buffers
        configureInitialScratchBuffers()
    }

    /// Returns the number of valid 48 kHz mono Float32 PCM frames already persisted in `fileURL`,
    /// or `0` if the file does not exist or does not have a valid 68-byte Margin CAF header.
    static func existingFrameCount(at fileURL: URL) -> Int64 {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return 0 }
        let checkFD = fileURL.path.withCString { Darwin.open($0, O_RDONLY) }
        guard checkFD >= 0 else { return 0 }
        defer { Darwin.close(checkFD) }

        var st = Darwin.stat()
        guard Darwin.fstat(checkFD, &st) == 0 else { return 0 }
        let fileSize = Int64(st.st_size)
        guard fileSize > Int64(cafHeaderBytes) else { return 0 }

        var headerBuf = [UInt8](repeating: 0, count: cafHeaderBytes)
        let headerRead = headerBuf.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return Darwin.pread(checkFD, base, cafHeaderBytes, 0)
        }
        guard headerRead == cafHeaderBytes,
              headerBuf[0] == 0x63, headerBuf[1] == 0x61, headerBuf[2] == 0x66, headerBuf[3] == 0x66,
              headerBuf[52] == 0x64, headerBuf[53] == 0x61, headerBuf[54] == 0x74, headerBuf[55] == 0x61 else {
            return 0
        }
        let alignedPCMBytes = ((fileSize - Int64(cafHeaderBytes)) / 4) * 4
        return alignedPCMBytes / 4
    }

    /// Opens an existing finalized (or crash-repaired) `.caf` file for seamless continuation,
    /// resetting `mChunkSize = -1` while open and seeking straight to EOF. If the file does not
    /// exist yet, creates a new `.caf` and optionally pads `alignToFrames` of silence so dual tracks stay aligned.
    @discardableResult
    func openForAppend(recordingStartUptime: Double, alignToFrames targetFrames: Int64 = 0) throws -> Int64 {
        guard fd < 0 else { return writtenDiskFrames }

        let existingFrames = Self.existingFrameCount(at: url)
        guard existingFrames > 0 else {
            try open(recordingStartUptime: recordingStartUptime)
            if targetFrames > 0 {
                try padSilence(diskFrames: Int(targetFrames), includeLiveFeed: false)
            }
            return writtenDiskFrames
        }

        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if let freeBytes = diskSpaceProvider(dir) {
            if freeBytes < Self.criticalDiskStopThresholdBytes {
                throw AudioCaptureError.diskFull
            } else if freeBytes < Self.lowDiskWarningThresholdBytes {
                onLowDiskWarning?("Low disk space (<1 GB remaining)")
            } else {
                onLowDiskWarning?(nil)
            }
        }

        let openedFD = url.path.withCString { cPath in
            Darwin.open(cPath, O_RDWR)
        }
        guard openedFD >= 0 else {
            let err = errno
            if err == ENOSPC { throw AudioCaptureError.diskFull }
            throw AudioCaptureError.interrupted("Could not reopen \(trackName) audio file (errno \(err)).")
        }

        let alignedPCMBytes = UInt64(existingFrames) * 4
        let expectedEndOffset = off_t(Self.cafHeaderBytes) + off_t(alignedPCMBytes)
        _ = Darwin.ftruncate(openedFD, expectedEndOffset)

        // Mark `mChunkSize = -1` while streaming so crash recovery repairs cleanly if power is lost again
        var streamingSentinelBig = Int64(-1).bigEndian
        do {
            try withUnsafeBytes(of: &streamingSentinelBig) { raw in
                guard let base = raw.baseAddress else { return }
                try Self.pwriteAll(fd: openedFD, base: base, byteCount: raw.count, offset: Self.dataChunkSizeOffset)
            }
        } catch {
            Darwin.close(openedFD)
            throw error
        }

        let seekResult = Darwin.lseek(openedFD, expectedEndOffset, SEEK_SET)
        guard seekResult == expectedEndOffset else {
            let err = errno
            Darwin.close(openedFD)
            throw AudioCaptureError.interrupted("Could not seek \(trackName) audio file (errno \(err)).")
        }
        _ = Darwin.fsync(openedFD)

        self.fd = openedFD
        self.isFinalized = false
        self.recordingStartUptime = recordingStartUptime
        self.lastFsyncUptime = CoreAudioHAL.monotonicUptime()
        self.fsyncCount = 1
        self.totalPCMBytes = alignedPCMBytes
        self.writtenDiskFrames = existingFrames
        self.writtenLiveFrames = 0
        self.nonZeroFrameCount = existingFrames
        self.peakLevelObserved = 0
        self.lastChunkPeak = 0
        self.steadyStateBufferAllocations = 0
        self.hasProcessedFirstChunk = false
        self.hasFedDiskConverter = false
        self.hasFedLiveConverter = false
        configureInitialScratchBuffers()

        if targetFrames > existingFrames {
            try padSilence(diskFrames: Int(targetFrames - existingFrames), includeLiveFeed: false)
        }
        return writtenDiskFrames
    }

    private func configureInitialScratchBuffers() {
        self.inputFormat = diskFormat
        self.resampleInputRate = Self.diskSampleRate
        self.resampleInputBuffer = AVAudioPCMBuffer(pcmFormat: diskFormat, frameCapacity: Self.defaultScratchCapacity)
        self.diskOutputBuffer = AVAudioPCMBuffer(pcmFormat: diskFormat, frameCapacity: Self.defaultScratchCapacity * 2)
        if liveFeed != nil {
            let liveCap = AVAudioFrameCount(ceil(Double(Self.defaultScratchCapacity) * (Self.liveSampleRate / Self.diskSampleRate))) + 128
            self.liveOutputBuffer = AVAudioPCMBuffer(pcmFormat: liveFormat, frameCapacity: liveCap)
            self.toLiveConverter = AVAudioConverter(from: diskFormat, to: liveFormat)
            self.activeLiveConverterRate = Self.diskSampleRate
        }
    }

    /// Shifts `recordingStartUptime` forward by an intentional sleep suspension interval so wake resume
    /// continues cleanly without injecting artificial darkwake dead silence.
    func adjustForSuspendedDuration(_ duration: Double) {
        guard duration > 0 else { return }
        recordingStartUptime += duration
        lastFsyncUptime += duration
    }

    /// Explicitly flushes buffered kernel pages to physical storage (called on sleep and periodic ticks).
    func syncToDisk() {
        guard fd >= 0 else { return }
        if Darwin.fsync(fd) == 0 {
            fsyncCount += 1
            lastFsyncUptime = CoreAudioHAL.monotonicUptime()
        }
    }

    /// Proactive disk-space check (invoked every 5s and testable on demand).
    func checkDiskSpace() throws {
        guard fd >= 0 else { return }
        let dir = url.deletingLastPathComponent()
        guard let freeBytes = diskSpaceProvider(dir) else { return }
        if freeBytes < Self.criticalDiskStopThresholdBytes {
            AppLog.audio.error("Critical low disk space (\(freeBytes, privacy: .public)B remaining); emergency-finalizing \(self.trackName, privacy: .public)")
            emergencyFinalizeForDiskFull()
            throw AudioCaptureError.diskFull
        } else if freeBytes < Self.lowDiskWarningThresholdBytes {
            onLowDiskWarning?("Low disk space (<1 GB remaining)")
        } else {
            onLowDiskWarning?(nil)
        }
    }

    /// Appends mono Float32 samples captured at `sampleRate`, aligned against hardware capture `uptime`
    /// (`chunkEndUptime` read from `AudioRingBuffer.lastCallbackUptime`).
    /// Returns the linear RMS level of this chunk.
    @discardableResult
    func appendMono(
        _ samples: UnsafePointer<Float>,
        frameCount: Int,
        sampleRate: Double,
        uptime: Double
    ) throws -> Float {
        guard frameCount > 0 else { return 0 }
        guard sampleRate >= 4_000, sampleRate <= 384_000, sampleRate.isFinite else {
            throw AudioCaptureError.unsupportedSampleRate(trackName: trackName, sampleRate: Int(sampleRate))
        }
        guard fd >= 0 else {
            throw AudioCaptureError.interrupted("Audio track \(trackName) is not open.")
        }

        // Compute RMS & peak via SIMD Accelerate
        var rms: Float = 0
        var peak: Float = 0
        vDSP_rmsqv(samples, 1, &rms, vDSP_Length(frameCount))
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(frameCount))
        lastChunkPeak = peak
        if peak > peakLevelObserved { peakLevelObserved = peak }
        if peak > 1e-6 { nonZeroFrameCount += Int64(frameCount) }

        // If input sample rate changed mid-recording, flush any buffered FIR tail from old converters
        // in exact chronological order before switching rates!
        if activeDiskConverterRate > 0 && abs(sampleRate - activeDiskConverterRate) >= 1.0 {
            if hasFedDiskConverter {
                try flushDiskConverter()
            }
            toDiskConverter = nil
            activeDiskConverterRate = 0
            hasFedDiskConverter = false
        }
        if activeLiveConverterRate > 0 && abs(sampleRate - activeLiveConverterRate) >= 1.0 {
            if hasFedLiveConverter {
                flushLiveConverter()
            }
            toLiveConverter = nil
            activeLiveConverterRate = 0
            hasFedLiveConverter = false
        }

        let needsDiskResample = abs(sampleRate - Self.diskSampleRate) >= 1.0
        let needsLiveResample = (liveFeed != nil) && (abs(sampleRate - Self.liveSampleRate) >= 1.0)

        let preparedInput: AVAudioPCMBuffer?
        if needsDiskResample || needsLiveResample {
            preparedInput = try prepareResampleInputBuffer(samples: samples, frameCount: frameCount, sampleRate: sampleRate)
        } else {
            preparedInput = nil
        }

        let diskPtr: UnsafePointer<Float>
        let diskFrames: Int
        let convertedDiskBuf: AVAudioPCMBuffer?

        if !needsDiskResample {
            convertedDiskBuf = nil
            diskPtr = samples
            diskFrames = frameCount
        } else if let inputBuf = preparedInput {
            let converted = try convertChunkToDisk(inputBuf: inputBuf, frameCount: frameCount, sampleRate: sampleRate)
            convertedDiskBuf = converted
            if converted.frameLength > 0, let ch = converted.floatChannelData?[0] {
                diskPtr = UnsafePointer(ch)
                diskFrames = Int(converted.frameLength)
            } else {
                diskPtr = samples
                diskFrames = 0
            }
        } else {
            convertedDiskBuf = nil
            diskPtr = samples
            diskFrames = 0
        }

        // Capture-anchored timeline synchronization:
        // `uptime` is `chunkEndUptime` derived from the HAL IOProc's monotonic clock, NEVER `writerQueue`'s
        // wakeup time — so writer stalls never inject fake silence ahead of valid audio!
        if uptime > 0 && recordingStartUptime > 0 {
            let elapsed = max(0, uptime - recordingStartUptime)
            let expectedFramesBeforeChunk = Int64(elapsed * Self.diskSampleRate) - Int64(diskFrames)
            let gapFrames = expectedFramesBeforeChunk - writtenDiskFrames
            if gapFrames > Int64(Self.diskSampleRate * 0.60) {
                try padSilence(diskFrames: Int(gapFrames))
            }
        }

        if diskFrames > 0 {
            try writePCMFrames(diskPtr, frameCount: diskFrames)
        }

        // Single-pass 16 kHz LiveAudioFeed conversion directly from `samples` at `sampleRate`
        if let liveFeed {
            if !needsLiveResample {
                liveFeed.append(track: trackName, samples: samples, count: frameCount)
                writtenLiveFrames += Int64(frameCount)
            } else if let inputBuf = preparedInput {
                try convertChunkToLive(inputBuf: inputBuf, frameCount: frameCount, sampleRate: sampleRate, liveFeed: liveFeed)
            }
        }

        _ = convertedDiskBuf
        hasProcessedFirstChunk = true

        // Periodic 5.0s fsync + proactive disk space guard
        let checkClock = uptime > 0 ? uptime : CoreAudioHAL.monotonicUptime()
        if checkClock - lastFsyncUptime >= Self.periodicSyncIntervalSeconds {
            lastFsyncUptime = checkClock
            _ = Darwin.fsync(fd)
            fsyncCount += 1
            try checkDiskSpace()
        }

        return rms
    }

    // MARK: - Resampling Helpers (Zero Steady-State Allocations)

    private func prepareResampleInputBuffer(
        samples: UnsafePointer<Float>,
        frameCount: Int,
        sampleRate: Double
    ) throws -> AVAudioPCMBuffer {
        let rateChanged = abs(sampleRate - resampleInputRate) >= 1.0 || inputFormat == nil
        if rateChanged {
            guard let fmt = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                channels: 1,
                interleaved: true
            ) else {
                throw AudioCaptureError.unsupportedSampleRate(trackName: trackName, sampleRate: Int(sampleRate))
            }
            self.inputFormat = fmt
            self.resampleInputRate = sampleRate
            let cap = max(Self.defaultScratchCapacity, AVAudioFrameCount(frameCount))
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: cap) else {
                throw AudioCaptureError.interrupted("Cannot allocate resampler input buffer.")
            }
            self.resampleInputBuffer = buf
        } else if let existing = resampleInputBuffer, existing.frameCapacity < AVAudioFrameCount(frameCount), let fmt = inputFormat {
            let cap = AVAudioFrameCount(max(Int(existing.frameCapacity) * 2, frameCount))
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: cap) else {
                throw AudioCaptureError.interrupted("Cannot grow resampler input buffer.")
            }
            if hasProcessedFirstChunk {
                steadyStateBufferAllocations += 1
            }
            self.resampleInputBuffer = buf
        }

        guard let inputBuf = resampleInputBuffer, let dst = inputBuf.floatChannelData?[0] else {
            throw AudioCaptureError.interrupted("Resampler input buffer unavailable.")
        }
        memcpy(dst, samples, frameCount * MemoryLayout<Float>.size)
        inputBuf.frameLength = AVAudioFrameCount(frameCount)
        return inputBuf
    }

    private func convertChunkToDisk(
        inputBuf: AVAudioPCMBuffer,
        frameCount: Int,
        sampleRate: Double
    ) throws -> AVAudioPCMBuffer {
        guard let srcFmt = inputFormat else {
            throw AudioCaptureError.unsupportedSampleRate(trackName: trackName, sampleRate: Int(sampleRate))
        }
        if toDiskConverter == nil || abs(sampleRate - activeDiskConverterRate) >= 1.0 {
            guard let conv = AVAudioConverter(from: srcFmt, to: diskFormat) else {
                throw AudioCaptureError.unsupportedSampleRate(trackName: trackName, sampleRate: Int(sampleRate))
            }
            toDiskConverter = conv
            activeDiskConverterRate = sampleRate
            hasFedDiskConverter = false
        }

        let ratio = Self.diskSampleRate / max(1, sampleRate)
        let neededCap = AVAudioFrameCount(ceil(Double(frameCount) * ratio)) + 128
        if diskOutputBuffer == nil || diskOutputBuffer!.frameCapacity < neededCap {
            let nextCap = max(Self.defaultScratchCapacity * 2, neededCap)
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: diskFormat, frameCapacity: nextCap) else {
                throw AudioCaptureError.interrupted("Cannot allocate disk resampler output buffer.")
            }
            if hasProcessedFirstChunk {
                steadyStateBufferAllocations += 1
            }
            diskOutputBuffer = outBuf
        }

        guard let conv = toDiskConverter, let outBuf = diskOutputBuffer else {
            throw AudioCaptureError.interrupted("Disk converter unavailable.")
        }
        inputBuf.frameLength = AVAudioFrameCount(frameCount)
        outBuf.frameLength = 0

        let gate = converterGate
        gate.reset()
        var convError: NSError?
        _ = conv.convert(to: outBuf, error: &convError) { _, status in
            guard gate.takeOnce() else {
                status.pointee = .noDataNow
                return nil
            }
            status.pointee = .haveData
            return inputBuf
        }
        if let convError {
            throw AudioCaptureError.interrupted("Disk audio resampling failed: \(convError.localizedDescription)")
        }
        hasFedDiskConverter = true
        return outBuf
    }

    private func convertChunkToLive(
        inputBuf: AVAudioPCMBuffer,
        frameCount: Int,
        sampleRate: Double,
        liveFeed: LiveAudioFeed
    ) throws {
        guard let srcFmt = inputFormat else { return }
        if toLiveConverter == nil || abs(sampleRate - activeLiveConverterRate) >= 1.0 {
            guard let conv = AVAudioConverter(from: srcFmt, to: liveFormat) else {
                throw AudioCaptureError.unsupportedSampleRate(trackName: trackName, sampleRate: Int(sampleRate))
            }
            toLiveConverter = conv
            activeLiveConverterRate = sampleRate
            hasFedLiveConverter = false
        }

        let ratio = Self.liveSampleRate / max(1, sampleRate)
        let neededCap = AVAudioFrameCount(ceil(Double(frameCount) * ratio)) + 128
        if liveOutputBuffer == nil || liveOutputBuffer!.frameCapacity < neededCap {
            let nextCap = max(AVAudioFrameCount(4096), neededCap)
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: liveFormat, frameCapacity: nextCap) else { return }
            if hasProcessedFirstChunk {
                steadyStateBufferAllocations += 1
            }
            liveOutputBuffer = outBuf
        }

        guard let conv = toLiveConverter, let outBuf = liveOutputBuffer else { return }
        inputBuf.frameLength = AVAudioFrameCount(frameCount)
        outBuf.frameLength = 0

        let gate = converterGate
        gate.reset()
        var convError: NSError?
        _ = conv.convert(to: outBuf, error: &convError) { _, status in
            guard gate.takeOnce() else {
                status.pointee = .noDataNow
                return nil
            }
            status.pointee = .haveData
            return inputBuf
        }
        hasFedLiveConverter = true
        if convError == nil, outBuf.frameLength > 0, let livePtr = outBuf.floatChannelData?[0] {
            liveFeed.append(track: trackName, samples: livePtr, count: Int(outBuf.frameLength))
            writtenLiveFrames += Int64(outBuf.frameLength)
        }
    }

    private func flushDiskConverter() throws {
        guard fd >= 0, hasFedDiskConverter, let conv = toDiskConverter else { return }
        if diskOutputBuffer == nil {
            diskOutputBuffer = AVAudioPCMBuffer(pcmFormat: diskFormat, frameCapacity: 4096)
        }
        guard let outBuf = diskOutputBuffer else { return }

        for _ in 0..<8 {
            outBuf.frameLength = 0
            var convError: NSError?
            let status = conv.convert(to: outBuf, error: &convError) { _, outStatus in
                outStatus.pointee = .endOfStream
                return nil
            }
            if convError == nil, outBuf.frameLength > 0, let ch = outBuf.floatChannelData?[0] {
                try writePCMFrames(UnsafePointer(ch), frameCount: Int(outBuf.frameLength))
            }
            if status == .endOfStream || status == .error || outBuf.frameLength == 0 {
                break
            }
        }
    }

    private func flushLiveConverter() {
        guard hasFedLiveConverter, let conv = toLiveConverter, let liveFeed else { return }
        if liveOutputBuffer == nil {
            liveOutputBuffer = AVAudioPCMBuffer(pcmFormat: liveFormat, frameCapacity: 4096)
        }
        guard let outBuf = liveOutputBuffer else { return }

        for _ in 0..<8 {
            outBuf.frameLength = 0
            var convError: NSError?
            let status = conv.convert(to: outBuf, error: &convError) { _, outStatus in
                outStatus.pointee = .endOfStream
                return nil
            }
            if convError == nil, outBuf.frameLength > 0, let ch = outBuf.floatChannelData?[0] {
                liveFeed.append(track: trackName, samples: UnsafePointer(ch), count: Int(outBuf.frameLength))
                writtenLiveFrames += Int64(outBuf.frameLength)
            }
            if status == .endOfStream || status == .error || outBuf.frameLength == 0 {
                break
            }
        }
    }

    // MARK: - POSIX Disk Writes, Silence Padding & Emergency Finalize

    private func padSilence(diskFrames: Int, includeLiveFeed: Bool = true) throws {
        guard diskFrames > 0 else { return }
        var remaining = diskFrames
        let chunkLen = zeroChunk.count
        try zeroChunk.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            while remaining > 0 {
                let n = min(remaining, chunkLen)
                try writePCMFrames(base, frameCount: n)
                remaining -= n
            }
        }
        if includeLiveFeed, let liveFeed {
            let targetLive = Int64(Double(writtenDiskFrames) * (Self.liveSampleRate / Self.diskSampleRate))
            let liveGap = Int(max(0, targetLive - writtenLiveFrames))
            if liveGap > 0 {
                liveFeed.appendSilence(track: trackName, frames: liveGap)
                writtenLiveFrames += Int64(liveGap)
            }
        }
    }

    private func writePCMFrames(_ ptr: UnsafePointer<Float>, frameCount: Int) throws {
        guard frameCount > 0 else { return }
        let byteCount = frameCount * MemoryLayout<Float>.size
        let base = UnsafeRawPointer(ptr)
        var offset = 0
        while offset < byteCount {
            let n = Darwin.write(fd, base.advanced(by: offset), byteCount - offset)
            if n > 0 {
                offset += n
                totalPCMBytes += UInt64(n)
                writtenDiskFrames = Int64(totalPCMBytes / 4)
            } else if n < 0 {
                let err = errno
                if err == EINTR { continue }
                if err == ENOSPC {
                    AppLog.audio.error("POSIX write returned ENOSPC on \(self.trackName, privacy: .public); emergency-finalizing valid frames")
                    emergencyFinalizeForDiskFull()
                    throw AudioCaptureError.diskFull
                }
                throw AudioCaptureError.interrupted("Audio disk write failed on \(trackName) (errno \(err)).")
            } else {
                throw AudioCaptureError.interrupted("Audio disk write stalled on \(trackName).")
            }
        }
    }

    private func emergencyFinalizeForDiskFull() {
        guard fd >= 0 else { return }
        let alignedPCMBytes = (totalPCMBytes / 4) * 4
        totalPCMBytes = alignedPCMBytes
        writtenDiskFrames = Int64(alignedPCMBytes / 4)
        _ = Darwin.ftruncate(fd, off_t(Self.cafHeaderBytes) + off_t(alignedPCMBytes))
        var chunkSizeBig = Int64(4 + alignedPCMBytes).bigEndian
        withUnsafeBytes(of: &chunkSizeBig) { raw in
            if let base = raw.baseAddress {
                try? Self.pwriteAll(fd: fd, base: base, byteCount: raw.count, offset: Self.dataChunkSizeOffset)
            }
        }
        _ = Darwin.fsync(fd)
        fsyncCount += 1
        Darwin.close(fd)
        fd = -1
        isFinalized = true
    }

    /// Finalizes the CAF file: flushes `.endOfStream` on active resamplers, truncates any partial sample,
    /// patches the `data` chunk byte length via `pwrite` at offset `56`, `fsync`s, and closes `fd`.
    func finish(allowEmpty: Bool = false, removeIfEmpty: Bool = false) throws {
        if isFinalized {
            return
        }
        guard fd >= 0 else {
            if allowEmpty { return }
            throw AudioCaptureError.noAudioBuffersReceived
        }
        defer {
            if fd >= 0 {
                Darwin.close(fd)
                fd = -1
            }
        }

        if hasFedDiskConverter {
            try flushDiskConverter()
            toDiskConverter = nil
            activeDiskConverterRate = 0
            hasFedDiskConverter = false
        }
        if hasFedLiveConverter {
            flushLiveConverter()
            toLiveConverter = nil
            activeLiveConverterRate = 0
            hasFedLiveConverter = false
        }

        let alignedPCMBytes = (totalPCMBytes / 4) * 4
        if alignedPCMBytes != totalPCMBytes {
            _ = Darwin.ftruncate(fd, off_t(Self.cafHeaderBytes) + off_t(alignedPCMBytes))
            totalPCMBytes = alignedPCMBytes
            writtenDiskFrames = Int64(alignedPCMBytes / 4)
        }

        if totalPCMBytes == 0 {
            if removeIfEmpty {
                Darwin.close(fd)
                fd = -1
                try? FileManager.default.removeItem(at: url)
                isFinalized = true
                return
            }
            if !allowEmpty {
                throw AudioCaptureError.noAudioBuffersReceived
            }
        }

        var chunkSizeBig = Int64(4 + totalPCMBytes).bigEndian
        try withUnsafeBytes(of: &chunkSizeBig) { raw in
            guard let base = raw.baseAddress else { return }
            try Self.pwriteAll(fd: fd, base: base, byteCount: raw.count, offset: Self.dataChunkSizeOffset)
        }
        _ = Darwin.fsync(fd)
        fsyncCount += 1
        isFinalized = true
    }

    // MARK: - Crash Recovery (`SessionJournal.json` + CAF Header Repair)

    /// Scans `meetingsLibrary` (both `<meetingsLibrary>/Meetings/*/` and `<meetingsLibrary>/*/`)
    /// for leftover `SessionJournal.json` markers from an interrupted/SIGKILL'd session, repairs
    /// `Microphone.caf` and `Call.caf`, deletes `SessionJournal.json`, and returns recovered folder URLs.
    @discardableResult
    static func recoverInterruptedRecordings(in meetingsLibrary: URL) -> [URL] {
        let fm = FileManager.default
        var candidateDirs = [URL]()
        var seenPaths = Set<String>()

        func addCandidate(_ dir: URL) {
            let std = dir.standardizedFileURL
            if seenPaths.insert(std.path).inserted {
                candidateDirs.append(std)
            }
        }

        if fm.fileExists(atPath: RecordingJournal.url(in: meetingsLibrary).path) {
            addCandidate(meetingsLibrary)
        }

        let nestedMeetings = meetingsLibrary.appendingPathComponent("Meetings", isDirectory: true)
        for root in [nestedMeetings, meetingsLibrary] {
            guard let children = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for child in children {
                let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { continue }
                if fm.fileExists(atPath: RecordingJournal.url(in: child).path) {
                    addCandidate(child)
                }
            }
        }

        var recovered = [URL]()
        for folder in candidateDirs {
            if recoverUnfinalizedRecording(in: folder) {
                recovered.append(folder)
            }
        }
        return recovered
    }

    /// Repairs unfinalized `.caf` tracks inside a single meeting folder and clears `SessionJournal.json`.
    /// Returns `true` if valid recorded audio frames were recovered.
    @discardableResult
    static func recoverUnfinalizedRecording(in folder: URL) -> Bool {
        let journalURL = RecordingJournal.url(in: folder)
        if let data = try? Data(contentsOf: journalURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let journal = try? decoder.decode(RecordingJournal.self, from: data),
               journal.state != "recording" {
                RecordingJournal.remove(from: folder)
                return false
            }
        }

        let micURL = folder.appendingPathComponent("Microphone.caf")
        let callURL = folder.appendingPathComponent("Call.caf")

        let micRecoveredBytes = repairCAFTrackIfPresent(at: micURL, deleteIfZeroSamples: false)
        let callRecoveredBytes = repairCAFTrackIfPresent(at: callURL, deleteIfZeroSamples: true)
        RecordingJournal.remove(from: folder)

        let totalRecoveredBytes = micRecoveredBytes + callRecoveredBytes
        if totalRecoveredBytes > 0 {
            let seconds = Double(micRecoveredBytes > 0 ? micRecoveredBytes : callRecoveredBytes) / (4.0 * diskSampleRate)
            AppLog.audio.notice(
                "Recovered interrupted recording in '\(folder.lastPathComponent, privacy: .public)' (\(String(format: "%.2f", seconds), privacy: .public)s, \(totalRecoveredBytes, privacy: .public) PCM bytes)"
            )
            return true
        } else {
            AppLog.audio.info("Cleared empty interrupted recording journal in '\(folder.lastPathComponent, privacy: .public)'")
            return false
        }
    }

    private static func repairCAFTrackIfPresent(at fileURL: URL, deleteIfZeroSamples: Bool) -> Int64 {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return 0 }
        let fd = fileURL.path.withCString { Darwin.open($0, O_RDWR) }
        guard fd >= 0 else { return 0 }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            Darwin.close(fd)
            return 0
        }

        let fileSize = Int64(st.st_size)
        if fileSize <= Int64(cafHeaderBytes) {
            Darwin.close(fd)
            if deleteIfZeroSamples || fileSize < Int64(cafHeaderBytes) {
                try? FileManager.default.removeItem(at: fileURL)
            } else if fileSize == Int64(cafHeaderBytes) {
                let patchFD = fileURL.path.withCString { Darwin.open($0, O_RDWR) }
                if patchFD >= 0 {
                    var zeroChunkBig = Int64(4).bigEndian
                    withUnsafeBytes(of: &zeroChunkBig) { raw in
                        if let base = raw.baseAddress {
                            try? pwriteAll(fd: patchFD, base: base, byteCount: raw.count, offset: dataChunkSizeOffset)
                        }
                    }
                    _ = Darwin.fsync(patchFD)
                    Darwin.close(patchFD)
                }
            }
            return 0
        }

        // Validate CAF magic ("caff") and "data" marker at offset 52 before patching offset 56
        var headerBuf = [UInt8](repeating: 0, count: cafHeaderBytes)
        let headerRead = headerBuf.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return Darwin.pread(fd, base, cafHeaderBytes, 0)
        }
        guard headerRead == cafHeaderBytes,
              headerBuf[0] == 0x63, headerBuf[1] == 0x61, headerBuf[2] == 0x66, headerBuf[3] == 0x66,
              headerBuf[52] == 0x64, headerBuf[53] == 0x61, headerBuf[54] == 0x74, headerBuf[55] == 0x61 else {
            Darwin.close(fd)
            return 0
        }

        let rawPCMBytes = fileSize - Int64(cafHeaderBytes)
        let alignedPCMBytes = (rawPCMBytes / 4) * 4
        if alignedPCMBytes == 0 && deleteIfZeroSamples {
            Darwin.close(fd)
            try? FileManager.default.removeItem(at: fileURL)
            return 0
        }

        let targetSize = Int64(cafHeaderBytes) + alignedPCMBytes
        if targetSize != fileSize {
            _ = Darwin.ftruncate(fd, off_t(targetSize))
        }

        var chunkSizeBig = Int64(4 + alignedPCMBytes).bigEndian
        withUnsafeBytes(of: &chunkSizeBig) { raw in
            if let base = raw.baseAddress {
                try? pwriteAll(fd: fd, base: base, byteCount: raw.count, offset: dataChunkSizeOffset)
            }
        }
        _ = Darwin.fsync(fd)
        Darwin.close(fd)
        return alignedPCMBytes
    }

    // MARK: - Low-Level POSIX Helpers

    private static func buildCAFHeaderBytes(sampleRate: Double) -> [UInt8] {
        var header = [UInt8]()
        header.reserveCapacity(cafHeaderBytes)
        func appendASCII(_ s: StaticString) {
            s.withUTF8Buffer { header.append(contentsOf: $0) }
        }
        func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
            var big = value.bigEndian
            withUnsafeBytes(of: &big) { header.append(contentsOf: $0) }
        }
        appendASCII("caff")
        appendBigEndian(UInt16(1))
        appendBigEndian(UInt16(0))
        appendASCII("desc")
        appendBigEndian(UInt64(32))
        appendBigEndian(sampleRate.bitPattern)
        appendASCII("lpcm")
        appendBigEndian(UInt32(3))  // kCAFLinearPCMFormatFlagIsFloat (1) | kCAFLinearPCMFormatFlagIsLittleEndian (2)
        appendBigEndian(UInt32(4))  // 4 bytes per packet
        appendBigEndian(UInt32(1))  // 1 frame per packet
        appendBigEndian(UInt32(1))  // 1 channel (mono)
        appendBigEndian(UInt32(32)) // 32 bits per channel
        appendASCII("data")
        appendBigEndian(Int64(-1))  // offset 56: streaming sentinel, patched to exact 4 + totalPCMBytes on finish()
        appendBigEndian(UInt32(0))  // mEditCount (4 bytes -> PCM starts at byte 68)
        return header
    }

    private static func writeAll(fd: Int32, base: UnsafeRawPointer, byteCount: Int) throws {
        var written = 0
        while written < byteCount {
            let n = Darwin.write(fd, base.advanced(by: written), byteCount - written)
            if n > 0 {
                written += n
            } else if n < 0 {
                let err = errno
                if err == EINTR { continue }
                if err == ENOSPC { throw AudioCaptureError.diskFull }
                throw AudioCaptureError.interrupted("CAF header write failed (errno \(err)).")
            } else {
                throw AudioCaptureError.interrupted("CAF header write returned 0 bytes.")
            }
        }
    }

    private static func pwriteAll(fd: Int32, base: UnsafeRawPointer, byteCount: Int, offset: off_t) throws {
        var written = 0
        while written < byteCount {
            let n = Darwin.pwrite(fd, base.advanced(by: written), byteCount - written, offset + off_t(written))
            if n > 0 {
                written += n
            } else if n < 0 {
                let err = errno
                if err == EINTR { continue }
                if err == ENOSPC { throw AudioCaptureError.diskFull }
                throw AudioCaptureError.interrupted("CAF header patch failed (errno \(err)).")
            } else {
                throw AudioCaptureError.interrupted("CAF header patch returned 0 bytes.")
            }
        }
    }
}
