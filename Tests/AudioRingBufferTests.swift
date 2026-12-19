import CoreAudio
import Foundation
import Synchronization

enum AudioRingBufferTests {
    private static func withAudioBufferList<R>(
        buffers: [(channels: UInt32, rawBytes: [UInt8])],
        _ body: (UnsafePointer<AudioBufferList>) -> R
    ) -> R {
        let abl = AudioBufferList.allocate(maximumBuffers: max(1, buffers.count))
        var allocatedData: [UnsafeMutableRawPointer] = []
        allocatedData.reserveCapacity(buffers.count)
        defer {
            for ptr in allocatedData {
                ptr.deallocate()
            }
            free(abl.unsafeMutablePointer)
        }

        abl.count = buffers.count
        for (idx, item) in buffers.enumerated() {
            let byteCount = item.rawBytes.count
            if byteCount > 0 {
                let mem = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
                item.rawBytes.withUnsafeBytes { src in
                    if let base = src.baseAddress {
                        memcpy(mem, base, byteCount)
                    }
                }
                allocatedData.append(mem)
                abl[idx] = AudioBuffer(
                    mNumberChannels: item.channels,
                    mDataByteSize: UInt32(byteCount),
                    mData: mem
                )
            } else {
                abl[idx] = AudioBuffer(mNumberChannels: item.channels, mDataByteSize: 0, mData: nil)
            }
        }
        return body(abl.unsafePointer)
    }

    private static func bytes<T>(from values: [T]) -> [UInt8] {
        values.withUnsafeBytes { Array($0) }
    }

    private static func packInt24LE(_ samples: [Int32]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(samples.count * 3)
        for s in samples {
            let u = UInt32(bitPattern: s)
            out.append(UInt8(truncatingIfNeeded: u))
            out.append(UInt8(truncatingIfNeeded: u >> 8))
            out.append(UInt8(truncatingIfNeeded: u >> 16))
        }
        return out
    }

    static func run() async -> SuiteSummary {
        await runSuite("AudioRingBufferTests") { suite in
            suite.test("Wrap-around across multiple ring revolutions preserves exact sample order") {
                let ring = AudioRingBuffer(capacityPowerOfTwo: 64)
                expectEqual(ring.capacity, 64)

                var readBuf = [Float](repeating: 0, count: 64)
                for turn in 0..<6 {
                    let chunk = (0..<45).map { Float(turn * 100 + $0) }
                    let written = chunk.withUnsafeBufferPointer { buf in
                        ring.writeMonoFloats(buf.baseAddress!, count: buf.count, uptime: Double(turn + 1))
                    }
                    expectEqual(written, 45)
                    expectEqual(ring.availableToRead, 45)

                    let readCount = readBuf.withUnsafeMutableBufferPointer { dst in
                        ring.read(into: dst.baseAddress!, maxCount: 64)
                    }
                    expectEqual(readCount, 45)
                    expectEqual(Array(readBuf.prefix(45)), chunk)
                    expectEqual(ring.availableToRead, 0)
                }
                expectEqual(ring.droppedFrames, 0)
                expectClose(ring.firstCallbackUptime, 1.0, accuracy: 1e-9)
                expectClose(ring.lastCallbackUptime, 6.0, accuracy: 1e-9)
            }

            suite.test("Overflow & partial-overflow droppedFrames accounting on writeMonoFloats and writeFromAudioBufferList") {
                let ring = AudioRingBuffer(capacityPowerOfTwo: 64)
                let initial = (0..<50).map { Float($0 + 1) }
                let w1 = initial.withUnsafeBufferPointer { ring.writeMonoFloats($0.baseAddress!, count: $0.count, uptime: 10.0) }
                expectEqual(w1, 50)
                expectEqual(ring.droppedFrames, 0)

                // Partial overflow on writeMonoFloats: 14 slots free, writing 20 -> 14 written, 6 dropped
                let second = (0..<20).map { Float(100 + $0) }
                let w2 = second.withUnsafeBufferPointer { ring.writeMonoFloats($0.baseAddress!, count: $0.count, uptime: 10.5) }
                expectEqual(w2, 14)
                expectEqual(ring.droppedFrames, 6)
                expectEqual(ring.availableToRead, 64)

                // Full overflow on writeMonoFloats: 0 slots free, writing 10 -> 0 written, +10 dropped (total 16)
                let third = [Float](repeating: 9.0, count: 10)
                let w3 = third.withUnsafeBufferPointer { ring.writeMonoFloats($0.baseAddress!, count: $0.count, uptime: 11.0) }
                expectEqual(w3, 0)
                expectEqual(ring.droppedFrames, 16)

                // Drain 10 frames so 10 slots become free, then write 18 frames via AudioBufferList -> 10 written, +8 dropped (total 24)
                var sink = [Float](repeating: 0, count: 10)
                let r1 = sink.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: 10) }
                expectEqual(r1, 10)
                expectEqual(sink, Array(initial.prefix(10)))

                let ablSamples = (0..<18).map { Float(200 + $0) }
                let w4 = withAudioBufferList(buffers: [(channels: 1, rawBytes: bytes(from: ablSamples))]) { ablPtr in
                    ring.writeFromAudioBufferList(
                        ablPtr,
                        startBufferIndex: 0,
                        bufferCount: 1,
                        isFloat: true,
                        bitsPerChannel: 32,
                        isNonInterleaved: false,
                        uptime: 12.0
                    )
                }
                expectEqual(w4, 10)
                expectEqual(ring.droppedFrames, 24)

                // Full overflow on writeFromAudioBufferList: 0 free, writing 5 -> +5 dropped (total 29)
                let w5 = withAudioBufferList(buffers: [(channels: 1, rawBytes: bytes(from: [Float](repeating: 1, count: 5)))]) { ablPtr in
                    ring.writeFromAudioBufferList(
                        ablPtr,
                        startBufferIndex: 0,
                        bufferCount: 1,
                        isFloat: true,
                        bitsPerChannel: 32,
                        isNonInterleaved: false,
                        uptime: 12.5
                    )
                }
                expectEqual(w5, 0)
                expectEqual(ring.droppedFrames, 29)
            }

            suite.test("Float32 1ch, 2ch, and 4ch interleaved & non-interleaved mixing (including startBufferIndex offset)") {
                let ring = AudioRingBuffer(capacityPowerOfTwo: 128)
                var out = [Float](repeating: 0, count: 8)

                // 1ch Float32
                let mono: [Float] = [0.25, -0.5, 0.75, -1.0]
                _ = withAudioBufferList(buffers: [(channels: 1, rawBytes: bytes(from: mono))]) { abl in
                    ring.writeFromAudioBufferList(abl, startBufferIndex: 0, bufferCount: 1, isFloat: true, bitsPerChannel: 32, isNonInterleaved: false, uptime: 1.0)
                }
                expectEqual(out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: 8) }, 4)
                for i in 0..<4 { expectClose(Double(out[i]), Double(mono[i]), accuracy: 1e-6) }

                // 2ch Float32 interleaved
                let stereoInterleaved: [Float] = [0.2, 0.6, -0.4, 0.8, 1.0, -1.0]
                _ = withAudioBufferList(buffers: [(channels: 2, rawBytes: bytes(from: stereoInterleaved))]) { abl in
                    ring.writeFromAudioBufferList(abl, startBufferIndex: 0, bufferCount: 1, isFloat: true, bitsPerChannel: 32, isNonInterleaved: false, uptime: 2.0)
                }
                expectEqual(out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: 8) }, 3)
                expectClose(Double(out[0]), 0.4, accuracy: 1e-6)
                expectClose(Double(out[1]), 0.2, accuracy: 1e-6)
                expectClose(Double(out[2]), 0.0, accuracy: 1e-6)

                // 4ch Float32 interleaved
                let quadInterleaved: [Float] = [0.1, 0.2, 0.3, 0.4, -0.2, -0.4, 0.6, 0.8]
                _ = withAudioBufferList(buffers: [(channels: 4, rawBytes: bytes(from: quadInterleaved))]) { abl in
                    ring.writeFromAudioBufferList(abl, startBufferIndex: 0, bufferCount: 1, isFloat: true, bitsPerChannel: 32, isNonInterleaved: false, uptime: 3.0)
                }
                expectEqual(out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: 8) }, 2)
                expectClose(Double(out[0]), 0.25, accuracy: 1e-6)
                expectClose(Double(out[1]), 0.20, accuracy: 1e-6)

                // 4ch Float32 non-interleaved starting at buffer index 1 (simulating Aggregate Device sub-device + 4ch tap)
                let ignoredSubDev: [Float] = [99.0, 99.0]
                let ch0: [Float] = [0.4, -0.8]
                let ch1: [Float] = [0.2, -0.4]
                let ch2: [Float] = [0.6, 0.4]
                let ch3: [Float] = [0.8, 0.0]
                let written = withAudioBufferList(buffers: [
                    (1, bytes(from: ignoredSubDev)),
                    (1, bytes(from: ch0)),
                    (1, bytes(from: ch1)),
                    (1, bytes(from: ch2)),
                    (1, bytes(from: ch3))
                ]) { abl in
                    ring.writeFromAudioBufferList(abl, startBufferIndex: 1, bufferCount: 4, isFloat: true, bitsPerChannel: 32, isNonInterleaved: true, uptime: 4.0)
                }
                expectEqual(written, 2)
                expectEqual(out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: 8) }, 2)
                expectClose(Double(out[0]), 0.5, accuracy: 1e-6)
                expectClose(Double(out[1]), -0.2, accuracy: 1e-6)
            }

            suite.test("Int16 2ch non-interleaved & interleaved, packed 24-bit Int24 stereo, Int32, Float64, and cAudioIOProc") {
                let ring = AudioRingBuffer(capacityPowerOfTwo: 128)
                var out = [Float](repeating: 0, count: 8)

                // Int16 2ch non-interleaved (regression test: channel 1 MUST be mixed, never ignored!)
                let i16Left: [Int16] = [0, -16384, 16384]
                let i16Right: [Int16] = [16384, 16384, 16384]
                _ = withAudioBufferList(buffers: [
                    (1, bytes(from: i16Left)),
                    (1, bytes(from: i16Right))
                ]) { abl in
                    ring.writeFromAudioBufferList(abl, startBufferIndex: 0, bufferCount: 2, isFloat: false, bitsPerChannel: 16, isNonInterleaved: true, uptime: 1.0)
                }
                expectEqual(out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: 8) }, 3)
                expectClose(Double(out[0]), 0.25, accuracy: 1e-5) // (0 + 0.5) / 2 = 0.25 (would have been 0.0 under old bug!)
                expectClose(Double(out[1]), 0.0, accuracy: 1e-5)
                expectClose(Double(out[2]), 0.5, accuracy: 1e-5)

                // Packed 24-bit Int24 stereo interleaved (sign extension + scaling by 1 / 8,388,608)
                let i24Interleaved = packInt24LE([
                    4_194_304, 4_194_304,      // +0.5, +0.5 -> +0.5
                    -8_388_608, 0,             // -1.0,  0.0 -> -0.5
                    8_388_607, -8_388_607,     // +max, -max -> 0.0
                    -4_194_304, -4_194_304     // -0.5, -0.5 -> -0.5
                ])
                _ = withAudioBufferList(buffers: [(channels: 2, rawBytes: i24Interleaved)]) { abl in
                    ring.writeFromAudioBufferList(abl, startBufferIndex: 0, bufferCount: 1, isFloat: false, bitsPerChannel: 24, isNonInterleaved: false, uptime: 2.0)
                }
                expectEqual(out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: 8) }, 4)
                expectClose(Double(out[0]), 0.5, accuracy: 1e-6)
                expectClose(Double(out[1]), -0.5, accuracy: 1e-6)
                expectClose(Double(out[2]), 0.0, accuracy: 1e-6)
                expectClose(Double(out[3]), -0.5, accuracy: 1e-6)

                // Packed 24-bit Int24 stereo non-interleaved
                let i24L = packInt24LE([0, -4_194_304])
                let i24R = packInt24LE([4_194_304, -4_194_304])
                _ = withAudioBufferList(buffers: [(1, i24L), (1, i24R)]) { abl in
                    ring.writeFromAudioBufferList(abl, startBufferIndex: 0, bufferCount: 2, isFloat: false, bitsPerChannel: 24, isNonInterleaved: true, uptime: 2.5)
                }
                expectEqual(out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: 8) }, 2)
                expectClose(Double(out[0]), 0.25, accuracy: 1e-6)
                expectClose(Double(out[1]), -0.5, accuracy: 1e-6)

                // Int32 2ch non-interleaved
                let i32L: [Int32] = [0, -1_073_741_824]
                let i32R: [Int32] = [1_073_741_824, -1_073_741_824]
                _ = withAudioBufferList(buffers: [(1, bytes(from: i32L)), (1, bytes(from: i32R))]) { abl in
                    ring.writeFromAudioBufferList(abl, startBufferIndex: 0, bufferCount: 2, isFloat: false, bitsPerChannel: 32, isNonInterleaved: true, uptime: 3.0)
                }
                expectEqual(out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: 8) }, 2)
                expectClose(Double(out[0]), 0.25, accuracy: 1e-6)
                expectClose(Double(out[1]), -0.5, accuracy: 1e-6)

                // Float64 2ch interleaved via cAudioIOProc + IOProcContext
                let f64Stereo: [Double] = [0.25, 0.75, -0.5, -0.25]
                let ctx = IOProcContext(
                    ringBuffer: ring,
                    format: IOFormatConfig(
                        startBufferIndex: 0,
                        bufferCount: 1,
                        sampleRate: 48000,
                        isFloat: true,
                        bitsPerChannel: 64,
                        isNonInterleaved: false
                    )
                )
                let clientData = Unmanaged.passUnretained(ctx).toOpaque()
                var ts = AudioTimeStamp()
                var dummyOut = AudioBufferList()
                let status = withAudioBufferList(buffers: [(2, bytes(from: f64Stereo))]) { abl in
                    cAudioIOProc(0, &ts, abl, &ts, &dummyOut, &ts, clientData)
                }
                withExtendedLifetime(ctx) {
                    expectEqual(status, noErr)
                }
                expectEqual(out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: 8) }, 2)
                expectClose(Double(out[0]), 0.5, accuracy: 1e-6)
                expectClose(Double(out[1]), -0.375, accuracy: 1e-6)
            }

            suite.test("Concurrent SPSC stress test streams 500,000 frames losslessly with zero TSan races") {
                let totalFrames = 500_000
                // Smallish ring (4,096 frames) forces >120 full wrap-around revolutions under concurrent contention!
                let ring = AudioRingBuffer(capacityPowerOfTwo: 4096)
                let producerDone = Atomic<Bool>(false)

                final class ConsumerResult: @unchecked Sendable {
                    var receivedCount = 0
                    var mismatchIndex: Int?
                }
                let result = ConsumerResult()

                let group = DispatchGroup()
                let producerQueue = DispatchQueue(label: "test.ring.producer", qos: .userInteractive)
                let consumerQueue = DispatchQueue(label: "test.ring.consumer", qos: .userInitiated)

                group.enter()
                producerQueue.async {
                    var sent = 0
                    var chunk = [Float](repeating: 0, count: 256)
                    while sent < totalFrames {
                        let batch = min(256, totalFrames - sent)
                        for i in 0..<batch {
                            chunk[i] = Float((sent + i) % 32768) * (1.0 / 32768.0)
                        }
                        var offset = 0
                        while offset < batch {
                            let n = chunk.withUnsafeBufferPointer { buf in
                                ring.writeMonoFloats(buf.baseAddress!.advanced(by: offset), count: batch - offset, uptime: CoreAudioHAL.monotonicUptime())
                            }
                            if n > 0 {
                                offset += n
                            } else {
                                Thread.sleep(forTimeInterval: 0.000_05)
                            }
                        }
                        sent += batch
                    }
                    producerDone.store(true, ordering: .releasing)
                    group.leave()
                }

                group.enter()
                consumerQueue.async {
                    var scratch = [Float](repeating: 0, count: 384)
                    var idx = 0
                    while true {
                        let done = producerDone.load(ordering: .acquiring)
                        let n = scratch.withUnsafeMutableBufferPointer { buf in
                            ring.read(into: buf.baseAddress!, maxCount: buf.count)
                        }
                        if n > 0 {
                            for i in 0..<n {
                                let expected = Float((idx + i) % 32768) * (1.0 / 32768.0)
                                if scratch[i] != expected && result.mismatchIndex == nil {
                                    result.mismatchIndex = idx + i
                                }
                            }
                            idx += n
                        } else if done && ring.availableToRead == 0 {
                            break
                        } else {
                            Thread.sleep(forTimeInterval: 0.000_05)
                        }
                    }
                    result.receivedCount = idx
                    group.leave()
                }

                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    group.notify(queue: .global(qos: .userInitiated)) {
                        cont.resume()
                    }
                }

                expectEqual(result.receivedCount, totalFrames)
                expectEqual(result.mismatchIndex, nil, "Every frame must arrive in exact FIFO order without corruption")
            }
        }
    }
}
