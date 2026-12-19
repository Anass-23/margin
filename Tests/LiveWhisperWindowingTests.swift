import Darwin
import Foundation
import Synchronization

enum LiveWhisperWindowingTests {
    private static var isThreadSanitizerActive: Bool {
        if ProcessInfo.processInfo.environment["TSAN"] == "1" {
            return true
        }
        return dlsym(UnsafeMutableRawPointer(bitPattern: -2), "__tsan_init") != nil
    }
    static func run() async -> SuiteSummary {
        await runSuite("LiveWhisperWindowingTests") { suite in
            suite.test("Passage omits isVolatile from Codable JSON and keeps volatile IDs stable") {
                let volatile1 = Passage(
                    source: "Microphone",
                    seconds: 14.32,
                    endSeconds: 15.10,
                    text: "We should ship the",
                    isVolatile: true
                )
                let volatile2 = Passage(
                    source: "Microphone",
                    seconds: 14.32,
                    endSeconds: 16.85,
                    text: "We should ship the new Whisper engine today.",
                    isVolatile: true
                )
                expectEqual(
                    volatile1.id,
                    "Microphone@volatile-14320",
                    "Volatile passage ID must anchor on source + start ms without text prefix"
                )
                expectEqual(
                    volatile1.id,
                    volatile2.id,
                    "Volatile passage ID must remain stable as tentative tail words grow"
                )
                expectNotEqual(
                    volatile1,
                    volatile2,
                    "Equatable must still detect tentative text updates so SwiftUI refreshes text content"
                )

                let confirmed = Passage(
                    source: "Microphone",
                    seconds: 14.32,
                    endSeconds: 16.85,
                    text: "We should ship the new Whisper engine today.",
                    isVolatile: false
                )
                expectEqual(confirmed.id, "Microphone@14320-16850-We should ship the new W")
                expectNotEqual(confirmed.id, volatile2.id)

                // Encode a volatile passage and verify "isVolatile" is never persisted to Whisper-transcript.json
                let encoded = try JSONEncoder().encode([volatile2, confirmed])
                let jsonString = String(decoding: encoded, as: UTF8.self)
                expect(
                    !jsonString.contains("isVolatile"),
                    "Encoded Whisper-transcript.json must omit transient isVolatile key"
                )

                let decoded = try JSONDecoder().decode([Passage].self, from: encoded)
                expectEqual(decoded.count, 2)
                if decoded.count == 2 {
                    expect(!decoded[0].isVolatile, "Decoded passages must always default isVolatile to false")
                    expect(!decoded[1].isVolatile)
                    expectEqual(decoded[0].text, volatile2.text)
                }

                // Legacy JSON without endSeconds or isVolatile decodes cleanly
                let legacyJSON = #"[{"source":"Call","seconds":42.5,"text":"Sounds good to me."}]"#
                let legacyDecoded = try JSONDecoder().decode([Passage].self, from: Data(legacyJSON.utf8))
                expectEqual(legacyDecoded.count, 1)
                if let first = legacyDecoded.first {
                    expectEqual(first.source, "Call")
                    expectEqual(first.seconds, 42.5)
                    expectEqual(first.endSeconds, nil)
                    expect(!first.isVolatile)
                }
            }

            suite.test("IncrementalTranscriptWindow freezes 3,000 passages (3 hours) in <15ms with exact parity") {
                // Simulate 3 hours (10,800 seconds) across 3,000 passages (~1 passage every 3.6s),
                // including periodic Call->Mic acoustic bleed duplicates and volatile live drafts.
                let totalCount = 3_000
                struct SimulatedTick {
                    let track: String
                    let scored: TranscriptQualityFilter.ScoredPassage
                    let draft: TranscriptQualityFilter.ScoredPassage?
                    let headSec: Double
                }
                var simulatedSteps = [SimulatedTick]()
                simulatedSteps.reserveCapacity(totalCount)

                var batchMic = [TranscriptQualityFilter.ScoredPassage]()
                var batchCall = [TranscriptQualityFilter.ScoredPassage]()

                for i in 0..<totalCount {
                    let baseSec = Double(i) * 3.6
                    if i % 5 == 2 {
                        // Remote Call utterance + weaker acoustic bleed on Microphone 0.25s later
                        let text = "Quarterly milestone item number \(i) is approved for rollout."
                        let callItem = TranscriptQualityFilter.ScoredPassage(
                            passage: Passage(source: "Call", seconds: baseSec, endSeconds: baseSec + 2.1, text: text),
                            rms: 0.065
                        )
                        let bleedMicItem = TranscriptQualityFilter.ScoredPassage(
                            passage: Passage(source: "Microphone", seconds: baseSec + 0.25, endSeconds: baseSec + 2.3, text: text),
                            rms: 0.020
                        )
                        simulatedSteps.append(.init(track: "Call", scored: callItem, draft: nil, headSec: baseSec))
                        simulatedSteps.append(.init(track: "Microphone", scored: bleedMicItem, draft: nil, headSec: baseSec + 0.25))
                        batchCall.append(callItem)
                        batchMic.append(bleedMicItem)
                    } else if i.isMultiple(of: 2) {
                        let micItem = TranscriptQualityFilter.ScoredPassage(
                            passage: Passage(
                                source: "Microphone",
                                seconds: baseSec,
                                endSeconds: baseSec + 2.0,
                                text: "Engineering update segment \(i) covers audio ring stability."
                            ),
                            rms: 0.055
                        )
                        let draft = i.isMultiple(of: 4)
                            ? TranscriptQualityFilter.ScoredPassage(
                                passage: Passage(
                                    source: "Microphone",
                                    seconds: baseSec + 2.2,
                                    endSeconds: baseSec + 3.0,
                                    text: "Tentative hypothesis \(i)",
                                    isVolatile: true
                                ),
                                rms: 0.04
                            )
                            : nil
                        simulatedSteps.append(.init(track: "Microphone", scored: micItem, draft: draft, headSec: baseSec))
                        batchMic.append(micItem)
                    } else {
                        let callItem = TranscriptQualityFilter.ScoredPassage(
                            passage: Passage(
                                source: "Call",
                                seconds: baseSec,
                                endSeconds: baseSec + 2.0,
                                text: "Design review note \(i) confirms zero frame drops on Metal."
                            ),
                            rms: 0.050
                        )
                        simulatedSteps.append(.init(track: "Call", scored: callItem, draft: nil, headSec: baseSec))
                        batchCall.append(callItem)
                    }
                }
                // Trim to exact 3,000 simulated committed passages
                if simulatedSteps.count > totalCount {
                    let excess = simulatedSteps.count - totalCount
                    for step in simulatedSteps.suffix(excess) {
                        if step.track == "Call" {
                            batchCall.removeLast()
                        } else {
                            batchMic.removeLast()
                        }
                    }
                    simulatedSteps.removeLast(excess)
                }
                expectEqual(simulatedSteps.count, totalCount)

                var window = IncrementalTranscriptWindow()
                var maxActiveBufferCount = 0

                let clock = ContinuousClock()
                let started = clock.now
                for step in simulatedSteps {
                    window.appendCommitted(step.scored, track: step.track)
                    window.setDraft(step.draft, track: step.track)
                    window.freeze(minCommittedHead: step.headSec)
                    _ = window.activeTailPassages()

                    let activeCount = window.micCommitted.count + window.callCommitted.count
                    if activeCount > maxActiveBufferCount {
                        maxActiveBufferCount = activeCount
                    }
                }
                window.setDrafts([], track: "Microphone")
                window.setDrafts([], track: "Call")
                let finalOutput = window.allPassages()
                let elapsed = started.duration(to: clock.now)
                let elapsedMs = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) * 1e-15

                let budgetMs: Double = Self.isThreadSanitizerActive ? 120.0 : 15.0
                expect(
                    elapsedMs < budgetMs,
                    "3,000 incremental live windowing ticks must finish in <\(Int(budgetMs)) ms (took \(String(format: "%.2f", elapsedMs)) ms)"
                )
                expect(
                    maxActiveBufferCount <= 12,
                    "Active tail buffer must stay O(1) bounded across 3 hours (max was \(maxActiveBufferCount))"
                )
                expect(window.frozenMerged.count > 2_300, "Majority of 3-hour transcript must be frozen in frozenMerged")

                // Verify strict chronological ordering and all-confirmed flags
                for i in 1..<finalOutput.count {
                    expect(
                        finalOutput[i - 1].seconds <= finalOutput[i].seconds,
                        "Output passages must be strictly chronological at index \(i)"
                    )
                }
                expect(finalOutput.allSatisfy { !$0.isVolatile }, "Final committed passages must have isVolatile == false")

                // Verify 100% parity against full-history cross-track deduplication
                let expectedBatch = TranscriptQualityFilter.mergeAndDeduplicateCrossTrack(
                    mic: batchMic,
                    call: batchCall
                )
                expectEqual(finalOutput, expectedBatch, "Incremental O(1) freeze must match full-batch deduplication")
            }

            suite.test("LiveWhisper marks drafts volatile, confirms after pause, and skips ahead when >24s behind") {
                let feed = LiveAudioFeed()
                let sr = Int(LiveAudioFeed.sampleRate)
                let dummyModel = URL(fileURLWithPath: "/tmp/mock-whisper.bin")
                let decodeCalls = Mutex<Int>(0)

                let worker = LiveWhisper(model: dummyModel, feed: feed) { _, samples, _ in
                    let callNum = decodeCalls.withLock { count -> Int in
                        count += 1
                        return count
                    }
                    let dur = Double(samples.count) / LiveAudioFeed.sampleRate
                    return [
                        WhisperEngine.RawSegment(
                            text: "Live utterance number \(callNum) with clear speech.",
                            startSec: 0.2,
                            endSec: max(0.8, dur - 0.3)
                        )
                    ]
                }

                // 1. Feed 2.5s of continuous speech (no trailing pause) -> produces volatile draft (`isVolatile == true`)
                let activeSpeech = Self.makeSine16k(seconds: 2.5, amplitude: 0.12)
                activeSpeech.withUnsafeBufferPointer { ptr in
                    feed.append(track: "Microphone", samples: ptr.baseAddress!, count: ptr.count)
                }

                let firstSnapshot = try await worker.read()
                expectEqual(firstSnapshot?.count, 1)
                if let draft = firstSnapshot?.first {
                    expect(draft.isVolatile, "Unpaused live speech window must emit volatile draft passage")
                }

                // 2. Append 1.0s of silence (trailing pause) -> commits passage (`isVolatile == false`)
                feed.appendSilence(track: "Microphone", frames: sr)
                let secondSnapshot = try await worker.read()
                expectEqual(secondSnapshot?.count, 1)
                if let confirmed = secondSnapshot?.first {
                    expect(!confirmed.isVolatile, "Trailing pause must confirm passage with isVolatile == false")
                }
                let cursorAfterConfirm = await worker.cursorFrame(for: "Microphone")
                expectEqual(cursorAfterConfirm, Int64(activeSpeech.count + sr))

                // 3. Simulate inference stall (> 24s backlog: append 30s of speech at once) ->
                //    LiveWhisper must skip ahead to `totalFrames - 12s` and decode immediately!
                let stalledBacklog = Self.makeSine16k(seconds: 30.0, amplitude: 0.12)
                stalledBacklog.withUnsafeBufferPointer { ptr in
                    feed.append(track: "Microphone", samples: ptr.baseAddress!, count: ptr.count)
                }
                let expectedTotal = feed.totalFrames(for: "Microphone")
                let thirdSnapshot = try await worker.read()
                let caughtUpCursor = await worker.cursorFrame(for: "Microphone")

                expectEqual(
                    caughtUpCursor,
                    expectedTotal - Int64(sr * 12),
                    "When >24s behind, LiveWhisper must advance cursor to totalFrames - 12s"
                )
                expectEqual(thirdSnapshot?.count, 2, "Expected earlier confirmed passage + new catch-up draft")
                if let latest = thirdSnapshot?.last {
                    expect(latest.isVolatile)
                    expect(
                        latest.seconds >= Double(expectedTotal - Int64(sr * 12)) / LiveAudioFeed.sampleRate,
                        "Catch-up draft timestamp must reflect the skipped-ahead cursor"
                    )
                }
            }
        }
    }

    private static func makeSine16k(seconds: Double, amplitude: Float) -> [Float] {
        let count = Int(seconds * LiveAudioFeed.sampleRate)
        var samples = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / LiveAudioFeed.sampleRate
            samples[i] = amplitude * Float(sin(2.0 * Double.pi * 240.0 * t))
        }
        return samples
    }
}
