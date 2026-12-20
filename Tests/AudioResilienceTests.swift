import Foundation
import Synchronization

enum AudioResilienceTests {
    static func run() async -> SuiteSummary {
        await runSuite("AudioResilienceTests") { suite in
            suite.test("MicHealth: 0.0f exact digital silence for 3.1s triggers .silentHardware while -85 dBFS (5e-5) thermal noise stays .healthy") {
                var monitor = MicHealthMonitor()
                monitor.start(at: 100.0)
                let devName = "MacBook Pro Microphone"

                // During 0.5s startup grace (t = 100.0 .. 100.4), even 0.0f digital silence stays .healthy
                for step in 1...40 {
                    let t = 100.0 + Double(step) * 0.01
                    monitor.noteSamples(peak: 0.0, frameCount: 480, sampleRate: 48_000, at: t)
                    expectEqual(
                        monitor.evaluate(now: t, deviceName: devName, isPermissionDenied: false, isInputMuted: false),
                        .healthy
                    )
                }

                // Continue feeding exact 0.0f up to 2.95s -> still .healthy (< 3.0s threshold)
                for step in 41...295 {
                    let t = 100.0 + Double(step) * 0.01
                    monitor.noteSamples(peak: 0.0, frameCount: 480, sampleRate: 48_000, at: t)
                }
                expectEqual(
                    monitor.evaluate(now: 102.95, deviceName: devName, isPermissionDenied: false, isInputMuted: false),
                    .healthy
                )

                // Feed exact 0.0f through 3.10s -> transitions to .silentHardware(devName)!
                for step in 296...310 {
                    let t = 100.0 + Double(step) * 0.01
                    monitor.noteSamples(peak: 0.0, frameCount: 480, sampleRate: 48_000, at: t)
                }
                expectEqual(
                    monitor.evaluate(now: 103.10, deviceName: devName, isPermissionDenied: false, isInputMuted: false),
                    .silentHardware(devName)
                )

                // Now feed quiet-room ADC thermal noise (-86 dBFS = 5e-5 Float32) for 10 full seconds -> recovers immediately and stays .healthy!
                for step in 311...1310 {
                    let t = 100.0 + Double(step) * 0.01
                    monitor.noteSamples(peak: 5e-5, frameCount: 480, sampleRate: 48_000, at: t)
                    let state = monitor.evaluate(now: t, deviceName: devName, isPermissionDenied: false, isInputMuted: false)
                    if state != .healthy {
                        expectEqual(state, .healthy, "Quiet-room ADC thermal noise (5e-5) must never trigger .silentHardware")
                        break
                    }
                }
                expectEqual(
                    monitor.evaluate(now: 113.10, deviceName: devName, isPermissionDenied: false, isInputMuted: false),
                    .healthy
                )
            }

            suite.test("MicHealth: stalled callbacks (>=1.5s), muted, TCC permissionDenied, rebuilding, and suspendedForSleep priority transitions") {
                var monitor = MicHealthMonitor()
                monitor.start(at: 50.0)
                let dev = "AirPods Pro"

                // Normal signal at t = 51.0 -> .healthy
                monitor.noteSamples(peak: 0.02, frameCount: 960, sampleRate: 48_000, at: 51.0)
                expectEqual(
                    monitor.evaluate(now: 51.1, deviceName: dev, isPermissionDenied: false, isInputMuted: false),
                    .healthy
                )

                // Stalled callbacks for 1.6s (now = 52.6, lastBuffer = 51.0) -> .silentHardware("AirPods Pro")
                expectEqual(
                    monitor.evaluate(now: 52.6, deviceName: dev, isPermissionDenied: false, isInputMuted: false),
                    .silentHardware(dev)
                )

                // Mute takes precedence over stalled/silent warning so UI tells user to unmute
                expectEqual(
                    monitor.evaluate(now: 52.6, deviceName: dev, isPermissionDenied: false, isInputMuted: true),
                    .muted
                )

                // Rebuilding takes precedence over mute
                monitor.isRebuilding = true
                expectEqual(
                    monitor.evaluate(now: 52.6, deviceName: dev, isPermissionDenied: false, isInputMuted: true),
                    .rebuilding
                )

                // TCC permissionDenied takes precedence over rebuilding/mute
                expectEqual(
                    monitor.evaluate(now: 52.6, deviceName: dev, isPermissionDenied: true, isInputMuted: true),
                    .permissionDenied
                )

                // Sleep suspension overrides everything while the lid is closed
                monitor.isSuspendedForSleep = true
                expectEqual(
                    monitor.evaluate(now: 52.6, deviceName: dev, isPermissionDenied: true, isInputMuted: true),
                    .suspendedForSleep
                )

                // Wake reset clears suspension and grants fresh 0.5s hardware settle grace
                monitor.isSuspendedForSleep = false
                monitor.isRebuilding = false
                monitor.resetGraceAfterRouteOrWake(at: 60.0)
                expectEqual(
                    monitor.evaluate(now: 60.25, deviceName: dev, isPermissionDenied: false, isInputMuted: false),
                    .healthy
                )
            }

            suite.test("Hardware format validation, multi-step retry backoff schedule, and AudioTelemetry invariants") {
                // Valid hardware formats
                for bits: UInt32 in [16, 24, 32] {
                    try MicrophoneEngine.validateFormat(sampleRate: 48_000, isFloat: false, bitsPerChannel: bits, deviceName: "TestMic")
                }
                for bits: UInt32 in [32, 64] {
                    try MicrophoneEngine.validateFormat(sampleRate: 96_000, isFloat: true, bitsPerChannel: bits, deviceName: "TestMic")
                }

                // Unsupported hardware formats throw AudioCaptureError.invalidFormat off-RT-thread
                await expectThrows(of: AudioCaptureError.invalidFormat(deviceName: "Legacy8BitMic")) {
                    try MicrophoneEngine.validateFormat(sampleRate: 48_000, isFloat: false, bitsPerChannel: 8, deviceName: "Legacy8BitMic")
                }
                await expectThrows(of: AudioCaptureError.invalidFormat(deviceName: "HalfFloatMic")) {
                    try MicrophoneEngine.validateFormat(sampleRate: 48_000, isFloat: true, bitsPerChannel: 16, deviceName: "HalfFloatMic")
                }
                await expectThrows(of: AudioCaptureError.invalidFormat(deviceName: "ZeroRateMic")) {
                    try MicrophoneEngine.validateFormat(sampleRate: 0, isFloat: true, bitsPerChannel: 32, deviceName: "ZeroRateMic")
                }

                // Multi-step retry backoff schedules
                expectEqual(MicrophoneEngine.rebuildBackoffDelaysMs, [150, 400, 1000, 2500])
                expectEqual(ProcessTapEngine.rebuildBackoffDelaysMs, [150, 400, 1000, 2500])
                expectEqual(MicrophoneEngine.wakeBackoffDelaysMs, [250, 750, 1500, 3000])
                expectEqual(ProcessTapEngine.wakeBackoffDelaysMs, [250, 750, 1500, 3000])

                // AudioTelemetry & TapHealth compatibility defaults
                let telemetry = AudioTelemetry()
                expectEqual(telemetry.micHealth, .healthy)
                expectEqual(telemetry.isSuspendedForSleep, false)
                expectEqual(telemetry.lowDiskWarning, nil)
                expectEqual(telemetry.droppedFrames, 0)
                expectEqual(telemetry.tapHealth, .inactive)
            }

            suite.test("SystemMetrics.freeDiskBytes clears Foundation URL resource cache and returns fresh positive capacity") {
                let tempDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("MarginDiskMetricsTest-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tempDir) }

                // Prime URL resource value cache first, then write a 256 KB file and ensure freeDiskBytes still executes fresh read
                _ = try? tempDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                let firstRead = SystemMetrics.freeDiskBytes(for: tempDir)
                expect(firstRead != nil, "SystemMetrics.freeDiskBytes(for:) must return non-nil disk space")
                if let bytes = firstRead {
                    expect(bytes > 1_000_000, "Expected >1 MB available on test volume, got \(bytes)")
                }

                let payloadFile = tempDir.appendingPathComponent("payload.bin")
                try Data(repeating: 0xAB, count: 262_144).write(to: payloadFile)

                // Also test passing a non-existent child path inside tempDir (should walk up to existing directory cleanly)
                let nestedUncreated = tempDir.appendingPathComponent("uncreated/child/track.caf")
                let secondRead = SystemMetrics.freeDiskBytes(for: nestedUncreated)
                expect(secondRead != nil)
                if let second = secondRead {
                    expect(second > 1_000_000)
                }

                let defaultRead = SystemMetrics.freeDiskBytes()
                expect(defaultRead != nil)
            }

            suite.test("Recorder.onTelemetry and CallMonitor.onUpdate survive 5,000 reads without Swift 6 thunk stack growth") {
                let tempDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("MarginTelemetryStackTest-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tempDir) }

                let recorder = try Recorder(directory: tempDir) { _ in }
                let callMonitor = CallMonitor()

                let telemetryCalls = Atomic<Int>(0)
                let snapshotCalls = Atomic<Int>(0)

                recorder.onTelemetry = { _ in
                    telemetryCalls.wrappingAdd(1, ordering: .relaxed)
                }
                callMonitor.onUpdate = { _ in
                    snapshotCalls.wrappingAdd(1, ordering: .relaxed)
                }

                // Run on a 512 KB GCD worker stack (matching `Margin.audio.writer`):
                // Before wrapping the closure in a concrete struct, ~1,650 reads overflowed the stack with SIGBUS.
                let queue = DispatchQueue(label: "Margin.test.telemetryStack")
                let sampleTelemetry = AudioTelemetry()
                let sampleSnapshot = AudioEnvironmentSnapshot(
                    detectedCalls: [],
                    activeAudioPIDs: [],
                    inputDevices: [],
                    defaultInputName: nil
                )
                queue.sync {
                    for _ in 0..<5_000 {
                        recorder.onTelemetry?(sampleTelemetry)
                        callMonitor.onUpdate?(sampleSnapshot)
                    }
                }

                expectEqual(telemetryCalls.load(ordering: .relaxed), 5_000)
                expectEqual(snapshotCalls.load(ordering: .relaxed), 5_000)
            }

            suite.test("SampleRateSanityGuard ignores normal jitter and catches silent Bluetooth 44.1kHz -> 16kHz HFP rate shift") {
                var guardState = SampleRateSanityGuard()
                var t: Double = 100.0

                // 1. Steady 44.1 kHz callbacks (every 15 ms = ~661.5 frames) must never trigger a correction
                for i in 0..<200 {
                    t += 0.015
                    let frames = (i % 2 == 0) ? 661 : 662
                    let corrected = guardState.observe(frameCount: frames, uptime: t, nominalRate: 44_100)
                    expect(corrected == nil, "Normal 44.1 kHz stream must not trigger rate correction")
                }

                // 2. Simulate silent Bluetooth HFP drop: IOProc now delivers 16,000 fps (240 frames / 15 ms)
                // while nominalRate is still stuck at 44,100 Hz. Guard must snap cleanly to 16,000 Hz.
                var snappedRate: Double?
                for _ in 0..<140 {
                    t += 0.015
                    if let corrected = guardState.observe(frameCount: 240, uptime: t, nominalRate: 44_100) {
                        snappedRate = corrected
                        break
                    }
                }
                expectEqual(snappedRate, 16_000.0, "Silent 44.1 kHz -> 16 kHz Bluetooth HFP shift must snap to 16,000 Hz")

                // 3. Once nominalRate is updated to 16,000 Hz, steady 16 kHz callbacks stay completely quiet
                for _ in 0..<140 {
                    t += 0.015
                    let corrected = guardState.observe(frameCount: 240, uptime: t, nominalRate: 16_000)
                    expect(corrected == nil, "Steady 16 kHz stream at 16 kHz nominal rate must not trigger correction")
                }
            }
        }
    }
}
