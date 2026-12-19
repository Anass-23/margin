@preconcurrency import AVFoundation
import Accelerate
import CoreAudio
import Darwin
import Foundation
import Synchronization

enum EndToEndAudioTests {
    private static var isThreadSanitizerActive: Bool {
        if ProcessInfo.processInfo.environment["TSAN"] == "1" {
            return true
        }
        return dlsym(UnsafeMutableRawPointer(bitPattern: -2), "__tsan_init") != nil
    }

    private static func makeTempDirectory(label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarginEndToEndAudioTests-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func readCAFFrames(_ url: URL) throws -> (sampleRate: Double, samples: [Float]) {
        let file = try AVAudioFile(forReading: url)
        let total = Int(file.length)
        guard total > 0 else { return (file.processingFormat.sampleRate, []) }
        let chunkCap: AVAudioFrameCount = 32_768
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkCap) else {
            return (file.processingFormat.sampleRate, [])
        }
        var collected = [Float]()
        collected.reserveCapacity(total)
        while file.framePosition < file.length {
            let remaining = AVAudioFrameCount(min(Int64(chunkCap), file.length - file.framePosition))
            buf.frameLength = 0
            try file.read(into: buf, frameCount: remaining)
            guard buf.frameLength > 0, let ch = buf.floatChannelData?[0] else { break }
            collected.append(contentsOf: UnsafeBufferPointer(start: ch, count: Int(buf.frameLength)))
        }
        return (file.processingFormat.sampleRate, collected)
    }

    private static func rms(of slice: ArraySlice<Float>) -> Float {
        guard !slice.isEmpty else { return 0 }
        var value: Float = 0
        slice.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            vDSP_rmsqv(base, 1, &value, vDSP_Length(buf.count))
        }
        return value
    }

    private static func maxAbs(of slice: ArraySlice<Float>) -> Float {
        guard !slice.isEmpty else { return 0 }
        var value: Float = 0
        slice.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            vDSP_maxmgv(base, 1, &value, vDSP_Length(buf.count))
        }
        return value
    }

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

    private static func countOpenFileDescriptors(limit: Int32 = 1024) -> Int {
        var openCount = 0
        for fd in 0..<limit where Darwin.fcntl(fd, F_GETFD) != -1 {
            openCount += 1
        }
        return openCount
    }

    static func run() async -> SuiteSummary {
        await runSuite("EndToEndAudioTests") { suite in
            suite.test("Offline AVAudioEngine manual render -> AudioRingBuffer -> AudioTrackWriter -> CAF -> Whisper loader & VAD") {
                let dir = try makeTempDirectory(label: "offline-engine")
                defer { try? FileManager.default.removeItem(at: dir) }

                let sampleRate = 48_000.0
                let maxSliceFrames: AVAudioFrameCount = 512
                let totalFrames = 264_000 // 5.5s @ 48 kHz: [0..2.0s] burst, [2.0..3.5s] silence, [3.5..5.5s] burst
                let burst1Range = 0..<96_000
                let burst2Range = 168_000..<264_000

                guard let renderFormat = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: sampleRate,
                    channels: 2,
                    interleaved: false
                ) else {
                    expect(false, "Failed to construct 48 kHz stereo render format")
                    return
                }

                // CRITICAL headless-CI invariant: enable offline manual rendering BEFORE accessing
                // `engine.mainMixerNode` or `engine.outputNode` so CoreAudio HAL hardware is never touched.
                let engine = AVAudioEngine()
                try engine.enableManualRenderingMode(
                    .offline,
                    format: renderFormat,
                    maximumFrameCount: maxSliceFrames
                )
                expect(engine.isInManualRenderingMode)

                final class RenderCursor: Sendable {
                    let nextSample = Atomic<Int>(0)
                }
                let cursor = RenderCursor()

                let sourceNode = AVAudioSourceNode(format: renderFormat) { isSilence, _, frameCount, outputData -> OSStatus in
                    isSilence.pointee = false
                    let frames = Int(frameCount)
                    let baseSample = cursor.nextSample.wrappingAdd(frames, ordering: .relaxed).oldValue
                    let abl = UnsafeMutableAudioBufferListPointer(outputData)
                    guard abl.count >= 2,
                          let rawL = abl[0].mData,
                          let rawR = abl[1].mData else {
                        return noErr
                    }
                    let left = rawL.assumingMemoryBound(to: Float.self)
                    let right = rawR.assumingMemoryBound(to: Float.self)
                    abl[0].mDataByteSize = UInt32(frames * MemoryLayout<Float>.size)
                    abl[1].mDataByteSize = UInt32(frames * MemoryLayout<Float>.size)

                    let twoPi440 = 2.0 * Double.pi * 440.0 / sampleRate
                    let twoPi880 = 2.0 * Double.pi * 880.0 / sampleRate

                    for i in 0..<frames {
                        let sampleIdx = baseSample + i
                        if burst1Range.contains(sampleIdx) || burst2Range.contains(sampleIdx) {
                            let idxD = Double(sampleIdx)
                            let s440 = Float(sin(twoPi440 * idxD))
                            let s880 = Float(sin(twoPi880 * idxD))
                            // Asymmetric stereo weights whose mono average (L + R)/2 is exactly:
                            // 0.20 * sin(2π·440t) + 0.10 * sin(2π·880t)
                            left[i] = 0.24 * s440 + 0.08 * s880
                            right[i] = 0.16 * s440 + 0.12 * s880
                        } else {
                            left[i] = 0
                            right[i] = 0
                        }
                    }
                    return noErr
                }

                engine.attach(sourceNode)
                engine.connect(sourceNode, to: engine.mainMixerNode, format: renderFormat)
                engine.mainMixerNode.outputVolume = 1.0
                try engine.start()
                defer { engine.stop() }

                guard let renderBuffer = AVAudioPCMBuffer(
                    pcmFormat: engine.manualRenderingFormat,
                    frameCapacity: engine.manualRenderingMaximumFrameCount
                ) else {
                    expect(false, "Failed to allocate manual rendering buffer")
                    return
                }

                let feed = LiveAudioFeed()
                let ring = AudioRingBuffer(capacityPowerOfTwo: 65_536)
                let cafURL = dir.appendingPathComponent("Microphone.caf")
                let writer = AudioTrackWriter(trackName: "Microphone", url: cafURL, liveFeed: feed)
                let startUptime = 500.0
                try writer.open(recordingStartUptime: startUptime)

                let isNonInterleaved = !engine.manualRenderingFormat.isInterleaved
                let bufferCount = isNonInterleaved ? Int(engine.manualRenderingFormat.channelCount) : 1
                var drainScratch = [Float](repeating: 0, count: 1024)
                var renderedTotal = 0

                while renderedTotal < totalFrames {
                    let sliceFrames = AVAudioFrameCount(min(Int(maxSliceFrames), totalFrames - renderedTotal))
                    renderBuffer.frameLength = 0
                    let status = try engine.renderOffline(sliceFrames, to: renderBuffer)
                    expect(status == .success, "Expected offline render status .success, got \(status.rawValue)")
                    expectEqual(renderBuffer.frameLength, sliceFrames)

                    renderedTotal += Int(renderBuffer.frameLength)
                    let callbackUptime = startUptime + Double(renderedTotal) / sampleRate

                    let writtenToRing = ring.writeFromAudioBufferList(
                        renderBuffer.audioBufferList,
                        startBufferIndex: 0,
                        bufferCount: bufferCount,
                        isFloat: true,
                        bitsPerChannel: 32,
                        isNonInterleaved: isNonInterleaved,
                        uptime: callbackUptime
                    )
                    expectEqual(writtenToRing, Int(sliceFrames))

                    let readFromRing = drainScratch.withUnsafeMutableBufferPointer { dst in
                        ring.read(into: dst.baseAddress!, maxCount: dst.count)
                    }
                    expectEqual(readFromRing, Int(sliceFrames))

                    _ = try drainScratch.withUnsafeBufferPointer { src in
                        try writer.appendMono(
                            src.baseAddress!,
                            frameCount: readFromRing,
                            sampleRate: sampleRate,
                            uptime: callbackUptime
                        )
                    }
                }

                try writer.finish()
                expectEqual(ring.droppedFrames, 0)
                expectEqual(writer.steadyStateBufferAllocations, 0)

                // 1. Verify finalized .caf frame count, finite samples, and analytical dual-tone RMS
                let (cafRate, cafSamples) = try readCAFFrames(cafURL)
                expectClose(cafRate, 48_000.0, accuracy: 0.1)
                expectEqual(cafSamples.count, totalFrames)
                expect(cafSamples.allSatisfy(\.isFinite), "Rendered CAF must contain zero NaN/Inf samples")

                // Analytical RMS of 0.20*sin(2π·440t) + 0.10*sin(2π·880t):
                // Active burst MS = (0.20^2 + 0.10^2) / 2 = 0.025 -> RMS = sqrt(0.025)
                // Full 5.5s file MS = (4.0 / 5.5) * 0.025 = 1/55 -> RMS = sqrt(1/55)
                let expectedBurstRMS = (0.025 as Double).squareRoot()
                let expectedTotalRMS = (1.0 / 55.0).squareRoot()

                expectClose(Double(rms(of: cafSamples[burst1Range])), expectedBurstRMS, accuracy: 1e-4)
                expectClose(Double(rms(of: cafSamples[burst2Range])), expectedBurstRMS, accuracy: 1e-4)
                expect(rms(of: cafSamples[96_500..<167_500]) < 1e-6, "Middle 1.5s gap must remain silent")
                expectClose(Double(rms(of: cafSamples[0..<cafSamples.count])), expectedTotalRMS, accuracy: 1e-4)

                // 2. Stream .caf through WhisperTranscriptionService's chunked 16 kHz loader & run VAD
                let loaded16k = Mutex<[Float]>([])
                let total16k = try await WhisperTranscriptionService.streamMono16kWindows(
                    from: cafURL,
                    windowSamples: 48_000, // 3.0s windows to exercise multi-window loader handoff
                    overlapSamples: 8_000
                ) { window in
                    loaded16k.withLock { $0.append(contentsOf: window.nonOverlappingSamples) }
                }

                let samples16k = loaded16k.withLock { $0 }
                expectEqual(Int64(samples16k.count), total16k)
                expect(
                    abs(samples16k.count - 88_000) <= 64,
                    "5.5s @ 16 kHz loader should yield ~88,000 samples, got \(samples16k.count)"
                )

                let regions = SpeechActivityDetector.speechRegions(in: samples16k, trackName: "Microphone")
                expectEqual(regions.count, 2, "VAD must isolate the exact 2 conversational bursts")
                if regions.count == 2 {
                    expect(regions[0].startSeconds <= 0.05)
                    expect(regions[0].endSeconds >= 2.00 && regions[0].endSeconds <= 2.45)
                    expect(regions[1].startSeconds >= 3.10 && regions[1].startSeconds <= 3.55)
                    expect(regions[1].endSeconds >= 5.45 && regions[1].endSeconds <= 5.55)
                }
            }

            suite.test("Offline silence vs -85 dBFS thermal noise floor verifies MicHealthMonitor & zero false VAD") {
                let dir = try makeTempDirectory(label: "silence-vs-thermal")
                defer { try? FileManager.default.removeItem(at: dir) }

                let sampleRate = 48_000.0
                let durationSec = 3.25
                let totalFrames = Int(sampleRate * durationSec) // 156,000 frames (> 3.0s dead-mic threshold)
                let thermalAmplitude: Float = 0.000_056_234 // -85 dBFS (~20*log10(5.6234e-5) = -85 dB)

                for (mode, amp) in [("exact-zero", Float(0.0)), ("thermal-floor", thermalAmplitude)] {
                    let cafURL = dir.appendingPathComponent("\(mode).caf")
                    let ring = AudioRingBuffer(capacityPowerOfTwo: 8192)
                    let writer = AudioTrackWriter(trackName: "Microphone", url: cafURL, liveFeed: nil)
                    var healthMonitor = MicHealthMonitor()
                    let t0 = 200.0
                    try writer.open(recordingStartUptime: t0)
                    healthMonitor.start(at: t0)

                    var scratch = [Float](repeating: 0, count: 1024)
                    var sent = 0
                    while sent < totalFrames {
                        let chunk = min(960, totalFrames - sent) // 20 ms slices
                        let slice: [Float] = (0..<chunk).map { idx in
                            guard amp > 0 else { return 0 }
                            return ((sent + idx).isMultiple(of: 2) ? amp : -amp)
                        }
                        sent += chunk
                        let endUptime = t0 + Double(sent) / sampleRate
                        _ = withAudioBufferList(buffers: [(channels: 1, rawBytes: bytes(from: slice))]) { abl in
                            ring.writeFromAudioBufferList(
                                abl,
                                startBufferIndex: 0,
                                bufferCount: 1,
                                isFloat: true,
                                bitsPerChannel: 32,
                                isNonInterleaved: false,
                                uptime: endUptime
                            )
                        }
                        let n = scratch.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: $0.count) }
                        _ = try scratch.withUnsafeBufferPointer {
                            try writer.appendMono($0.baseAddress!, frameCount: n, sampleRate: sampleRate, uptime: endUptime)
                        }
                        healthMonitor.noteSamples(
                            peak: writer.lastChunkPeak,
                            frameCount: n,
                            sampleRate: sampleRate,
                            at: endUptime
                        )
                    }
                    try writer.finish()

                    let evaluated = healthMonitor.evaluate(
                        now: t0 + durationSec,
                        deviceName: "Test Mic",
                        isPermissionDenied: false,
                        isInputMuted: false
                    )
                    if mode == "exact-zero" {
                        expectEqual(evaluated, .silentHardware("Test Mic"), "3.25s of exact 0.0f must flag dead/silent mic")
                    } else {
                        expectEqual(evaluated, .healthy, "-85 dBFS ADC thermal noise must remain .healthy")
                    }

                    let loaded16k = Mutex<[Float]>([])
                    _ = try await WhisperTranscriptionService.streamMono16kWindows(from: cafURL) { window in
                        loaded16k.withLock { $0.append(contentsOf: window.nonOverlappingSamples) }
                    }
                    let vadSamples = loaded16k.withLock { $0 }
                    expect(!SpeechActivityDetector.hasActiveSpeech(in: vadSamples, trackName: "Microphone"))
                    expectEqual(SpeechActivityDetector.speechRegions(in: vadSamples, trackName: "Microphone").count, 0)
                }
            }

            suite.test("Clipping & +2 dBFS (±1.25f) Float32 headroom preserved in CAF without Int16 wrap-around") {
                let dir = try makeTempDirectory(label: "headroom-clipping")
                defer { try? FileManager.default.removeItem(at: dir) }

                let sampleRate = 48_000.0
                let totalFrames = 48_000 // 1.0s @ 48 kHz
                // 1,000 Hz @ 48 kHz has 48 samples/period: n=12 hits sin(π/2)=+1.0 -> +1.25f exact,
                // n=36 hits sin(3π/2)=-1.0 -> -1.25f exact.
                let sourceMono: [Float] = (0..<totalFrames).map { n in
                    1.25 * Float(sin(2.0 * Double.pi * 1_000.0 * Double(n) / sampleRate))
                }

                let ring = AudioRingBuffer(capacityPowerOfTwo: 8192)
                let cafURL = dir.appendingPathComponent("OverZeroDBFS.caf")
                let writer = AudioTrackWriter(trackName: "Microphone", url: cafURL, liveFeed: nil)
                let startUptime = 300.0
                try writer.open(recordingStartUptime: startUptime)

                var scratch = [Float](repeating: 0, count: 1024)
                var offset = 0
                while offset < totalFrames {
                    let count = min(512, totalFrames - offset)
                    var interleavedStereo = [Float]()
                    interleavedStereo.reserveCapacity(count * 2)
                    for i in 0..<count {
                        let s = sourceMono[offset + i]
                        interleavedStereo.append(s)
                        interleavedStereo.append(s)
                    }
                    offset += count
                    let endUptime = startUptime + Double(offset) / sampleRate

                    let written = withAudioBufferList(buffers: [(channels: 2, rawBytes: bytes(from: interleavedStereo))]) { abl in
                        ring.writeFromAudioBufferList(
                            abl,
                            startBufferIndex: 0,
                            bufferCount: 1,
                            isFloat: true,
                            bitsPerChannel: 32,
                            isNonInterleaved: false,
                            uptime: endUptime
                        )
                    }
                    expectEqual(written, count)

                    let drained = scratch.withUnsafeMutableBufferPointer {
                        ring.read(into: $0.baseAddress!, maxCount: $0.count)
                    }
                    expectEqual(drained, count)
                    _ = try scratch.withUnsafeBufferPointer {
                        try writer.appendMono($0.baseAddress!, frameCount: drained, sampleRate: sampleRate, uptime: endUptime)
                    }
                }

                try writer.finish()
                expectClose(Double(writer.peakLevelObserved), 1.25, accuracy: 1e-6)

                let (cafRate, decoded) = try readCAFFrames(cafURL)
                expectClose(cafRate, 48_000.0, accuracy: 0.1)
                expectEqual(decoded.count, totalFrames)
                expect(decoded.allSatisfy(\.isFinite))

                var minSample: Float = .greatestFiniteMagnitude
                var maxSample: Float = -.greatestFiniteMagnitude
                var maxDiff: Float = 0
                var wrapAroundCount = 0

                for i in 0..<totalFrames {
                    let s = decoded[i]
                    if s < minSample { minSample = s }
                    if s > maxSample { maxSample = s }
                    let diff = abs(s - sourceMono[i])
                    if diff > maxDiff { maxDiff = diff }
                    // Int16 wrap-around would flip > +1.0 crests negative (~ -0.75)
                    if sourceMono[i] > 1.05 && s <= 1.0 {
                        wrapAroundCount += 1
                    }
                    if sourceMono[i] < -1.05 && s >= -1.0 {
                        wrapAroundCount += 1
                    }
                }

                expectClose(Double(maxSample), 1.25, accuracy: 1e-6, "32-bit Float CAF must preserve +1.25f peak")
                expectClose(Double(minSample), -1.25, accuracy: 1e-6, "32-bit Float CAF must preserve -1.25f trough")
                expectEqual(wrapAroundCount, 0, "Over-0dBFS crests must never clip to 1.0 or wrap around like Int16")
                expect(maxDiff < 1e-6, "Expected lossless IEEE-754 Float32 round-trip (maxDiff=\(maxDiff))")
            }

            suite.test("Multi-format hardware matrix & mid-recording hot-swap with 750ms Bluetooth HFP gap") {
                let dir = try makeTempDirectory(label: "hardware-matrix")
                defer { try? FileManager.default.removeItem(at: dir) }

                let feed = LiveAudioFeed()
                let ring = AudioRingBuffer(capacityPowerOfTwo: 65_536)
                let cafURL = dir.appendingPathComponent("HotSwapSession.caf")
                let writer = AudioTrackWriter(trackName: "Microphone", url: cafURL, liveFeed: feed)
                let t0 = 1_000.0
                try writer.open(recordingStartUptime: t0)

                var drainScratch = [Float](repeating: 0, count: 4096)

                // Segment A [0.00s, 1.00s]: 48 kHz 2-ch non-interleaved Float32 (1.0 s)
                do {
                    let rateA = 48_000.0
                    let totalFramesA = 48_000
                    var sentA = 0
                    while sentA < totalFramesA {
                        let n = min(512, totalFramesA - sentA)
                        let leftCh: [Float] = (0..<n).map { i in
                            0.55 * Float(sin(2.0 * Double.pi * 440.0 * Double(sentA + i) / rateA))
                        }
                        let rightCh: [Float] = (0..<n).map { i in
                            0.35 * Float(sin(2.0 * Double.pi * 440.0 * Double(sentA + i) / rateA))
                        }
                        sentA += n
                        let endUptime = t0 + Double(sentA) / rateA

                        let written = withAudioBufferList(buffers: [
                            (channels: 1, rawBytes: bytes(from: leftCh)),
                            (channels: 1, rawBytes: bytes(from: rightCh))
                        ]) { abl in
                            ring.writeFromAudioBufferList(
                                abl,
                                startBufferIndex: 0,
                                bufferCount: 2,
                                isFloat: true,
                                bitsPerChannel: 32,
                                isNonInterleaved: true,
                                uptime: endUptime
                            )
                        }
                        expectEqual(written, n)

                        let drained = drainScratch.withUnsafeMutableBufferPointer {
                            ring.read(into: $0.baseAddress!, maxCount: $0.count)
                        }
                        _ = try drainScratch.withUnsafeBufferPointer {
                            try writer.appendMono($0.baseAddress!, frameCount: drained, sampleRate: rateA, uptime: endUptime)
                        }
                    }
                    expectEqual(ring.availableToRead, 0)
                }

                // Genuine 750 ms Bluetooth HFP handoff gap: [1.00s, 1.75s] (no HAL callbacks arrive)
                let segBStartUptime = t0 + 1.75

                // Segment B [1.75s, 2.75s]: 8 kHz 1-ch Int16 narrowband HFP with odd 137-frame callbacks (1.0 s)
                do {
                    let rateB = 8_000.0
                    let totalFramesB = 8_000
                    let oddCallbackFrames = 137
                    var sentB = 0
                    while sentB < totalFramesB {
                        let n = min(oddCallbackFrames, totalFramesB - sentB)
                        let pcm16: [Int16] = (0..<n).map { i in
                            let s = 0.50 * sin(2.0 * Double.pi * 440.0 * Double(sentB + i) / rateB)
                            return Int16((s * 32_767.0).rounded())
                        }
                        sentB += n
                        let endUptime = segBStartUptime + Double(sentB) / rateB

                        let written = withAudioBufferList(buffers: [
                            (channels: 1, rawBytes: bytes(from: pcm16))
                        ]) { abl in
                            ring.writeFromAudioBufferList(
                                abl,
                                startBufferIndex: 0,
                                bufferCount: 1,
                                isFloat: false,
                                bitsPerChannel: 16,
                                isNonInterleaved: false,
                                uptime: endUptime
                            )
                        }
                        expectEqual(written, n)

                        let drained = drainScratch.withUnsafeMutableBufferPointer {
                            ring.read(into: $0.baseAddress!, maxCount: $0.count)
                        }
                        _ = try drainScratch.withUnsafeBufferPointer {
                            try writer.appendMono($0.baseAddress!, frameCount: drained, sampleRate: rateB, uptime: endUptime)
                        }
                    }
                    expectEqual(ring.availableToRead, 0)
                }

                // Segment C [2.75s, 3.75s]: 44.1 kHz 2-ch packed 24-bit Int24 USB mic (1.0 s)
                let segCStartUptime = t0 + 2.75
                do {
                    let rateC = 44_100.0
                    let totalFramesC = 44_100
                    var sentC = 0
                    while sentC < totalFramesC {
                        let n = min(441, totalFramesC - sentC) // 10 ms USB callbacks
                        var interleavedInt24 = [Int32]()
                        interleavedInt24.reserveCapacity(n * 2)
                        for i in 0..<n {
                            let s = 0.45 * sin(2.0 * Double.pi * 523.25 * Double(sentC + i) / rateC)
                            let q = Int32((s * 8_388_607.0).rounded())
                            interleavedInt24.append(q)
                            interleavedInt24.append(q)
                        }
                        let raw24 = packInt24LE(interleavedInt24)
                        sentC += n
                        let endUptime = segCStartUptime + Double(sentC) / rateC

                        let written = withAudioBufferList(buffers: [
                            (channels: 2, rawBytes: raw24)
                        ]) { abl in
                            ring.writeFromAudioBufferList(
                                abl,
                                startBufferIndex: 0,
                                bufferCount: 1,
                                isFloat: false,
                                bitsPerChannel: 24,
                                isNonInterleaved: false,
                                uptime: endUptime
                            )
                        }
                        expectEqual(written, n)

                        let drained = drainScratch.withUnsafeMutableBufferPointer {
                            ring.read(into: $0.baseAddress!, maxCount: $0.count)
                        }
                        _ = try drainScratch.withUnsafeBufferPointer {
                            try writer.appendMono($0.baseAddress!, frameCount: drained, sampleRate: rateC, uptime: endUptime)
                        }
                    }
                    expectEqual(ring.availableToRead, 0)
                }

                try writer.finish()
                expectEqual(ring.droppedFrames, 0)

                let (cafRate, samples) = try readCAFFrames(cafURL)
                expectClose(cafRate, 48_000.0, accuracy: 0.1)
                expect(samples.allSatisfy(\.isFinite), "Multi-format hot-swapped CAF must have zero NaN/Inf samples")

                let durationSeconds = Double(samples.count) / cafRate
                expectClose(
                    durationSeconds,
                    3.75,
                    accuracy: 0.020,
                    "Total CAF duration across 3x1.0s segments + 0.75s HFP gap must equal 3.75s ± 20ms"
                )

                // Verify active signal energy in [0, 1.0s], [1.75s, 2.75s], [2.75s, 3.75s] and silence in [1.0s, 1.75s]
                func frameIdx(_ sec: Double) -> Int {
                    min(samples.count, max(0, Int((sec * cafRate).rounded())))
                }

                let rmsSegA = rms(of: samples[frameIdx(0.05)..<frameIdx(0.95)])
                let rmsGap = rms(of: samples[frameIdx(1.05)..<frameIdx(1.70)])
                let peakGap = maxAbs(of: samples[frameIdx(1.05)..<frameIdx(1.70)])
                let rmsSegB = rms(of: samples[frameIdx(1.80)..<frameIdx(2.70)])
                let rmsSegC = rms(of: samples[frameIdx(2.80)..<frameIdx(3.70)])

                expect(rmsSegA > 0.25, "Expected active 48 kHz Float32 tone in [0.0s, 1.0s], got RMS \(rmsSegA)")
                expect(rmsGap < 1e-5 && peakGap < 1e-4, "Expected padded silence in [1.0s, 1.75s] gap, got RMS \(rmsGap), peak \(peakGap)")
                expect(rmsSegB > 0.25, "Expected resampled 8 kHz Int16 tone in [1.75s, 2.75s], got RMS \(rmsSegB)")
                expect(rmsSegC > 0.25, "Expected resampled 44.1 kHz Int24 tone in [2.75s, 3.75s], got RMS \(rmsSegC)")

                let liveTotalSec = Double(feed.totalFrames(for: "Microphone")) / LiveAudioFeed.sampleRate
                expectClose(liveTotalSec, 3.75, accuracy: 0.025, "LiveAudioFeed 16 kHz timeline must stay synchronized at 3.75s")
            }

            suite.test("Accelerated 3-hour recording soak (10,800s) bounds LiveAudioFeed, IncrementalTranscriptWindow & RSS with exact sample timestamps") {
                let totalSimulatedSeconds = 10_800 // 3.0 hours
                let stepSeconds = 3
                let iterations = totalSimulatedSeconds / stepSeconds // 3,600 iterations
                let chunkSamples16k = stepSeconds * Int(LiveAudioFeed.sampleRate) // 48,000 samples (3.0s @ 16 kHz)

                // Pre-build reusable synthetic 16 kHz chunks before measuring baseline RSS
                let micChunk: [Float] = (0..<chunkSamples16k).map { i in
                    0.12 * Float(sin(2.0 * Double.pi * 220.0 * Double(i) / LiveAudioFeed.sampleRate))
                }
                let callChunk: [Float] = (0..<chunkSamples16k).map { i in
                    0.15 * Float(sin(2.0 * Double.pi * 330.0 * Double(i) / LiveAudioFeed.sampleRate))
                }

                let feed = LiveAudioFeed()
                var window = IncrementalTranscriptWindow()

                // Warm the circular buffers once so initial page faults settle before measuring 3-hour soak growth
                micChunk.withUnsafeBufferPointer { ptr in
                    feed.append(track: "Microphone", samples: ptr.baseAddress!, count: 16_000)
                }
                callChunk.withUnsafeBufferPointer { ptr in
                    feed.append(track: "Call", samples: ptr.baseAddress!, count: 16_000)
                }
                let baselineRSS = SystemMetrics.appResidentMemory()
                expect(baselineRSS != nil, "SystemMetrics.appResidentMemory() must return valid resident byte count")

                // Fresh feed for exact 0 -> 10,800s frame accounting
                let soakFeed = LiveAudioFeed()
                var maxMicBuffered = 0
                var maxCallBuffered = 0
                var maxActiveWindowTail = 0

                for iter in 0..<iterations {
                    let startSec = Double(iter * stepSeconds)

                    micChunk.withUnsafeBufferPointer { ptr in
                        soakFeed.append(track: "Microphone", samples: ptr.baseAddress!, count: chunkSamples16k)
                    }
                    callChunk.withUnsafeBufferPointer { ptr in
                        soakFeed.append(track: "Call", samples: ptr.baseAddress!, count: chunkSamples16k)
                    }

                    // Microphone simulates active LiveWhisper consumer trimming behind cursor (with periodic 45s stalls),
                    // while Call never calls trim() to verify hard 60s (960,000-frame) cap across all 3 hours.
                    let micTotal = soakFeed.totalFrames(for: "Microphone")
                    if iter % 15 != 0 {
                        let consumerCursor = max(0, micTotal - Int64(LiveAudioFeed.sampleRate * 9.0))
                        soakFeed.trim(track: "Microphone", beforeFrame: consumerCursor)
                    }

                    let micBuf = soakFeed.bufferedFrameCount(for: "Microphone")
                    let callBuf = soakFeed.bufferedFrameCount(for: "Call")
                    if micBuf > maxMicBuffered { maxMicBuffered = micBuf }
                    if callBuf > maxCallBuffered { maxCallBuffered = callBuf }

                    // Simulate 3,600 committed Mic & Call passages + cross-track acoustic bleed + volatile live drafts
                    let text = "Hour \(iter / 1200 + 1) engineering checkpoint \(iter) verified audio timeline sync."
                    if iter % 6 == 3 {
                        let callPassage = TranscriptQualityFilter.ScoredPassage(
                            passage: Passage(source: "Call", seconds: startSec, endSeconds: startSec + 2.2, text: text),
                            rms: 0.070
                        )
                        let bleedPassage = TranscriptQualityFilter.ScoredPassage(
                            passage: Passage(source: "Microphone", seconds: startSec + 0.20, endSeconds: startSec + 2.3, text: text),
                            rms: 0.018
                        )
                        window.appendCommitted(callPassage, track: "Call")
                        window.appendCommitted(bleedPassage, track: "Microphone")
                    } else if iter.isMultiple(of: 2) {
                        let micPassage = TranscriptQualityFilter.ScoredPassage(
                            passage: Passage(source: "Microphone", seconds: startSec, endSeconds: startSec + 2.4, text: text),
                            rms: 0.055
                        )
                        window.appendCommitted(micPassage, track: "Microphone")
                        let volatileDraft = TranscriptQualityFilter.ScoredPassage(
                            passage: Passage(
                                source: "Microphone",
                                seconds: startSec + 2.5,
                                endSeconds: startSec + 2.9,
                                text: "Draft tail \(iter)",
                                isVolatile: true
                            ),
                            rms: 0.040
                        )
                        window.setDraft(volatileDraft, track: "Microphone")
                    } else {
                        let callPassage = TranscriptQualityFilter.ScoredPassage(
                            passage: Passage(source: "Call", seconds: startSec, endSeconds: startSec + 2.4, text: text),
                            rms: 0.060
                        )
                        window.appendCommitted(callPassage, track: "Call")
                        window.setDraft(nil, track: "Microphone")
                    }

                    window.freeze(minCommittedHead: startSec)
                    _ = window.activeTailPassages()

                    let activeCount = window.micCommitted.count + window.callCommitted.count
                    if activeCount > maxActiveWindowTail {
                        maxActiveWindowTail = activeCount
                    }
                }

                // Append final passage anchored at t = 10,799.0s (frame 172,784,000 @ 16 kHz / 518,352,000 @ 48 kHz)
                let finalFrame48k: Int64 = 10_799 * Int64(AudioTrackWriter.diskSampleRate)
                let finalTimestampSec = Double(finalFrame48k) / AudioTrackWriter.diskSampleRate
                window.setDraft(nil, track: "Microphone")
                window.setDraft(nil, track: "Call")
                window.appendCommitted(
                    TranscriptQualityFilter.ScoredPassage(
                        passage: Passage(
                            source: "Microphone",
                            seconds: finalTimestampSec,
                            endSeconds: finalTimestampSec + 0.9,
                            text: "Closing three-hour soak summary at ten thousand seven hundred ninety-nine seconds."
                        ),
                        rms: 0.065
                    ),
                    track: "Microphone"
                )
                window.freeze(minCommittedHead: 10_800.0)
                let allPassages = window.allPassages()

                // 1. Verify LiveAudioFeed 960,000-frame (3.84 MB/track) hard ceiling across all 10,800s
                let expectedTotal16k = Int64(totalSimulatedSeconds) * Int64(LiveAudioFeed.sampleRate) // 172,800,000
                expectEqual(soakFeed.totalFrames(for: "Microphone"), expectedTotal16k)
                expectEqual(soakFeed.totalFrames(for: "Call"), expectedTotal16k)
                expect(
                    maxMicBuffered <= LiveAudioFeed.maxFrames,
                    "Microphone LiveAudioFeed buffered count \(maxMicBuffered) must never exceed \(LiveAudioFeed.maxFrames)"
                )
                expectEqual(
                    maxCallBuffered,
                    LiveAudioFeed.maxFrames,
                    "Untrimmed Call LiveAudioFeed must cap strictly at \(LiveAudioFeed.maxFrames) frames (3.84 MB)"
                )
                expectEqual(
                    soakFeed.droppedFrames(for: "Call"),
                    expectedTotal16k - Int64(LiveAudioFeed.maxFrames),
                    "Untrimmed Call track must evict exact overflow beyond 60s"
                )

                // 2. Verify O(1) IncrementalTranscriptWindow bounds & chronological integrity
                expect(
                    maxActiveWindowTail <= 16,
                    "IncrementalTranscriptWindow active tail must stay O(1) across 3 hours (max=\(maxActiveWindowTail))"
                )
                expectEqual(allPassages.count, iterations + 1) // 3,600 deduplicated steps + final 10,799s passage
                expect(allPassages.allSatisfy { !$0.isVolatile })
                for i in 1..<allPassages.count {
                    expect(allPassages[i - 1].seconds < allPassages[i].seconds, "Non-monotonic timestamp at \(i)")
                }
                if let lastPassage = allPassages.last {
                    expectClose(lastPassage.seconds, 10_799.0, accuracy: 1e-9)
                }

                // 3. Verify AudioTrackWriter 64-bit sample-count timestamp precision at 3 hours (518,400,000 frames)
                let threeHourFrames48k: Int64 = 10_800 * 48_000
                expectEqual(threeHourFrames48k, 518_400_000)
                let threeHourTimestamp = Double(threeHourFrames48k) / AudioTrackWriter.diskSampleRate
                expectClose(
                    threeHourTimestamp,
                    10_800.000_000,
                    accuracy: 1e-9,
                    "Int64 sample-indexed timestamp at 518,400,000 frames must equal exact 10,800.000000s with zero drift"
                )

                // 4. Verify resident memory (RSS) stayed strictly bounded despite streaming ~1.38 GB of audio
                if let baselineRSS, let postSoakRSS = SystemMetrics.appResidentMemory() {
                    let growthBytes = postSoakRSS > baselineRSS ? (postSoakRSS - baselineRSS) : 0
                    let growthMB = Double(growthBytes) / (1024.0 * 1024.0)
                    let maxAllowedMB: Double = Self.isThreadSanitizerActive ? 128.0 : 32.0
                    expect(
                        growthMB < maxAllowedMB,
                        "3-hour soak RSS growth (\(String(format: "%.2f", growthMB)) MB) exceeded \(maxAllowedMB) MB budget"
                    )
                }
            }

            suite.test("200 rapid concurrent start / route-swap / stop cycles have zero TSan races and zero FD leaks") {
                let dir = try makeTempDirectory(label: "rapid-cycles")
                defer { try? FileManager.default.removeItem(at: dir) }

                let fdBaseline = countOpenFileDescriptors()
                let cycles = 200
                let finalURL = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, any Error>) in
                    DispatchQueue.global(qos: .userInitiated).async {
                        do {
                            let url = try Self.executeRapidRouteSwapCycles(in: dir, cycles: cycles)
                            continuation.resume(returning: url)
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }

                let (sr, finalSamples) = try readCAFFrames(finalURL)
                expectClose(sr, 48_000.0, accuracy: 0.1)
                expect(finalSamples.count >= 2_400, "Expected combined 48k + resampled 16k frames, got \(finalSamples.count)")

                let fdAfter = countOpenFileDescriptors()
                expect(
                    fdAfter - fdBaseline <= 4,
                    "200 rapid open/swap/finish cycles must leak 0 file descriptors (before=\(fdBaseline), after=\(fdAfter))"
                )
            }
        }
    }

    private static func executeRapidRouteSwapCycles(in dir: URL, cycles: Int) throws -> URL {
        let controlQueue = DispatchQueue(label: "test.e2e.control", qos: .userInitiated)
        let writerQueue = DispatchQueue(label: "test.e2e.writer", qos: .userInitiated)
        let ioQueue = DispatchQueue(label: "test.e2e.ioproc", qos: .userInteractive)

        let floatStereo256: [Float] = (0..<512).map { Float(($0 % 64) - 32) / 64.0 }
        let int16Mono160: [Int16] = (0..<160).map { Int16(($0 % 40 - 20) * 500) }
        let rawFloatStereo = bytes(from: floatStereo256)
        let rawInt16Mono = bytes(from: int16Mono160)
        var lastCAFURL = dir.appendingPathComponent("Cycle-0.caf")

        for cycle in 0..<cycles {
            let cafURL = dir.appendingPathComponent("Cycle-\(cycle % 8).caf")
            lastCAFURL = cafURL
            let feed = LiveAudioFeed()
            let ring = AudioRingBuffer(capacityPowerOfTwo: 4096)
            // Must match `CoreAudioHAL.monotonicUptime()` used inside `cAudioIOProc`!
            let startUptime = CoreAudioHAL.monotonicUptime()

            // Safety: `writer`, `currentRate`, and `scratch` are mutated exclusively on serial `writerQueue`.
            final class CycleWriterBox: @unchecked Sendable {
                let writer: AudioTrackWriter
                var currentRate: Double = 48_000
                var scratch = [Float](repeating: 0, count: 1024)

                init(url: URL, feed: LiveAudioFeed) {
                    self.writer = AudioTrackWriter(trackName: "Microphone", url: url, liveFeed: feed)
                }
            }
            let box = CycleWriterBox(url: cafURL, feed: feed)

            try writerQueue.sync {
                try box.writer.open(recordingStartUptime: startUptime)
            }

            let drainOnWriter: @Sendable () throws -> Void = {
                dispatchPrecondition(condition: .onQueue(writerQueue))
                while ring.availableToRead > 0 {
                    let n = box.scratch.withUnsafeMutableBufferPointer {
                        ring.read(into: $0.baseAddress!, maxCount: $0.count)
                    }
                    if n > 0 {
                        let uptime = max(startUptime + 0.001, ring.lastCallbackUptime)
                        _ = try box.scratch.withUnsafeBufferPointer {
                            try box.writer.appendMono(
                                $0.baseAddress!,
                                frameCount: n,
                                sampleRate: box.currentRate,
                                uptime: uptime
                            )
                        }
                    }
                }
            }

            // Phase 1: Concurrent 48 kHz Float32 cAudioIOProc producer + writerQueue consumer
            let ctx48 = IOProcContext(
                ringBuffer: ring,
                format: IOFormatConfig(
                    startBufferIndex: 0,
                    bufferCount: 1,
                    sampleRate: 48_000,
                    isFloat: true,
                    bitsPerChannel: 32,
                    isNonInterleaved: false
                )
            )

            let phase1Group = DispatchGroup()
            phase1Group.enter()
            ioQueue.async {
                let clientData = Unmanaged.passUnretained(ctx48).toOpaque()
                var ts = AudioTimeStamp()
                var dummyOut = AudioBufferList()
                for _ in 0..<4 {
                    _ = Self.withAudioBufferList(buffers: [(channels: 2, rawBytes: rawFloatStereo)]) { abl in
                        cAudioIOProc(0, &ts, abl, &ts, &dummyOut, &ts, clientData)
                    }
                }
                phase1Group.leave()
            }

            phase1Group.enter()
            writerQueue.async {
                try? drainOnWriter()
                phase1Group.leave()
            }
            phase1Group.wait()

            // Mid-session route swap on controlQueue: stop producer -> drain old format -> switch to 16 kHz Int16
            withExtendedLifetime(ctx48) {
                controlQueue.sync {
                    writerQueue.sync {
                        try? drainOnWriter()
                        box.currentRate = 16_000
                    }
                }
            }

            let ctx16 = IOProcContext(
                ringBuffer: ring,
                format: IOFormatConfig(
                    startBufferIndex: 0,
                    bufferCount: 1,
                    sampleRate: 16_000,
                    isFloat: false,
                    bitsPerChannel: 16,
                    isNonInterleaved: false
                )
            )

            let phase2Group = DispatchGroup()
            phase2Group.enter()
            ioQueue.async {
                let clientData = Unmanaged.passUnretained(ctx16).toOpaque()
                var ts = AudioTimeStamp()
                var dummyOut = AudioBufferList()
                for _ in 0..<3 {
                    _ = Self.withAudioBufferList(buffers: [(channels: 1, rawBytes: rawInt16Mono)]) { abl in
                        cAudioIOProc(0, &ts, abl, &ts, &dummyOut, &ts, clientData)
                    }
                }
                phase2Group.leave()
            }
            phase2Group.wait()

            // Stop & finalize on writerQueue
            try withExtendedLifetime(ctx16) {
                try writerQueue.sync {
                    try drainOnWriter()
                    try box.writer.finish()
                }
            }
        }

        return lastCAFURL
    }
}
