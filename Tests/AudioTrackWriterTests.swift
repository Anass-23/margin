@preconcurrency import AVFoundation
import CoreAudio
import Darwin
import Foundation
import Synchronization

enum AudioTrackWriterTests {
    private static func makeTempDirectory(label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarginAudioWriterTests-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func generateSineWave(
        frequency: Double = 440.0,
        amplitude: Float = 0.5,
        sampleRate: Double,
        frameCount: Int
    ) -> [Float] {
        let twoPiF = 2.0 * Double.pi * frequency / sampleRate
        return (0..<frameCount).map { idx in
            amplitude * Float(sin(Double(idx) * twoPiF))
        }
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

    static func run() async -> SuiteSummary {
        await runSuite("AudioTrackWriterTests") { suite in
            suite.test("Resampling accuracy across 8 kHz (Int16 & Float32), 16 kHz, 44.1 kHz, and 48 kHz + zero steady-state allocations") {
                let dir = try makeTempDirectory(label: "rates")
                defer { try? FileManager.default.removeItem(at: dir) }

                // 1. Test 8 kHz Int16 -> AudioRingBuffer -> AudioTrackWriter -> 48 kHz CAF + 16 kHz LiveAudioFeed
                do {
                    let feed = LiveAudioFeed()
                    let url8kInt16 = dir.appendingPathComponent("Mic8kInt16.caf")
                    let writer = AudioTrackWriter(trackName: "Mic8kInt16", url: url8kInt16, liveFeed: feed)
                    try writer.open(recordingStartUptime: 100.0)

                    let ring = AudioRingBuffer(capacityPowerOfTwo: 16384)
                    let i16Frames = 8_000 // 1.0s @ 8 kHz
                    let int16Sine: [Int16] = (0..<i16Frames).map { i in
                        let v = 0.5 * sin(2.0 * Double.pi * 440.0 * Double(i) / 8_000.0)
                        return Int16(v * 32_767.0)
                    }
                    let abl = AudioBufferList.allocate(maximumBuffers: 1)
                    defer { free(abl.unsafeMutablePointer) }
                    int16Sine.withUnsafeBytes { raw in
                        let mem = UnsafeMutableRawPointer(mutating: raw.baseAddress!)
                        abl.count = 1
                        abl[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: mem)
                        _ = ring.writeFromAudioBufferList(
                            abl.unsafePointer,
                            startBufferIndex: 0,
                            bufferCount: 1,
                            isFloat: false,
                            bitsPerChannel: 16,
                            isNonInterleaved: false,
                            uptime: 101.0
                        )
                    }

                    var scratch = [Float](repeating: 0, count: 800)
                    var step = 0
                    while ring.availableToRead > 0 {
                        let n = scratch.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: 800) }
                        step += 1
                        _ = try scratch.withUnsafeBufferPointer {
                            try writer.appendMono($0.baseAddress!, frameCount: n, sampleRate: 8_000, uptime: 100.0 + Double(step) * 0.1)
                        }
                    }
                    try writer.finish()

                    let (sr, decoded) = try readCAFFrames(url8kInt16)
                    expectClose(sr, 48_000, accuracy: 0.1)
                    expect(abs(decoded.count - 48_000) <= 96, "Expected ~48,000 resampled frames from 1s of 8 kHz Int16, got \(decoded.count)")
                    expect(decoded.allSatisfy { $0.isFinite }, "Resampled CAF must contain zero NaN/Inf")
                    expectEqual(writer.steadyStateBufferAllocations, 0)
                    expect(abs(Int(feed.totalFrames(for: "Mic8kInt16")) - 16_000) <= 64, "Expected ~16,000 live frames")
                }

                // 2. Test 8 kHz Float32, 16 kHz, 44.1 kHz, and 48 kHz streaming accuracy
                for inputRate in [8_000.0, 16_000.0, 44_100.0, 48_000.0] {
                    let feed = LiveAudioFeed()
                    let trackName = "Rate\(Int(inputRate))"
                    let fileURL = dir.appendingPathComponent("\(trackName).caf")
                    let writer = AudioTrackWriter(trackName: trackName, url: fileURL, liveFeed: feed)
                    try writer.open(recordingStartUptime: 200.0)

                    let totalInFrames = Int(inputRate) // 1.0 second
                    let sine = generateSineWave(sampleRate: inputRate, frameCount: totalInFrames)
                    let chunkSize = max(160, totalInFrames / 20)
                    var offset = 0
                    while offset < totalInFrames {
                        let count = min(chunkSize, totalInFrames - offset)
                        let endUptime = 200.0 + Double(offset + count) / inputRate
                        _ = try sine.withUnsafeBufferPointer { buf in
                            try writer.appendMono(buf.baseAddress!.advanced(by: offset), frameCount: count, sampleRate: inputRate, uptime: endUptime)
                        }
                        offset += count
                    }
                    try writer.finish()

                    expectEqual(writer.steadyStateBufferAllocations, 0, "Expected 0 steady-state AVAudioPCMBuffer allocations for \(Int(inputRate)) Hz")

                    let (cafRate, samples) = try readCAFFrames(fileURL)
                    expectClose(cafRate, 48_000.0, accuracy: 0.1)
                    expect(abs(samples.count - 48_000) <= 96, "1.0s at \(Int(inputRate)) Hz should produce ~48,000 CAF frames, got \(samples.count)")
                    expect(samples.allSatisfy { $0.isFinite })
                    let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
                    expect(peak > 0.35 && peak < 0.65, "Expected preserved sine amplitude ~0.5 for \(Int(inputRate)) Hz, got \(peak)")

                    let liveTotal = feed.totalFrames(for: trackName)
                    expect(abs(Int(liveTotal) - 16_000) <= 64, "1.0s at \(Int(inputRate)) Hz should produce ~16,000 live 16kHz frames, got \(liveTotal)")
                }
            }

            suite.test("Mid-stream 48 kHz -> 16 kHz -> 48 kHz Bluetooth HFP rate switch preserves chronological order & frame count") {
                let dir = try makeTempDirectory(label: "rateswitch")
                defer { try? FileManager.default.removeItem(at: dir) }

                let feed = LiveAudioFeed()
                let cafURL = dir.appendingPathComponent("Switch.caf")
                let writer = AudioTrackWriter(trackName: "Switch", url: cafURL, liveFeed: feed)
                try writer.open(recordingStartUptime: 50.0)

                // Segment 1: 0.5s @ 48 kHz (amplitude 0.25) -> 24,000 disk frames
                let seg1 = generateSineWave(amplitude: 0.25, sampleRate: 48_000, frameCount: 24_000)
                _ = try seg1.withUnsafeBufferPointer {
                    try writer.appendMono($0.baseAddress!, frameCount: 24_000, sampleRate: 48_000, uptime: 50.5)
                }

                // Segment 2: 0.5s @ 16 kHz (amplitude 0.75) -> 24,000 disk frames
                let seg2 = generateSineWave(amplitude: 0.75, sampleRate: 16_000, frameCount: 8_000)
                for chunkIdx in 0..<10 {
                    let count = 800
                    let endUptime = 50.5 + Double((chunkIdx + 1) * count) / 16_000.0
                    _ = try seg2.withUnsafeBufferPointer {
                        try writer.appendMono($0.baseAddress!.advanced(by: chunkIdx * count), frameCount: count, sampleRate: 16_000, uptime: endUptime)
                    }
                }

                // Segment 3: 0.5s @ 48 kHz (amplitude 0.40) -> 24,000 disk frames
                let seg3 = generateSineWave(amplitude: 0.40, sampleRate: 48_000, frameCount: 24_000)
                _ = try seg3.withUnsafeBufferPointer {
                    try writer.appendMono($0.baseAddress!, frameCount: 24_000, sampleRate: 48_000, uptime: 51.5)
                }

                try writer.finish()

                let (sr, samples) = try readCAFFrames(cafURL)
                expectClose(sr, 48_000.0, accuracy: 0.1)
                expect(abs(samples.count - 72_000) <= 96, "Expected ~72,000 total frames across 1.5s rate-switched stream, got \(samples.count)")
                expect(samples.allSatisfy { $0.isFinite })

                // Verify middle segment (around frame 36,000) has the 0.75-amplitude 16 kHz resampled wave
                if samples.count >= 60_000 {
                    let midPeak = samples[30_000..<42_000].reduce(Float(0)) { max($0, abs($1)) }
                    expect(midPeak > 0.60 && midPeak < 0.85, "Middle 16 kHz segment must stay in chronological center (peak=\(midPeak))")
                }
                expect(abs(Int(feed.totalFrames(for: "Switch")) - 24_000) <= 64)
            }

            suite.test("LiveAudioFeed enforces 60-second memory cap and tracks droppedFrames when consumer never trims") {
                let feed = LiveAudioFeed()
                let chunkFrames = 16_000 // 1.0s chunks at 16 kHz
                let oneSecond = (0..<chunkFrames).map { Float($0 % 100) * 0.01 }

                // Feed 180 seconds (3 minutes = 2,880,000 frames) across both Microphone and Call without ever calling trim()
                for sec in 0..<180 {
                    let tagged = oneSecond.map { $0 + Float(sec) }
                    tagged.withUnsafeBufferPointer { buf in
                        feed.append(track: "Microphone", samples: buf.baseAddress!, count: chunkFrames)
                        feed.append(track: "Call", samples: buf.baseAddress!, count: chunkFrames)
                    }
                }

                expectEqual(feed.bufferedFrameCount(for: "Microphone"), LiveAudioFeed.maxFrames) // 960,000 (3.84 MB)
                expectEqual(feed.bufferedFrameCount(for: "Call"), LiveAudioFeed.maxFrames)       // 960,000 (3.84 MB)
                expectEqual(feed.totalFrames(for: "Microphone"), Int64(180 * 16_000))
                expectEqual(feed.droppedFrames(for: "Microphone"), Int64(120 * 16_000))
                expectEqual(feed.droppedFrames(for: "Call"), Int64(120 * 16_000))

                // Reading from frame 0 clamps automatically to baseFrame (second 120 = frame 1,920,000)
                if let slice = feed.readSlice(track: "Microphone", fromFrame: 0, maxFrames: 16) {
                    expectEqual(slice.startFrame, Int64(120 * 16_000))
                    expectClose(Double(slice.samples[0]), 120.0, accuracy: 1e-4)
                } else {
                    expect(false, "Expected readSlice to return buffered 60-second tail")
                }
            }

            suite.test("Low-disk warning (<1 GB) and proactive critical disk-full stop (<200 MB) preserve 100% of recorded audio") {
                let dir = try makeTempDirectory(label: "diskguard")
                defer { try? FileManager.default.removeItem(at: dir) }

                let simulatedFreeBytes = Atomic<Int64>(800_000_000) // Start at 800 MB (<1 GB warning)
                let observedWarning = Mutex<String?>(nil)

                let cafURL = dir.appendingPathComponent("Microphone.caf")
                let writer = AudioTrackWriter(trackName: "Microphone", url: cafURL, liveFeed: nil)
                writer.diskSpaceProvider = { _ in
                    simulatedFreeBytes.load(ordering: .relaxed)
                }
                writer.onLowDiskWarning = { warning in
                    observedWarning.withLock { $0 = warning }
                }

                try writer.open(recordingStartUptime: 10.0)
                expectEqual(observedWarning.withLock { $0 }, "Low disk space (<1 GB remaining)")

                // Stream 4.5s (9 x 0.5s = 216,000 frames) continuously
                let audio = generateSineWave(sampleRate: 48_000, frameCount: 24_000)
                for step in 1...9 {
                    _ = try audio.withUnsafeBufferPointer {
                        try writer.appendMono($0.baseAddress!, frameCount: 24_000, sampleRate: 48_000, uptime: 10.0 + Double(step) * 0.5)
                    }
                }

                // Drop free space below 200 MB at t = 15.0s (5.0s periodic check triggers!) -> throws .diskFull while saving all 240,000 frames!
                simulatedFreeBytes.store(120_000_000, ordering: .relaxed)
                await expectThrows(of: AudioCaptureError.diskFull) {
                    try audio.withUnsafeBufferPointer {
                        try writer.appendMono($0.baseAddress!, frameCount: 24_000, sampleRate: 48_000, uptime: 15.0)
                    }
                }

                // Subsequent finish() is idempotent and the saved CAF has all 240,000 frames (5.0s) intact!
                try writer.finish()
                let (sr, recoveredSamples) = try readCAFFrames(cafURL)
                expectClose(sr, 48_000.0, accuracy: 0.1)
                expectEqual(recoveredSamples.count, 240_000)
            }

            suite.test("Simulated SIGKILL crash recovery repairs -1 CAF header, truncates 3 trailing garbage bytes, removes empty Call.caf, and clears SessionJournal.json") {
                let libraryRoot = try makeTempDirectory(label: "sigkill")
                defer { try? FileManager.default.removeItem(at: libraryRoot) }

                let meetingsDir = libraryRoot.appendingPathComponent("Meetings", isDirectory: true)
                let crashedFolder = meetingsDir.appendingPathComponent("2026-12-10-Standup", isDirectory: true)
                try FileManager.default.createDirectory(at: crashedFolder, withIntermediateDirectories: true)

                // Write active SessionJournal.json as Recorder does at startSync
                try RecordingJournal(state: "recording", startedAt: Date()).write(to: crashedFolder)

                let micURL = crashedFolder.appendingPathComponent("Microphone.caf")
                let callURL = crashedFolder.appendingPathComponent("Call.caf")

                // Open both writers and write 1.0s (48,000 frames) to Microphone.caf and 0 frames to Call.caf, WITHOUT calling finish()!
                let expectedSamples = generateSineWave(frequency: 330.0, amplitude: 0.6, sampleRate: 48_000, frameCount: 48_000)
                do {
                    let micWriter = AudioTrackWriter(trackName: "Microphone", url: micURL, liveFeed: nil)
                    let callWriter = AudioTrackWriter(trackName: "Call", url: callURL, liveFeed: nil)
                    try micWriter.open(recordingStartUptime: 1.0)
                    try callWriter.open(recordingStartUptime: 1.0)
                    _ = try expectedSamples.withUnsafeBufferPointer {
                        try micWriter.appendMono($0.baseAddress!, frameCount: 48_000, sampleRate: 48_000, uptime: 2.0)
                    }
                    // Intentionally drop micWriter & callWriter without finish() to simulate SIGKILL / power loss!
                }

                // Append 3 trailing garbage bytes to Microphone.caf to simulate torn mid-sample write on power loss
                let appendFD = micURL.path.withCString { Darwin.open($0, O_WRONLY | O_APPEND) }
                expect(appendFD >= 0)
                if appendFD >= 0 {
                    let garbage: [UInt8] = [0xDE, 0xAD, 0xBE]
                    _ = garbage.withUnsafeBytes { Darwin.write(appendFD, $0.baseAddress!, 3) }
                    Darwin.close(appendFD)
                }

                // Verify unfinalized size has 3 extra unaligned bytes (68 + 192,000 + 3 = 192,071)
                let preRepairSize = (try? FileManager.default.attributesOfItem(atPath: micURL.path)[.size] as? Int) ?? 0
                expectEqual(preRepairSize, 68 + 48_000 * 4 + 3)

                // Run crash recovery across meetingsLibrary
                let recoveredFolders = Recorder.recoverInterruptedRecordings(in: libraryRoot)
                expectEqual(recoveredFolders.map(\.standardizedFileURL), [crashedFolder.standardizedFileURL])

                // SessionJournal.json and 0-sample Call.caf must be removed
                expect(!FileManager.default.fileExists(atPath: RecordingJournal.url(in: crashedFolder).path))
                expect(!FileManager.default.fileExists(atPath: callURL.path), "0-sample Call.caf must be deleted during crash recovery")

                // Repaired Microphone.caf must have exact aligned size (68 + 192,000) and open cleanly in AVAudioFile(forReading:)
                let postRepairSize = (try? FileManager.default.attributesOfItem(atPath: micURL.path)[.size] as? Int) ?? 0
                expectEqual(postRepairSize, 68 + 48_000 * 4)

                let (sr, readSamples) = try readCAFFrames(micURL)
                expectClose(sr, 48_000.0, accuracy: 0.1)
                expectEqual(readSamples.count, 48_000)
                expectClose(Double(readSamples[123]), Double(expectedSamples[123]), accuracy: 1e-6)
                expectClose(Double(readSamples[47_999]), Double(expectedSamples[47_999]), accuracy: 1e-6)
            }

            suite.test("Pause/Resume (coffee break) and openForAppend continue existing CAF seamlessly without injecting break silence") {
                let dir = try makeTempDirectory(label: "resume-append")
                defer { try? FileManager.default.removeItem(at: dir) }

                let micURL = dir.appendingPathComponent("Microphone.caf")
                let callURL = dir.appendingPathComponent("Call.caf")

                // Part 1: Record 1.0s (48,000 frames), then simulate a 15-minute (900s) coffee break pause,
                // then resume for another 0.5s (24,000 frames) in the same open session.
                let part1 = generateSineWave(frequency: 440.0, amplitude: 0.4, sampleRate: 48_000, frameCount: 48_000)
                let part2 = generateSineWave(frequency: 880.0, amplitude: 0.3, sampleRate: 48_000, frameCount: 24_000)
                let writer1 = AudioTrackWriter(trackName: "Microphone", url: micURL, liveFeed: nil)
                try writer1.open(recordingStartUptime: 100.0)
                _ = try part1.withUnsafeBufferPointer {
                    try writer1.appendMono($0.baseAddress!, frameCount: 48_000, sampleRate: 48_000, uptime: 101.0)
                }
                writer1.syncToDisk()
                // Simulate 15-minute manual pause (900.0s)
                writer1.adjustForSuspendedDuration(900.0)
                _ = try part2.withUnsafeBufferPointer {
                    try writer1.appendMono($0.baseAddress!, frameCount: 24_000, sampleRate: 48_000, uptime: 1001.5)
                }
                try writer1.finish()

                expectEqual(AudioTrackWriter.existingFrameCount(at: micURL), 72_000, "15-minute pause must not inject dead silence")

                // Part 2: Reopen the finalized CAF with openForAppend (and create an aligned Call.caf)
                // and append another 0.5s (24,000 frames) -> total 2.0s (96,000 frames).
                let part3 = generateSineWave(frequency: 660.0, amplitude: 0.5, sampleRate: 48_000, frameCount: 24_000)
                let existingFrames = AudioTrackWriter.existingFrameCount(at: micURL)
                let existingDuration = Double(existingFrames) / 48_000.0
                let resumeStartUptime = 2000.0 - existingDuration

                let micAppend = AudioTrackWriter(trackName: "Microphone", url: micURL, liveFeed: nil)
                let callAppend = AudioTrackWriter(trackName: "Call", url: callURL, liveFeed: nil)
                let micBase = try micAppend.openForAppend(recordingStartUptime: resumeStartUptime, alignToFrames: existingFrames)
                let callBase = try callAppend.openForAppend(recordingStartUptime: resumeStartUptime, alignToFrames: existingFrames)
                expectEqual(micBase, 72_000)
                expectEqual(callBase, 72_000, "New Call track must align to existing Microphone frame count")

                _ = try part3.withUnsafeBufferPointer {
                    try micAppend.appendMono($0.baseAddress!, frameCount: 24_000, sampleRate: 48_000, uptime: 2000.5)
                    try callAppend.appendMono($0.baseAddress!, frameCount: 24_000, sampleRate: 48_000, uptime: 2000.5)
                }
                try micAppend.finish()
                try callAppend.finish()

                let (micSR, micSamples) = try readCAFFrames(micURL)
                let (callSR, callSamples) = try readCAFFrames(callURL)
                expectClose(micSR, 48_000.0, accuracy: 0.1)
                expectClose(callSR, 48_000.0, accuracy: 0.1)
                expectEqual(micSamples.count, 96_000)
                expectEqual(callSamples.count, 96_000)
                expectClose(Double(micSamples[100]), Double(part1[100]), accuracy: 1e-6)
                expectClose(Double(micSamples[48_100]), Double(part2[100]), accuracy: 1e-6)
                expectClose(Double(micSamples[72_100]), Double(part3[100]), accuracy: 1e-6)
                expectClose(Double(callSamples[100]), 0.0, accuracy: 1e-6)
                expectClose(Double(callSamples[72_100]), Double(part3[100]), accuracy: 1e-6)
            }
        }
    }
}
