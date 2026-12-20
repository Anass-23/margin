@preconcurrency import AVFoundation
import Accelerate
import Foundation
import OSLog

/// Pure-SIMD adaptive energy Voice Activity Detector (16 kHz mono Float32).
///
/// Prevents Whisper (`large-v3-turbo`) from decoding silent stretches — eliminating the #1 trigger
/// for autoregressive hallucination loops while making post-meeting transcription 3×–5× faster.
enum SpeechActivityDetector {
    struct Region: Equatable, Sendable {
        let startSample: Int
        let endSample: Int

        var startSeconds: Double { Double(startSample) / LiveAudioFeed.sampleRate }
        var endSeconds: Double { Double(endSample) / LiveAudioFeed.sampleRate }
    }

    private static let sampleRate = Int(LiveAudioFeed.sampleRate) // 16000
    private static let frameSamples = 800                         // 50 ms

    /// Quick gate for `LiveWhisper`: returns true only if the window contains at least 150 ms
    /// of real speech energy (rejecting single-sample clicks or steady background hum).
    static func hasActiveSpeech(in samples: [Float], trackName: String) -> Bool {
        let count = samples.count
        guard count >= frameSamples * 3 else { return false }

        let frameCount = count / frameSamples
        var rmsValues = [Float](repeating: 0, count: frameCount)
        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for i in 0..<frameCount {
                var r: Float = 0
                vDSP_rmsqv(base.advanced(by: i * frameSamples), 1, &r, vDSP_Length(frameSamples))
                rmsValues[i] = r
            }
        }

        let threshold = adaptiveThreshold(rmsValues: rmsValues, trackName: trackName)
        var consecutive = 0
        var activeFrames = 0
        for r in rmsValues {
            if r >= threshold {
                consecutive += 1
                if consecutive >= 2 {
                    activeFrames += (consecutive == 2 ? 2 : 1)
                }
            } else {
                consecutive = 0
            }
        }
        return activeFrames >= 3 // >= 150 ms of sustained speech
    }

    /// Segments a 16 kHz buffer into padded, natural conversational speech regions (each <= 28s,
    /// fitting cleanly inside Whisper's native 30-second encoder window).
    static func speechRegions(in samples: [Float], trackName: String) -> [Region] {
        let totalSamples = samples.count
        let frameCount = totalSamples / frameSamples
        guard frameCount >= 2 else { return [] }

        var rmsValues = [Float](repeating: 0, count: frameCount)
        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for i in 0..<frameCount {
                var r: Float = 0
                vDSP_rmsqv(base.advanced(by: i * frameSamples), 1, &r, vDSP_Length(frameSamples))
                rmsValues[i] = r
            }
        }

        let threshold = adaptiveThreshold(rmsValues: rmsValues, trackName: trackName)

        // Build speech mask requiring >= 2 consecutive active frames (100 ms) to reject clicks
        var rawSpans = [(start: Int, end: Int)]()
        var idx = 0
        while idx < frameCount {
            if rmsValues[idx] >= threshold {
                let start = idx
                while idx < frameCount && rmsValues[idx] >= threshold {
                    idx += 1
                }
                if (idx - start) >= 2 {
                    rawSpans.append((start, idx))
                }
            } else {
                idx += 1
            }
        }
        guard !rawSpans.isEmpty else { return [] }

        // Merge spans separated by short natural pauses (< 1.1 s = 22 frames)
        let mergeGapFrames = 22
        var merged = [(start: Int, end: Int)]()
        for span in rawSpans {
            if let last = merged.last, span.start - last.end <= mergeGapFrames {
                merged[merged.count - 1].end = span.end
            } else {
                merged.append(span)
            }
        }

        // Pad 300ms before onset and 350ms after tail so words are never clipped,
        // and split any continuous monologue > 28s at the quietest local dip.
        let leadFrames = 6  // 300 ms
        let tailFrames = 7  // 350 ms
        let maxRegionFrames = 560  // 28.0 s
        let minSplitOffset = 360   // 18.0 s

        var padded = [(start: Int, end: Int)]()
        for span in merged {
            let s = max(0, span.start - leadFrames)
            let e = min(frameCount, span.end + tailFrames)
            if let last = padded.last, s <= last.end {
                padded[padded.count - 1].end = max(last.end, e)
            } else {
                padded.append((s, e))
            }
        }

        var regions = [Region]()
        for span in padded {
            var curStart = span.start
            while span.end - curStart > maxRegionFrames {
                let searchLo = curStart + minSplitOffset
                let searchHi = min(span.end - 1, curStart + maxRegionFrames)
                var bestIdx = searchHi
                var bestRMS = Float.greatestFiniteMagnitude
                for f in searchLo...searchHi {
                    if rmsValues[f] < bestRMS {
                        bestRMS = rmsValues[f]
                        bestIdx = f
                    }
                }
                regions.append(Region(
                    startSample: curStart * frameSamples,
                    endSample: min(totalSamples, bestIdx * frameSamples)
                ))
                curStart = max(curStart + 1, bestIdx - 2) // 100 ms gentle overlap at forced split
            }
            regions.append(Region(
                startSample: curStart * frameSamples,
                endSample: min(totalSamples, span.end * frameSamples)
            ))
        }
        return regions
    }

    /// Computes RMS energy of a slice `[startSec, endSec]` inside 16 kHz `samples` (with ±100ms margin).
    static func segmentRMS(in samples: [Float], startSec: Double, endSec: Double) -> Float {
        guard !samples.isEmpty else { return 0 }
        let lo = max(0, Int((startSec - 0.10) * LiveAudioFeed.sampleRate))
        let hi = min(samples.count, Int((max(endSec, startSec + 0.15) + 0.10) * LiveAudioFeed.sampleRate))
        guard hi > lo else { return 0 }
        var rms: Float = 0
        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            vDSP_rmsqv(base.advanced(by: lo), 1, &rms, vDSP_Length(hi - lo))
        }
        return rms
    }

    private static func adaptiveThreshold(rmsValues: [Float], trackName: String) -> Float {
        let minFloor: Float = (trackName == "Call") ? 0.0012 : 0.0028
        let nonZero = rmsValues.filter { $0 > 1e-6 }.sorted()
        guard nonZero.count >= 4 else { return minFloor }
        let p15 = nonZero[Int(Double(nonZero.count - 1) * 0.15)]
        // Cap noise-floor adaptation at 0.015 so 100%-continuous loud speech is never thresholded out
        let noiseAdapted = min(Float(0.015), p15 * 2.5)
        return max(minFloor, noiseAdapted)
    }
}

/// Post-decode Whisper quality gate: strips phantom low-energy hallucinations, consecutive
/// repetition loops, internal phrase loops, and cross-track speaker-to-mic acoustic bleed.
enum TranscriptQualityFilter {
    struct ScoredPassage: Equatable, Sendable {
        let passage: Passage
        let rms: Float
        fileprivate let tokenHashes: [UInt64]

        init(passage: Passage, rms: Float) {
            self.passage = passage
            self.rms = rms
            self.tokenHashes = TranscriptQualityFilter.computeTokenHashes(passage.text)
        }

        private init(passage: Passage, rms: Float, tokenHashes: [UInt64]) {
            self.passage = passage
            self.rms = rms
            self.tokenHashes = tokenHashes
        }

        static func == (lhs: ScoredPassage, rhs: ScoredPassage) -> Bool {
            lhs.passage == rhs.passage && lhs.rms == rhs.rms
        }

        func withVolatile(_ volatile: Bool) -> ScoredPassage {
            guard passage.isVolatile != volatile else { return self }
            var copy = passage
            copy.isVolatile = volatile
            return ScoredPassage(passage: copy, rms: rms, tokenHashes: tokenHashes)
        }
    }

    private static let knownSilenceHallucinations: Set<String> = [
        "thank you for watching",
        "thanks for watching",
        "thank you",
        "thanks",
        "please subscribe",
        "subscribe",
        "you",
        "bye",
        "bye bye",
        "subtitles by the amara org community",
        "mbc news",
        "transcribed by https otter ai",
    ]

    static func normalize(_ text: String) -> String {
        let lowered = text.lowercased()
        let words = lowered.split { !$0.isLetter && !$0.isNumber }
        return words.joined(separator: " ")
    }

    static func tokenSimilarity(_ a: String, _ b: String) -> Double {
        if a == b {
            let hashes = computeTokenHashes(a)
            return hashes.isEmpty ? 0 : 1.0
        }
        return sortedHashJaccard(computeTokenHashes(a), computeTokenHashes(b))
    }

    fileprivate static func tokenSimilarity(_ a: ScoredPassage, _ b: ScoredPassage) -> Double {
        sortedHashJaccard(a.tokenHashes, b.tokenHashes)
    }

    /// Fast bounded Jaccard check with early exit as soon as mismatches exceed the similarity budget.
    fileprivate static func hasTokenSimilarity(
        _ a: ScoredPassage,
        _ b: ScoredPassage,
        atLeast minSimilarity: Double
    ) -> Bool {
        let hashesA = a.tokenHashes
        let hashesB = b.tokenHashes
        let countA = hashesA.count
        let countB = hashesB.count
        guard countA > 0, countB > 0 else { return false }

        // Since J = inter / (countA + countB - inter) >= s  <=>  misses <= (countA + countB)*(1 - s)/(1 + s)
        // where misses = (countA - inter) + (countB - inter) = symmetric difference size.
        let maxMisses = Int((Double(countA + countB) * (1.0 - minSimilarity) / (1.0 + minSimilarity)) + 1e-9)
        if abs(countA - countB) > maxMisses {
            return false
        }

        var i = 0
        var j = 0
        var intersection = 0
        var misses = 0
        while i < countA && j < countB {
            let ha = hashesA[i]
            let hb = hashesB[j]
            if ha == hb {
                intersection += 1
                i += 1
                j += 1
            } else if ha < hb {
                misses += 1
                if misses > maxMisses { return false }
                i += 1
            } else {
                misses += 1
                if misses > maxMisses { return false }
                j += 1
            }
        }
        misses += (countA - i) + (countB - j)
        guard misses <= maxMisses else { return false }
        let unionCount = countA + countB - intersection
        guard unionCount > 0 else { return false }
        return Double(intersection) >= minSimilarity * Double(unionCount)
    }

    /// Computes sorted unique 64-bit FNV-1a token hashes using a zero-String-allocation UTF-8 ASCII
    /// fast path with full Unicode fallback when non-ASCII bytes are present.
    fileprivate static func computeTokenHashes(_ text: String) -> [UInt64] {
        if let asciiResult = text.utf8.withContiguousStorageIfAvailable({ buf -> [UInt64]? in
            var hashes = [UInt64]()
            let fnvOffset: UInt64 = 14_695_981_039_346_656_037
            let fnvPrime: UInt64 = 1_099_511_628_211
            var currentHash = fnvOffset
            var inToken = false

            for i in 0..<buf.count {
                let b = buf[i]
                if b >= 0x80 {
                    return nil // Non-ASCII UTF-8 sequence -> use full Unicode path
                }
                let lower: UInt8
                if b >= 0x41 && b <= 0x5A {
                    lower = b | 0x20
                } else if (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39) {
                    lower = b
                } else {
                    if inToken {
                        hashes.append(currentHash)
                        currentHash = fnvOffset
                        inToken = false
                    }
                    continue
                }
                inToken = true
                currentHash ^= UInt64(lower)
                currentHash &*= fnvPrime
            }
            if inToken {
                hashes.append(currentHash)
            }
            return deduplicateSorted(&hashes)
        }), let unwrapped = asciiResult {
            return unwrapped
        }

        // Full Unicode path
        let norm = normalize(text)
        guard !norm.isEmpty else { return [] }
        let parts = norm.split(separator: " ")
        var hashes = [UInt64]()
        hashes.reserveCapacity(parts.count)
        for part in parts {
            var h: UInt64 = 14_695_981_039_346_656_037
            for b in part.utf8 {
                h ^= UInt64(b)
                h &*= 1_099_511_628_211
            }
            hashes.append(h)
        }
        return deduplicateSorted(&hashes)
    }

    private static func deduplicateSorted(_ hashes: inout [UInt64]) -> [UInt64] {
        guard hashes.count > 1 else { return hashes }
        hashes.sort()
        var writeIdx = 1
        for readIdx in 1..<hashes.count where hashes[readIdx] != hashes[writeIdx - 1] {
            hashes[writeIdx] = hashes[readIdx]
            writeIdx += 1
        }
        if writeIdx < hashes.count {
            hashes.removeSubrange(writeIdx..<hashes.count)
        }
        return hashes
    }

    private static func sortedHashJaccard(_ a: [UInt64], _ b: [UInt64]) -> Double {
        let countA = a.count
        let countB = b.count
        guard countA > 0, countB > 0 else { return 0 }

        let intersection: Int = a.withUnsafeBufferPointer { bufA in
            b.withUnsafeBufferPointer { bufB in
                guard let ptrA = bufA.baseAddress, let ptrB = bufB.baseAddress else { return 0 }
                var i = 0
                var j = 0
                var hits = 0
                while i < countA && j < countB {
                    let ha = ptrA[i]
                    let hb = ptrB[j]
                    if ha == hb {
                        hits += 1
                        i += 1
                        j += 1
                    } else if ha < hb {
                        i += 1
                    } else {
                        j += 1
                    }
                }
                return hits
            }
        }
        let unionCount = countA + countB - intersection
        guard unionCount > 0 else { return 0 }
        return Double(intersection) / Double(unionCount)
    }

    /// Detects pathological internal repetition inside a single segment (e.g., same 3+ word phrase 3× in a row).
    static func isInternalRepetitionLoop(_ text: String) -> Bool {
        let tokens = normalize(text).split(separator: " ")
        guard tokens.count >= 9 else { return false }
        for gram in 2...min(8, tokens.count / 3) {
            var repeats = 1
            var i = gram
            while i + gram <= tokens.count {
                if tokens[(i - gram)..<i].elementsEqual(tokens[i..<(i + gram)]) {
                    repeats += 1
                    if repeats >= 3 { return true }
                    i += gram
                } else {
                    repeats = 1
                    i += 1
                }
            }
        }
        return false
    }

    /// Filters a single track's scored passages: drops silence hallucinations & consecutive repetition loops.
    static func filterSingleTrack(_ input: [ScoredPassage], trackName: String) -> [ScoredPassage] {
        let minRMS: Float = (trackName == "Call") ? 0.0007 : 0.0014
        var kept = [ScoredPassage]()
        var lastRunTime: Double = -.infinity

        for item in input {
            let trimmed = item.passage.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.tokenHashes.isEmpty else { continue }

            // 1. Reject segments whose audio interval is pure silence
            guard item.rms >= minRMS else { continue }

            // 2. Reject known silence hallucination phrases when energy is weak
            if item.rms < 0.006 && knownSilenceHallucinations.contains(normalize(trimmed)) {
                continue
            }

            // 3. Reject internal runaway phrase loops
            if isInternalRepetitionLoop(trimmed) {
                continue
            }

            // 4. Collapse consecutive duplicate hallucination loops of any length (measured against
            //    the most recent occurrence in the run, not just the first!)
            if let prev = kept.last {
                let gapSinceRun = item.passage.seconds - lastRunTime
                let sim = tokenSimilarity(prev, item)
                if sim >= 0.85 && gapSinceRun < 10.0 {
                    lastRunTime = item.passage.seconds
                    // Keep whichever occurrence in the run had the strongest real speech energy
                    if item.rms > prev.rms * 1.25 {
                        kept[kept.count - 1] = item
                    }
                    continue
                }
            }

            kept.append(item)
            lastRunTime = item.passage.seconds
        }
        return kept
    }

    /// Merges `Microphone` and `Call` tracks, deduplicating speaker-to-mic acoustic bleed where
    /// both tracks captured the same sentence within ±1.8 seconds.
    static func mergeAndDeduplicateCrossTrack(
        mic: [ScoredPassage],
        call: [ScoredPassage]
    ) -> [Passage] {
        if mic.isEmpty && call.isEmpty { return [] }
        if mic.isEmpty {
            var out = call.map(\.passage)
            sortIfNeeded(&out)
            return out
        }
        if call.isEmpty {
            var out = mic.map(\.passage)
            sortIfNeeded(&out)
            return out
        }

        // Fast zero-Set-allocation bitmask path for live windows (<= 64 active items)
        if mic.count <= 64 && call.count <= 64 {
            var droppedMicMask: UInt64 = 0
            var droppedCallMask: UInt64 = 0

            for mIdx in 0..<mic.count {
                let mItem = mic[mIdx]
                for cIdx in 0..<call.count where (droppedCallMask & (UInt64(1) << cIdx)) == 0 {
                    let cItem = call[cIdx]
                    let dt = abs(mItem.passage.seconds - cItem.passage.seconds)
                    guard dt <= 1.8 else { continue }
                    guard hasTokenSimilarity(mItem, cItem, atLeast: 0.72) else { continue }

                    if cItem.rms * 1.35 >= mItem.rms {
                        droppedMicMask |= (UInt64(1) << mIdx)
                        break
                    } else {
                        droppedCallMask |= (UInt64(1) << cIdx)
                    }
                }
            }

            var merged = [Passage]()
            merged.reserveCapacity(mic.count + call.count)
            for i in 0..<mic.count where (droppedMicMask & (UInt64(1) << i)) == 0 {
                merged.append(mic[i].passage)
            }
            for i in 0..<call.count where (droppedCallMask & (UInt64(1) << i)) == 0 {
                merged.append(call[i].passage)
            }
            sortIfNeeded(&merged)
            return merged
        }

        var droppedMic = [Bool](repeating: false, count: mic.count)
        var droppedCall = [Bool](repeating: false, count: call.count)

        for mIdx in 0..<mic.count {
            let mItem = mic[mIdx]
            for cIdx in 0..<call.count where !droppedCall[cIdx] {
                let cItem = call[cIdx]
                let dt = abs(mItem.passage.seconds - cItem.passage.seconds)
                guard dt <= 1.8 else { continue }
                guard hasTokenSimilarity(mItem, cItem, atLeast: 0.72) else { continue }

                if cItem.rms * 1.35 >= mItem.rms {
                    droppedMic[mIdx] = true
                    break
                } else {
                    droppedCall[cIdx] = true
                }
            }
        }

        var merged = [Passage]()
        merged.reserveCapacity(mic.count + call.count)
        for i in 0..<mic.count where !droppedMic[i] {
            merged.append(mic[i].passage)
        }
        for i in 0..<call.count where !droppedCall[i] {
            merged.append(call[i].passage)
        }
        sortIfNeeded(&merged)
        return merged
    }

    fileprivate static func sortIfNeeded(_ passages: inout [Passage]) {
        let count = passages.count
        guard count > 1 else { return }
        if count <= 32 {
            // Zero-allocation in-place insertion sort for small live windows (avoids TimSort scratch malloc)
            for i in 1..<count {
                let key = passages[i]
                var j = i - 1
                while j >= 0 {
                    let cur = passages[j]
                    if key.seconds < cur.seconds || (key.seconds == cur.seconds && key.source < cur.source) {
                        passages[j + 1] = cur
                        j -= 1
                    } else {
                        break
                    }
                }
                if j + 1 != i {
                    passages[j + 1] = key
                }
            }
            return
        }

        var alreadySorted = true
        for i in 1..<count {
            let prev = passages[i - 1]
            let cur = passages[i]
            if cur.seconds < prev.seconds || (cur.seconds == prev.seconds && cur.source < prev.source) {
                alreadySorted = false
                break
            }
        }
        if !alreadySorted {
            passages.sort { lhs, rhs in
                if lhs.seconds != rhs.seconds { return lhs.seconds < rhs.seconds }
                return lhs.source < rhs.source
            }
        }
    }
}

/// Incremental $O(1)$-per-tick cross-track windowing state machine for `LiveWhisper`.
///
/// Freezes confirmed passages older than `minCommittedHead - 6.0` seconds once into `frozenMerged`,
/// so per-tick cross-track bleed deduplication only touches the active `<= 6s` tail + volatile drafts.
struct IncrementalTranscriptWindow: Sendable {
    static let bleedHorizonSec: Double = 6.0

    private(set) var frozenMerged: [Passage] = []
    private(set) var frozenBeforeSec: Double = 0
    private(set) var micCommitted: [TranscriptQualityFilter.ScoredPassage] = []
    private(set) var callCommitted: [TranscriptQualityFilter.ScoredPassage] = []
    private(set) var micDrafts: [TranscriptQualityFilter.ScoredPassage] = []
    private(set) var callDrafts: [TranscriptQualityFilter.ScoredPassage] = []

    private var lastMicCommitted: TranscriptQualityFilter.ScoredPassage?
    private var lastCallCommitted: TranscriptQualityFilter.ScoredPassage?

    func drafts(for track: String) -> [TranscriptQualityFilter.ScoredPassage] {
        track == "Call" ? callDrafts : micDrafts
    }

    func activeCommitted(for track: String) -> [TranscriptQualityFilter.ScoredPassage] {
        track == "Call" ? callCommitted : micCommitted
    }

    mutating func appendCommitted(_ item: TranscriptQualityFilter.ScoredPassage, track: String) {
        let confirmed = item.withVolatile(false)
        if track == "Call" {
            if let last = lastCallCommitted,
               confirmed.passage.seconds - last.passage.seconds < 8.0,
               TranscriptQualityFilter.hasTokenSimilarity(last, confirmed, atLeast: 0.85) {
                return
            }
            callCommitted.append(confirmed)
            lastCallCommitted = confirmed
        } else {
            if let last = lastMicCommitted,
               confirmed.passage.seconds - last.passage.seconds < 8.0,
               TranscriptQualityFilter.hasTokenSimilarity(last, confirmed, atLeast: 0.85) {
                return
            }
            micCommitted.append(confirmed)
            lastMicCommitted = confirmed
        }
    }

    mutating func appendCommitted(_ items: [TranscriptQualityFilter.ScoredPassage], track: String) {
        for raw in items {
            appendCommitted(raw, track: track)
        }
    }

    mutating func setDraft(_ item: TranscriptQualityFilter.ScoredPassage?, track: String) {
        if let item {
            let v = item.withVolatile(true)
            if track == "Call" {
                if callDrafts.count == 1 {
                    callDrafts[0] = v
                } else {
                    callDrafts.removeAll(keepingCapacity: true)
                    callDrafts.append(v)
                }
            } else {
                if micDrafts.count == 1 {
                    micDrafts[0] = v
                } else {
                    micDrafts.removeAll(keepingCapacity: true)
                    micDrafts.append(v)
                }
            }
        } else {
            if track == "Call" {
                if !callDrafts.isEmpty { callDrafts.removeAll(keepingCapacity: true) }
            } else {
                if !micDrafts.isEmpty { micDrafts.removeAll(keepingCapacity: true) }
            }
        }
    }

    mutating func setDrafts(_ items: [TranscriptQualityFilter.ScoredPassage], track: String) {
        if items.isEmpty {
            setDraft(nil, track: track)
            return
        }
        if items.count == 1 {
            setDraft(items[0], track: track)
            return
        }
        let volatileItems = items.map { $0.withVolatile(true) }
        if track == "Call" {
            callDrafts = volatileItems
        } else {
            micDrafts = volatileItems
        }
    }

    /// Freezes committed passages older than `minCommittedHead - 6.0` into `frozenMerged` once and
    /// evicts them from the active tail buffers.
    mutating func freeze(minCommittedHead: Double) {
        let cutoff = minCommittedHead - Self.bleedHorizonSec
        // Batch freeze in >= 4.0s watermark increments for amortized O(1) compaction
        guard cutoff - frozenBeforeSec >= 4.0 else { return }
        frozenBeforeSec = cutoff

        let micCount = micCommitted.count
        let callCount = callCommitted.count
        let hasEligibleMic = micCount > 0 && micCommitted[0].passage.seconds < cutoff
        let hasEligibleCall = callCount > 0 && callCommitted[0].passage.seconds < cutoff
        guard hasEligibleMic || hasEligibleCall else { return }

        if micCount == 0 {
            var splitIdx = 0
            while splitIdx < callCount && callCommitted[splitIdx].passage.seconds < cutoff {
                frozenMerged.append(callCommitted[splitIdx].passage)
                splitIdx += 1
            }
            if splitIdx > 0 {
                callCommitted.removeFirst(splitIdx)
            }
            return
        }

        if callCount == 0 {
            var splitIdx = 0
            while splitIdx < micCount && micCommitted[splitIdx].passage.seconds < cutoff {
                frozenMerged.append(micCommitted[splitIdx].passage)
                splitIdx += 1
            }
            if splitIdx > 0 {
                micCommitted.removeFirst(splitIdx)
            }
            return
        }

        // Zero-allocation 64-bit bitmask path for live active tail (<= 64 items per track)
        if micCount <= 64 && callCount <= 64 {
            var droppedMicMask: UInt64 = 0
            var droppedCallMask: UInt64 = 0
            var defeatedCallMask: UInt64 = 0
            var defeatedMicMask: UInt64 = 0

            for mIdx in 0..<micCount {
                let mItem = micCommitted[mIdx]
                for cIdx in 0..<callCount where (droppedCallMask & (UInt64(1) << cIdx)) == 0 {
                    let cItem = callCommitted[cIdx]
                    let dt = abs(mItem.passage.seconds - cItem.passage.seconds)
                    guard dt <= 1.8 else { continue }
                    guard TranscriptQualityFilter.hasTokenSimilarity(mItem, cItem, atLeast: 0.72) else { continue }

                    if cItem.rms * 1.35 >= mItem.rms {
                        droppedMicMask |= (UInt64(1) << mIdx)
                        if cItem.passage.seconds < cutoff {
                            defeatedMicMask |= (UInt64(1) << mIdx)
                        }
                        break
                    } else {
                        let bit = UInt64(1) << cIdx
                        droppedCallMask |= bit
                        if mItem.passage.seconds < cutoff {
                            defeatedCallMask |= bit
                        }
                    }
                }
            }

            let frozenStartIdx = frozenMerged.count
            for i in 0..<micCount where micCommitted[i].passage.seconds < cutoff && (droppedMicMask & (UInt64(1) << i)) == 0 {
                frozenMerged.append(micCommitted[i].passage)
            }
            for i in 0..<callCount where callCommitted[i].passage.seconds < cutoff && (droppedCallMask & (UInt64(1) << i)) == 0 {
                frozenMerged.append(callCommitted[i].passage)
            }
            finalizeFrozenSort(from: frozenStartIdx)

            var micWrite = 0
            for idx in 0..<micCount {
                if micCommitted[idx].passage.seconds >= cutoff && (defeatedMicMask & (UInt64(1) << idx)) == 0 {
                    if micWrite != idx { micCommitted[micWrite] = micCommitted[idx] }
                    micWrite += 1
                }
            }
            if micWrite < micCount {
                micCommitted.removeSubrange(micWrite..<micCount)
            }

            var callWrite = 0
            for idx in 0..<callCount {
                if callCommitted[idx].passage.seconds >= cutoff && (defeatedCallMask & (UInt64(1) << idx)) == 0 {
                    if callWrite != idx { callCommitted[callWrite] = callCommitted[idx] }
                    callWrite += 1
                }
            }
            if callWrite < callCount {
                callCommitted.removeSubrange(callWrite..<callCount)
            }
            return
        }

        var droppedMic = [Bool](repeating: false, count: micCount)
        var droppedCall = [Bool](repeating: false, count: callCount)
        var defeatedCallByFrozenMic = [Bool](repeating: false, count: callCount)
        var defeatedMicByFrozenCall = [Bool](repeating: false, count: micCount)

        for mIdx in 0..<micCount {
            let mItem = micCommitted[mIdx]
            for cIdx in 0..<callCount where !droppedCall[cIdx] {
                let cItem = callCommitted[cIdx]
                let dt = abs(mItem.passage.seconds - cItem.passage.seconds)
                guard dt <= 1.8 else { continue }
                guard TranscriptQualityFilter.tokenSimilarity(mItem, cItem) >= 0.72 else { continue }

                if cItem.rms * 1.35 >= mItem.rms {
                    droppedMic[mIdx] = true
                    if cItem.passage.seconds < cutoff {
                        defeatedMicByFrozenCall[mIdx] = true
                    }
                    break
                } else {
                    droppedCall[cIdx] = true
                    if mItem.passage.seconds < cutoff {
                        defeatedCallByFrozenMic[cIdx] = true
                    }
                }
            }
        }

        let frozenStartIdx = frozenMerged.count
        for i in 0..<micCount where micCommitted[i].passage.seconds < cutoff && !droppedMic[i] {
            frozenMerged.append(micCommitted[i].passage)
        }
        for i in 0..<callCount where callCommitted[i].passage.seconds < cutoff && !droppedCall[i] {
            frozenMerged.append(callCommitted[i].passage)
        }
        finalizeFrozenSort(from: frozenStartIdx)

        var micWrite = 0
        for idx in 0..<micCount {
            if micCommitted[idx].passage.seconds >= cutoff && !defeatedMicByFrozenCall[idx] {
                if micWrite != idx { micCommitted[micWrite] = micCommitted[idx] }
                micWrite += 1
            }
        }
        if micWrite < micCount {
            micCommitted.removeSubrange(micWrite..<micCount)
        }

        var callWrite = 0
        for idx in 0..<callCount {
            if callCommitted[idx].passage.seconds >= cutoff && !defeatedCallByFrozenMic[idx] {
                if callWrite != idx { callCommitted[callWrite] = callCommitted[idx] }
                callWrite += 1
            }
        }
        if callWrite < callCount {
            callCommitted.removeSubrange(callWrite..<callCount)
        }
    }

    private mutating func finalizeFrozenSort(from frozenStartIdx: Int) {
        let addedCount = frozenMerged.count - frozenStartIdx
        if addedCount > 1 {
            frozenMerged[frozenStartIdx..<frozenMerged.count].sort { lhs, rhs in
                if lhs.seconds != rhs.seconds { return lhs.seconds < rhs.seconds }
                return lhs.source < rhs.source
            }
        }
        if frozenStartIdx > 0 && addedCount > 0 {
            let prevLast = frozenMerged[frozenStartIdx - 1]
            let newFirst = frozenMerged[frozenStartIdx]
            if newFirst.seconds < prevLast.seconds || (newFirst.seconds == prevLast.seconds && newFirst.source < prevLast.source) {
                TranscriptQualityFilter.sortIfNeeded(&frozenMerged)
            }
        }
    }

    /// Deduplicates only the active `<= 6s` committed tail plus current volatile drafts in $O(1)$ time.
    func activeTailPassages() -> [Passage] {
        let micCommCount = micCommitted.count
        let callCommCount = callCommitted.count
        let micTotal = micCommCount + micDrafts.count
        let callTotal = callCommCount + callDrafts.count
        if micTotal == 0 && callTotal == 0 { return [] }

        if micTotal <= 64 && callTotal <= 64 {
            var droppedMicMask: UInt64 = 0
            var droppedCallMask: UInt64 = 0
            if micTotal > 0 && callTotal > 0 {
                for mIdx in 0..<micTotal {
                    let mItem = mIdx < micCommCount ? micCommitted[mIdx] : micDrafts[mIdx - micCommCount]
                    let mSec = mItem.passage.seconds
                    for cIdx in 0..<callTotal where (droppedCallMask & (UInt64(1) << cIdx)) == 0 {
                        let cItem = cIdx < callCommCount ? callCommitted[cIdx] : callDrafts[cIdx - callCommCount]
                        let dt = abs(mSec - cItem.passage.seconds)
                        guard dt <= 1.8 else { continue }
                        guard TranscriptQualityFilter.hasTokenSimilarity(mItem, cItem, atLeast: 0.72) else { continue }
                        if cItem.rms * 1.35 >= mItem.rms {
                            droppedMicMask |= (UInt64(1) << mIdx)
                            break
                        } else {
                            droppedCallMask |= (UInt64(1) << cIdx)
                        }
                    }
                }
            }

            var merged = [Passage]()
            merged.reserveCapacity(micTotal + callTotal)
            for i in 0..<micCommCount where (droppedMicMask & (UInt64(1) << i)) == 0 {
                merged.append(micCommitted[i].passage)
            }
            for i in 0..<micDrafts.count where (droppedMicMask & (UInt64(1) << (micCommCount + i))) == 0 {
                merged.append(micDrafts[i].passage)
            }
            for i in 0..<callCommCount where (droppedCallMask & (UInt64(1) << i)) == 0 {
                merged.append(callCommitted[i].passage)
            }
            for i in 0..<callDrafts.count where (droppedCallMask & (UInt64(1) << (callCommCount + i))) == 0 {
                merged.append(callDrafts[i].passage)
            }
            TranscriptQualityFilter.sortIfNeeded(&merged)
            return merged
        }

        let micAll = micDrafts.isEmpty ? micCommitted : (micCommitted + micDrafts)
        let callAll = callDrafts.isEmpty ? callCommitted : (callCommitted + callDrafts)
        return TranscriptQualityFilter.mergeAndDeduplicateCrossTrack(mic: micAll, call: callAll)
    }

    /// Full chronological snapshot combining `frozenMerged` with the active tail.
    func allPassages() -> [Passage] {
        let tail = activeTailPassages()
        guard !frozenMerged.isEmpty else { return tail }
        guard !tail.isEmpty else { return frozenMerged }

        var combined = frozenMerged
        combined.reserveCapacity(frozenMerged.count + tail.count)
        combined.append(contentsOf: tail)
        if let lastFrozen = frozenMerged.last, let firstTail = tail.first,
           (firstTail.seconds < lastFrozen.seconds || (firstTail.seconds == lastFrozen.seconds && firstTail.source < lastFrozen.source)) {
            TranscriptQualityFilter.sortIfNeeded(&combined)
        }
        return combined
    }
}

/// Streaming local `whisper.cpp` (Metal) live transcriber.
///
/// Consumes 16 kHz mono PCM directly from `Recorder.liveFeed` in memory with VAD gating,
/// isolated per-track context (`no_context = true`), confirmed vs. volatile tail distinction,
/// bounded fall-behind recovery, and $O(1)$ incremental cross-track bleed deduplication.
actor LiveWhisper {
    typealias DecodeHandler = @Sendable (_ model: URL, _ samples: [Float], _ prompt: String) async throws -> [WhisperEngine.RawSegment]

    static let maxFallBehindSeconds: Double = 24.0
    static let catchUpTargetSeconds: Double = 12.0

    private struct TrackState {
        var cursor: Int64 = 0
        var lastProcessedLength: Int64 = 0
        var contextTail: String = ""
    }

    private var tracks: [String: TrackState] = [:]
    private var window = IncrementalTranscriptWindow()
    private let model: URL
    private let feed: LiveAudioFeed
    private let initialPrompt: String
    private let timeOffsetSeconds: Double
    private let decoder: DecodeHandler

    init(
        model: URL,
        feed: LiveAudioFeed,
        initialPrompt: String = "",
        timeOffsetSeconds: Double = 0,
        decoder: @escaping DecodeHandler = { model, samples, prompt in
            try await WhisperEngine.shared.decode(model: model, samples: samples, prompt: prompt)
        }
    ) {
        self.model = model
        self.feed = feed
        self.initialPrompt = initialPrompt
        self.timeOffsetSeconds = max(0, timeOffsetSeconds)
        self.decoder = decoder
    }

    func warmUp() async throws {
        try await WhisperEngine.shared.warmUp(model: model)
    }

    func read() async throws -> [Passage]? {
        var changed = false
        let rate = LiveAudioFeed.sampleRate

        for name in ["Microphone", "Call"] {
            try Task.checkCancellation()
            var state = tracks[name] ?? TrackState()

            let totalFrames = feed.totalFrames(for: name)
            if totalFrames - state.cursor > Int64(rate * Self.maxFallBehindSeconds) {
                let previousCursor = state.cursor
                state.cursor = totalFrames - Int64(rate * Self.catchUpTargetSeconds)
                state.lastProcessedLength = min(state.lastProcessedLength, state.cursor)
                let hadDrafts = !window.drafts(for: name).isEmpty
                window.setDrafts([], track: name)
                feed.trim(track: name, beforeFrame: state.cursor)
                tracks[name] = state
                if hadDrafts {
                    changed = true
                }
                let skippedSec = Double(state.cursor - previousCursor) / rate
                AppLog.whisper.warning(
                    "LiveWhisper fell behind on \(name, privacy: .public); skipped \(skippedSec, format: .fixed(precision: 2), privacy: .public)s live draft span to catch up (disk audio intact)"
                )
            }

            let windowFrames = totalFrames - state.cursor
            let newSinceLast = totalFrames - state.lastProcessedLength

            guard windowFrames >= Int64(rate * 1.25),
                  newSinceLast >= Int64(rate * 0.75) else {
                continue
            }
            let maxFrames = Int(min(windowFrames, Int64(rate * 20.0)))
            guard let slice = feed.readSlice(track: name, fromFrame: state.cursor, maxFrames: maxFrames),
                  !slice.samples.isEmpty else {
                continue
            }
            state.cursor = slice.startFrame
            let windowStartSec = timeOffsetSeconds + Double(slice.startFrame) / rate
            let samples = slice.samples
            let processedEndFrame = slice.startFrame + Int64(slice.samples.count)

            let nSamples = samples.count
            guard nSamples > 0 else { continue }
            state.lastProcessedLength = processedEndFrame

            // Require real sustained speech energy (not a single click or silence) before invoking Whisper
            if !SpeechActivityDetector.hasActiveSpeech(in: samples, trackName: name) {
                if window.drafts(for: name).isEmpty {
                    state.cursor = processedEndFrame
                    feed.trim(track: name, beforeFrame: state.cursor)
                }
                tracks[name] = state
                continue
            }

            // Adaptive trailing pause detection
            var windowRMS: Float = 0
            var tailRMS: Float = 0
            let tailCount = min(nSamples, Int(rate * 0.65))
            samples.withUnsafeBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                vDSP_rmsqv(ptr, 1, &windowRMS, vDSP_Length(nSamples))
                vDSP_rmsqv(ptr.advanced(by: nSamples - tailCount), 1, &tailRMS, vDSP_Length(tailCount))
            }
            let pauseThreshold = max(Float(0.0035), min(Float(0.012), windowRMS * 0.25))
            let pausedAtTail = tailRMS < pauseThreshold

            let combinedPrompt = VocabularyPromptBuilder.combineLivePrompt(
                initialPrompt: initialPrompt,
                contextTail: state.contextTail
            )
            let rawSegments = try await decoder(model, samples, combinedPrompt)

            let scoredRaw = rawSegments.map { seg in
                let rms = SpeechActivityDetector.segmentRMS(in: samples, startSec: seg.startSec, endSec: seg.endSec)
                return TranscriptQualityFilter.ScoredPassage(
                    passage: Passage(
                        source: name,
                        seconds: windowStartSec + seg.startSec,
                        endSeconds: windowStartSec + seg.endSec,
                        text: seg.text,
                        isVolatile: false
                    ),
                    rms: rms
                )
            }

            // Apply single-track quality + repetition filter to this window's segments
            let decodedPassages = TranscriptQualityFilter.filterSingleTrack(scoredRaw, trackName: name)
            let windowSeconds = Double(nSamples) / rate

            if pausedAtTail && windowSeconds >= 2.0 {
                if !decodedPassages.isEmpty {
                    window.appendCommitted(decodedPassages, track: name)
                    state.contextTail = Self.appendContext(state.contextTail, texts: decodedPassages.map(\.passage.text))
                }
                window.setDrafts([], track: name)
                state.cursor = processedEndFrame
                feed.trim(track: name, beforeFrame: state.cursor)
            } else if windowSeconds >= 11.0 && decodedPassages.count >= 2 {
                let finalized = Array(decodedPassages.dropLast())
                let tailSegment = decodedPassages[decodedPassages.count - 1]
                window.appendCommitted(finalized, track: name)
                state.contextTail = Self.appendContext(state.contextTail, texts: finalized.map(\.passage.text))
                window.setDrafts([tailSegment], track: name)
                let localStartSec = max(0, tailSegment.passage.seconds - windowStartSec)
                let advanceFrames = Int64(localStartSec * rate)
                if advanceFrames > 0 {
                    state.cursor += advanceFrames
                    feed.trim(track: name, beforeFrame: state.cursor)
                }
            } else if windowSeconds >= 18.0 {
                if !decodedPassages.isEmpty {
                    window.appendCommitted(decodedPassages, track: name)
                    state.contextTail = Self.appendContext(state.contextTail, texts: decodedPassages.map(\.passage.text))
                }
                window.setDrafts([], track: name)
                state.cursor = processedEndFrame
                feed.trim(track: name, beforeFrame: state.cursor)
            } else {
                window.setDrafts(decodedPassages, track: name)
            }

            tracks[name] = state
            changed = true
        }

        freezeCompletedTail()
        guard changed else { return nil }
        return window.allPassages()
    }

    func cursorFrame(for track: String) -> Int64 {
        tracks[track]?.cursor ?? 0
    }

    private func freezeCompletedTail() {
        let rate = LiveAudioFeed.sampleRate
        let micTotal = feed.totalFrames(for: "Microphone")
        let callTotal = feed.totalFrames(for: "Call")
        let maxTotal = max(micTotal, callTotal)
        let horizonFrames = Int64(rate * IncrementalTranscriptWindow.bleedHorizonSec)

        var heads = [Double]()
        for trackName in ["Microphone", "Call"] {
            let trackTotal = (trackName == "Call") ? callTotal : micTotal
            let cursorSec = timeOffsetSeconds + Double(tracks[trackName]?.cursor ?? 0) / rate
            let trackDrafts = window.drafts(for: trackName)
            if let firstDraft = trackDrafts.first {
                heads.append(min(cursorSec, firstDraft.passage.seconds))
            } else if trackTotal > 0 && (maxTotal - trackTotal) <= horizonFrames {
                heads.append(cursorSec)
            }
        }
        if let minCommittedHead = heads.min() {
            window.freeze(minCommittedHead: minCommittedHead)
        }
    }

    private static func appendContext(_ existing: String, texts: [String]) -> String {
        let joined = ([existing] + texts).filter { !$0.isEmpty }.joined(separator: " ")
        return String(joined.suffix(120))
    }
}
