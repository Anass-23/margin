import CoreAudio
import Foundation
import Synchronization

/// Scalar audio stream layout pre-resolved off the real-time thread for `cAudioIOProc`.
struct IOFormatConfig: Sendable, Equatable {
    let startBufferIndex: Int
    let bufferCount: Int
    let sampleRate: Double
    let isFloat: Bool
    let bitsPerChannel: UInt32
    let isNonInterleaved: Bool

    static func isSupported(isFloat: Bool, bitsPerChannel: UInt32) -> Bool {
        (isFloat && (bitsPerChannel == 32 || bitsPerChannel == 64))
            || (!isFloat && (bitsPerChannel == 16 || bitsPerChannel == 24 || bitsPerChannel == 32))
    }
}

/// Immutable context box passed unretained (`Unmanaged.passUnretained`) to `AudioDeviceCreateIOProcID`.
///
/// Lifetime invariant: The owning engine (`MicrophoneEngine` / `ProcessTapEngine`) keeps a strong
/// reference to this instance until strictly after both `AudioDeviceStop` and
/// `AudioDeviceDestroyIOProcID` have completed.
final class IOProcContext: Sendable {
    let ringBuffer: AudioRingBuffer
    let format: IOFormatConfig

    init(ringBuffer: AudioRingBuffer, format: IOFormatConfig) {
        self.ringBuffer = ringBuffer
        self.format = format
    }
}

/// Top-level C `AudioDeviceIOProc` callback executing on the Mach real-time HAL IO thread.
/// Performs zero heap allocations, zero locks, zero Objective-C messaging, and zero kernel syscalls.
func cAudioIOProc(
    _ inDevice: AudioObjectID,
    _ inNow: UnsafePointer<AudioTimeStamp>,
    _ inInputData: UnsafePointer<AudioBufferList>,
    _ inInputTime: UnsafePointer<AudioTimeStamp>,
    _ outOutputData: UnsafeMutablePointer<AudioBufferList>,
    _ inOutputTime: UnsafePointer<AudioTimeStamp>,
    _ inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let inClientData else { return noErr }
    let context = Unmanaged<IOProcContext>.fromOpaque(inClientData).takeUnretainedValue()
    let fmt = context.format
    _ = context.ringBuffer.writeFromAudioBufferList(
        inInputData,
        startBufferIndex: fmt.startBufferIndex,
        bufferCount: fmt.bufferCount,
        isFloat: fmt.isFloat,
        bitsPerChannel: fmt.bitsPerChannel,
        isNonInterleaved: fmt.isNonInterleaved,
        uptime: CoreAudioHAL.monotonicUptime()
    )
    return noErr
}

/// Wait-free Single-Producer Single-Consumer (SPSC) Float32 mono ring buffer designed for
/// real-time CoreAudio HAL IOProc threads on Apple Silicon (128-byte cache lines).
///
/// Safety (@unchecked Sendable): Raw `UnsafeMutablePointer<Float>` slots are partitioned between a single
/// producer (`writeIndex` release) and a single consumer (`readIndex` release) via acquire/release atomics.
final class AudioRingBuffer: @unchecked Sendable {
    let capacity: Int
    private let mask: Int
    private let storage: UnsafeMutablePointer<Float>

    private let _headerPad: (
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
    ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

    // Producer-owned cache line (mutated exclusively on the HAL IOProc / single producer)
    private let writeIndex = Atomic<Int>(0)
    private let lastObservedReadIndex = Atomic<Int>(0)
    private let droppedFramesCount = Atomic<Int>(0)
    private let callbackCount = Atomic<Int>(0)
    private let lastCallbackUptimeBits = Atomic<UInt64>(0)
    private let firstCallbackUptimeBits = Atomic<UInt64>(0)

    // 128-byte Apple Silicon M-series cache-line padding isolating producer atomics from consumer `readIndex`
    private let _cacheLinePad: (
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
    ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

    // Consumer-owned cache line (mutated exclusively on `writerQueue` / single consumer)
    private let readIndex = Atomic<Int>(0)

    private let _tailPad: (
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
    ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

    /// `capacityPowerOfTwo` defaults to 262,144 floats (~5.46 seconds at 48 kHz, 1 MB total).
    init(capacityPowerOfTwo: Int = 1 << 18) {
        let clamped = max(64, capacityPowerOfTwo)
        let cap = 1 << (Int.bitWidth - (clamped - 1).leadingZeroBitCount)
        self.capacity = cap
        self.mask = cap - 1
        self.storage = .allocate(capacity: cap)
        self.storage.initialize(repeating: 0, count: cap)
    }

    deinit {
        storage.deinitialize(count: capacity)
        storage.deallocate()
    }

    var droppedFrames: Int {
        droppedFramesCount.load(ordering: .relaxed)
    }

    var totalCallbacks: Int {
        callbackCount.load(ordering: .relaxed)
    }

    var firstCallbackUptime: Double {
        Double(bitPattern: firstCallbackUptimeBits.load(ordering: .acquiring))
    }

    var lastCallbackUptime: Double {
        Double(bitPattern: lastCallbackUptimeBits.load(ordering: .acquiring))
    }

    var availableToRead: Int {
        let w = writeIndex.load(ordering: .acquiring)
        let r = readIndex.load(ordering: .relaxed)
        return max(0, w - r)
    }

    /// Real-time producer: mixes `inInputData` buffers starting at `startBufferIndex` (spanning
    /// `bufferCount` buffers) directly to mono Float32 samples in the ring buffer.
    /// Returns the number of mono frames written.
    @discardableResult
    func writeFromAudioBufferList(
        _ inputList: UnsafePointer<AudioBufferList>,
        startBufferIndex: Int,
        bufferCount: Int,
        isFloat: Bool,
        bitsPerChannel: UInt32,
        isNonInterleaved: Bool,
        uptime: Double
    ) -> Int {
        callbackCount.wrappingAdd(1, ordering: .relaxed)
        if uptime > 0 {
            let bits = uptime.bitPattern
            if firstCallbackUptimeBits.load(ordering: .relaxed) == 0 {
                firstCallbackUptimeBits.store(bits, ordering: .releasing)
            }
            lastCallbackUptimeBits.store(bits, ordering: .releasing)
        }

        guard IOFormatConfig.isSupported(isFloat: isFloat, bitsPerChannel: bitsPerChannel) else {
            return 0
        }

        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputList))
        guard startBufferIndex >= 0, bufferCount > 0, startBufferIndex + bufferCount <= abl.count else {
            return 0
        }

        let firstBuf = abl[startBufferIndex]
        guard let firstData = firstBuf.mData, firstBuf.mDataByteSize > 0 else { return 0 }

        let bytesPerSample = Int(bitsPerChannel) / 8
        guard bytesPerSample > 0 else { return 0 }

        let activeBufCount = isNonInterleaved ? bufferCount : 1
        var frameCount: Int
        if isNonInterleaved {
            frameCount = Int(firstBuf.mDataByteSize) / bytesPerSample
            for b in 1..<activeBufCount {
                let buf = abl[startBufferIndex + b]
                guard buf.mData != nil else { return 0 }
                frameCount = min(frameCount, Int(buf.mDataByteSize) / bytesPerSample)
            }
        } else {
            let channels = max(1, Int(firstBuf.mNumberChannels))
            frameCount = Int(firstBuf.mDataByteSize) / (bytesPerSample * channels)
        }
        guard frameCount > 0 else { return 0 }

        let w = writeIndex.load(ordering: .relaxed)
        var r = lastObservedReadIndex.load(ordering: .relaxed)
        var freeSpace = capacity - (w - r)
        if freeSpace < frameCount {
            r = readIndex.load(ordering: .acquiring)
            lastObservedReadIndex.store(r, ordering: .relaxed)
            freeSpace = capacity - (w - r)
        }
        guard freeSpace > 0 else {
            droppedFramesCount.wrappingAdd(frameCount, ordering: .relaxed)
            return 0
        }

        let framesToWrite = min(frameCount, freeSpace)
        if framesToWrite < frameCount {
            droppedFramesCount.wrappingAdd(frameCount - framesToWrite, ordering: .relaxed)
        }

        if isFloat && bitsPerChannel == 32 {
            if isNonInterleaved {
                if activeBufCount == 1 {
                    let src = firstData.assumingMemoryBound(to: Float.self)
                    writeContiguousFloats(src, count: framesToWrite, writePos: w)
                } else {
                    let inv = 1.0 / Float(activeBufCount)
                    var pos = w
                    for frame in 0..<framesToWrite {
                        var sum: Float = 0
                        let byteOffset = frame &* 4
                        for b in 0..<activeBufCount {
                            if let ptr = abl[startBufferIndex + b].mData {
                                let raw = UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: byteOffset, as: UInt32.self)
                                sum += Float(bitPattern: UInt32(littleEndian: raw))
                            }
                        }
                        storage[pos & mask] = sum * inv
                        pos &+= 1
                    }
                }
            } else {
                let channels = max(1, Int(firstBuf.mNumberChannels))
                if channels == 1 {
                    let src = firstData.assumingMemoryBound(to: Float.self)
                    writeContiguousFloats(src, count: framesToWrite, writePos: w)
                } else if channels == 2 {
                    let rawPtr = UnsafeRawPointer(firstData)
                    var pos = w
                    var byteOffset = 0
                    for _ in 0..<framesToWrite {
                        let lBits = UInt32(littleEndian: rawPtr.loadUnaligned(fromByteOffset: byteOffset, as: UInt32.self))
                        let rBits = UInt32(littleEndian: rawPtr.loadUnaligned(fromByteOffset: byteOffset &+ 4, as: UInt32.self))
                        storage[pos & mask] = 0.5 * (Float(bitPattern: lBits) + Float(bitPattern: rBits))
                        pos &+= 1
                        byteOffset &+= 8
                    }
                } else {
                    let rawPtr = UnsafeRawPointer(firstData)
                    let inv = 1.0 / Float(channels)
                    let frameStride = channels &* 4
                    var pos = w
                    var baseByte = 0
                    for _ in 0..<framesToWrite {
                        var sum: Float = 0
                        for c in 0..<channels {
                            let bits = UInt32(littleEndian: rawPtr.loadUnaligned(fromByteOffset: baseByte &+ (c &* 4), as: UInt32.self))
                            sum += Float(bitPattern: bits)
                        }
                        storage[pos & mask] = sum * inv
                        pos &+= 1
                        baseByte &+= frameStride
                    }
                }
            }
        } else if isFloat && bitsPerChannel == 64 {
            if isNonInterleaved {
                let inv = 1.0 / Double(activeBufCount)
                var pos = w
                for frame in 0..<framesToWrite {
                    var sum: Double = 0
                    let byteOffset = frame &* 8
                    for b in 0..<activeBufCount {
                        if let ptr = abl[startBufferIndex + b].mData {
                            let bits = UInt64(littleEndian: UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: byteOffset, as: UInt64.self))
                            sum += Double(bitPattern: bits)
                        }
                    }
                    storage[pos & mask] = Float(sum * inv)
                    pos &+= 1
                }
            } else {
                let channels = max(1, Int(firstBuf.mNumberChannels))
                let rawPtr = UnsafeRawPointer(firstData)
                let inv = 1.0 / Double(channels)
                let frameStride = channels &* 8
                var pos = w
                var baseByte = 0
                for _ in 0..<framesToWrite {
                    var sum: Double = 0
                    for c in 0..<channels {
                        let bits = UInt64(littleEndian: rawPtr.loadUnaligned(fromByteOffset: baseByte &+ (c &* 8), as: UInt64.self))
                        sum += Double(bitPattern: bits)
                    }
                    storage[pos & mask] = Float(sum * inv)
                    pos &+= 1
                    baseByte &+= frameStride
                }
            }
        } else if !isFloat && bitsPerChannel == 16 {
            if isNonInterleaved {
                let scale: Float = 1.0 / (32_768.0 * Float(activeBufCount))
                var pos = w
                for frame in 0..<framesToWrite {
                    var sum: Float = 0
                    let byteOffset = frame &* 2
                    for b in 0..<activeBufCount {
                        if let ptr = abl[startBufferIndex + b].mData {
                            let s = Int16(littleEndian: UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: byteOffset, as: Int16.self))
                            sum += Float(s)
                        }
                    }
                    storage[pos & mask] = sum * scale
                    pos &+= 1
                }
            } else {
                let channels = max(1, Int(firstBuf.mNumberChannels))
                let rawPtr = UnsafeRawPointer(firstData)
                let scale: Float = 1.0 / (32_768.0 * Float(channels))
                let frameStride = channels &* 2
                var pos = w
                var baseByte = 0
                for _ in 0..<framesToWrite {
                    var sum: Float = 0
                    for c in 0..<channels {
                        let s = Int16(littleEndian: rawPtr.loadUnaligned(fromByteOffset: baseByte &+ (c &* 2), as: Int16.self))
                        sum += Float(s)
                    }
                    storage[pos & mask] = sum * scale
                    pos &+= 1
                    baseByte &+= frameStride
                }
            }
        } else if !isFloat && bitsPerChannel == 24 {
            if isNonInterleaved {
                let scale: Float = 1.0 / (8_388_608.0 * Float(activeBufCount))
                var pos = w
                for frame in 0..<framesToWrite {
                    var sum: Float = 0
                    let byteOffset = frame &* 3
                    for b in 0..<activeBufCount {
                        if let ptr = abl[startBufferIndex + b].mData {
                            let bytes = ptr.assumingMemoryBound(to: UInt8.self)
                            let b0 = bytes[byteOffset]
                            let b1 = bytes[byteOffset &+ 1]
                            let b2 = bytes[byteOffset &+ 2]
                            let signed = Int32(b0) | (Int32(b1) << 8) | (Int32(Int8(bitPattern: b2)) << 16)
                            sum += Float(signed)
                        }
                    }
                    storage[pos & mask] = sum * scale
                    pos &+= 1
                }
            } else {
                let channels = max(1, Int(firstBuf.mNumberChannels))
                let bytes = firstData.assumingMemoryBound(to: UInt8.self)
                let scale: Float = 1.0 / (8_388_608.0 * Float(channels))
                let frameStride = channels &* 3
                var pos = w
                var baseByte = 0
                for _ in 0..<framesToWrite {
                    var sum: Float = 0
                    for c in 0..<channels {
                        let off = baseByte &+ (c &* 3)
                        let b0 = bytes[off]
                        let b1 = bytes[off &+ 1]
                        let b2 = bytes[off &+ 2]
                        let signed = Int32(b0) | (Int32(b1) << 8) | (Int32(Int8(bitPattern: b2)) << 16)
                        sum += Float(signed)
                    }
                    storage[pos & mask] = sum * scale
                    pos &+= 1
                    baseByte &+= frameStride
                }
            }
        } else if !isFloat && bitsPerChannel == 32 {
            if isNonInterleaved {
                let scale: Double = 1.0 / (2_147_483_648.0 * Double(activeBufCount))
                var pos = w
                for frame in 0..<framesToWrite {
                    var sum: Double = 0
                    let byteOffset = frame &* 4
                    for b in 0..<activeBufCount {
                        if let ptr = abl[startBufferIndex + b].mData {
                            let s = Int32(littleEndian: UnsafeRawPointer(ptr).loadUnaligned(fromByteOffset: byteOffset, as: Int32.self))
                            sum += Double(s)
                        }
                    }
                    storage[pos & mask] = Float(sum * scale)
                    pos &+= 1
                }
            } else {
                let channels = max(1, Int(firstBuf.mNumberChannels))
                let rawPtr = UnsafeRawPointer(firstData)
                let scale: Double = 1.0 / (2_147_483_648.0 * Double(channels))
                let frameStride = channels &* 4
                var pos = w
                var baseByte = 0
                for _ in 0..<framesToWrite {
                    var sum: Double = 0
                    for c in 0..<channels {
                        let s = Int32(littleEndian: rawPtr.loadUnaligned(fromByteOffset: baseByte &+ (c &* 4), as: Int32.self))
                        sum += Double(s)
                    }
                    storage[pos & mask] = Float(sum * scale)
                    pos &+= 1
                    baseByte &+= frameStride
                }
            }
        } else {
            return 0
        }

        writeIndex.store(w &+ framesToWrite, ordering: .releasing)
        return framesToWrite
    }

    /// Direct Float32 mono write helper (used in unit tests & synthetic pipelines).
    @discardableResult
    func writeMonoFloats(_ src: UnsafePointer<Float>, count: Int, uptime: Double = 0) -> Int {
        guard count > 0 else { return 0 }
        callbackCount.wrappingAdd(1, ordering: .relaxed)
        if uptime > 0 {
            let bits = uptime.bitPattern
            if firstCallbackUptimeBits.load(ordering: .relaxed) == 0 {
                firstCallbackUptimeBits.store(bits, ordering: .releasing)
            }
            lastCallbackUptimeBits.store(bits, ordering: .releasing)
        }
        let w = writeIndex.load(ordering: .relaxed)
        var r = lastObservedReadIndex.load(ordering: .relaxed)
        var freeSpace = capacity - (w - r)
        if freeSpace < count {
            r = readIndex.load(ordering: .acquiring)
            lastObservedReadIndex.store(r, ordering: .relaxed)
            freeSpace = capacity - (w - r)
        }
        guard freeSpace > 0 else {
            droppedFramesCount.wrappingAdd(count, ordering: .relaxed)
            return 0
        }
        let toWrite = min(count, freeSpace)
        if toWrite < count {
            droppedFramesCount.wrappingAdd(count - toWrite, ordering: .relaxed)
        }
        writeContiguousFloats(src, count: toWrite, writePos: w)
        writeIndex.store(w &+ toWrite, ordering: .releasing)
        return toWrite
    }

    @inline(__always)
    private func writeContiguousFloats(_ src: UnsafePointer<Float>, count: Int, writePos: Int) {
        let start = writePos & mask
        let firstPart = min(count, capacity - start)
        memcpy(storage.advanced(by: start), src, firstPart * MemoryLayout<Float>.size)
        let remaining = count - firstPart
        if remaining > 0 {
            memcpy(storage, src.advanced(by: firstPart), remaining * MemoryLayout<Float>.size)
        }
    }

    /// Consumer side: reads up to `maxCount` mono Float32 samples into `destination`.
    func read(into destination: UnsafeMutablePointer<Float>, maxCount: Int) -> Int {
        guard maxCount > 0 else { return 0 }
        let r = readIndex.load(ordering: .relaxed)
        let w = writeIndex.load(ordering: .acquiring)
        let available = w - r
        guard available > 0 else { return 0 }

        let toRead = min(available, maxCount)
        let start = r & mask
        let firstPart = min(toRead, capacity - start)
        memcpy(destination, storage.advanced(by: start), firstPart * MemoryLayout<Float>.size)
        let remaining = toRead - firstPart
        if remaining > 0 {
            memcpy(destination.advanced(by: firstPart), storage, remaining * MemoryLayout<Float>.size)
        }
        readIndex.store(r &+ toRead, ordering: .releasing)
        return toRead
    }
}
