@preconcurrency import AVFoundation
import Foundation
import Observation

/// Isolated `@Observable` audio player owning synchronized multi-track full-meeting playback,
/// interactive waveform scrubbing, playback speed, and timestamped passage tracking.
@MainActor
@Observable
final class AudioPlayerController {
    static let barCount = 56
    static let playbackRates: [Float] = [1.0, 1.25, 1.5, 2.0, 0.75]

    private(set) var playing = false
    private(set) var playingPassageID: String?
    private(set) var loadedFolder: URL?
    private(set) var duration: TimeInterval = 0
    private(set) var currentTime: TimeInterval = 0
    private(set) var playbackRate: Float = 1.0
    private(set) var waveform: [Float] = []
    private(set) var hasAudioLoaded = false

    @ObservationIgnored private var trackPlayers: [(track: String, player: AVAudioPlayer)] = []
    @ObservationIgnored private var primaryPlayerID: ObjectIdentifier?
    @ObservationIgnored private var playerDelegate: PlaybackWatcher?
    @ObservationIgnored private var playbackTimer: Task<Void, Never>?
    @ObservationIgnored private var waveformTask: Task<Void, Never>?
    @ObservationIgnored private var waveformCache: [URL: (duration: TimeInterval, bars: [Float])] = [:]
    @ObservationIgnored private var stopAtTime: Double?
    @ObservationIgnored private var citationTrackFilter: String?
    @ObservationIgnored private var activePassages: [Passage] = []

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, currentTime / duration))
    }

    var playbackRateLabel: String {
        if abs(playbackRate - 1.0) < 0.01 { return "1x" }
        if abs(playbackRate - 2.0) < 0.01 { return "2x" }
        if abs(playbackRate - 1.5) < 0.01 { return "1.5x" }
        if abs(playbackRate - 1.25) < 0.01 { return "1.25x" }
        if abs(playbackRate - 0.75) < 0.01 { return "0.75x" }
        return String(format: "%.3gx", playbackRate)
    }

    var formattedCurrentTime: String {
        Self.formatTime(currentTime)
    }

    var formattedDuration: String {
        Self.formatTime(duration)
    }

    static func formatTime(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.rounded(.down)))
        let h = clamped / 3600
        let m = (clamped % 3600) / 60
        let s = clamped % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    // MARK: - Folder Preparation & Waveform Extraction

    /// Prepares audio metadata and extracts a lightweight amplitude waveform asynchronously for `folder`.
    func prepare(folder: URL?, forceReload: Bool = false) {
        let normalized = folder?.resolvingSymlinksInPath().standardizedFileURL
        if !forceReload, normalized == loadedFolder, hasAudioLoaded {
            return
        }

        stop()
        waveformTask?.cancel()
        waveformTask = nil

        loadedFolder = normalized
        duration = 0
        currentTime = 0
        waveform = []
        hasAudioLoaded = false

        guard let targetFolder = normalized else { return }
        if forceReload {
            waveformCache.removeValue(forKey: targetFolder)
        }

        let urls = Self.trackURLs(in: targetFolder).map(\.url)
        guard !urls.isEmpty else { return }

        if let cached = waveformCache[targetFolder], cached.duration > 0 {
            duration = cached.duration
            waveform = cached.bars
            hasAudioLoaded = true
            return
        }

        let barsCount = Self.barCount
        waveformTask = Task.detached(priority: .userInitiated) {
            let extracted = Self.extractWaveform(from: urls, barCount: barsCount)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.loadedFolder == targetFolder else { return }
                if extracted.duration > 0 {
                    self.waveformCache[targetFolder] = extracted
                    self.duration = extracted.duration
                    self.waveform = extracted.bars
                    self.hasAudioLoaded = true
                }
            }
        }
    }

    // MARK: - Full-Meeting Playback Controls

    /// Toggles full-meeting synchronized play/pause for `folder` (mixes Microphone + Call tracks when both exist).
    @discardableResult
    func togglePlayPause(in folder: URL?, passages: [Passage]) -> String? {
        guard let folder else { return nil }
        let normalized = folder.resolvingSymlinksInPath().standardizedFileURL
        activePassages = passages

        if playing {
            pause()
            return nil
        }

        // Resume existing loaded players if they belong to this folder and were paused mid-meeting
        if loadedFolder == normalized, !trackPlayers.isEmpty, citationTrackFilter == nil {
            let resumeTime = (duration > 0 && currentTime >= duration - 0.15) ? 0 : currentTime
            return startLoadedPlayers(at: resumeTime, stopAt: nil, trackFilter: nil, passages: passages)
        }

        let startAt = (loadedFolder == normalized && duration > 0 && currentTime < duration - 0.15) ? currentTime : 0
        return startFullMeeting(in: normalized, at: startAt, passages: passages)
    }

    /// Pauses active playback while preserving `currentTime` and loaded players for instant resume.
    func pause() {
        if let primary = primaryPlayer {
            currentTime = min(max(0, primary.currentTime), max(duration, primary.duration))
        }
        playbackTimer?.cancel()
        playbackTimer = nil
        for item in trackPlayers {
            item.player.pause()
        }
        if playing { playing = false }
    }

    /// Seeks playback (whether playing or paused) to `time` seconds inside the meeting.
    func seek(to time: TimeInterval, in folder: URL?, passages: [Passage]) {
        let maxDur = duration
        let clamped = maxDur > 0 ? min(max(0, time), maxDur) : max(0, time)
        currentTime = clamped
        activePassages = passages

        if let match = Self.activePassage(at: clamped, in: passages, trackFilter: citationTrackFilter) {
            playingPassageID = match.id
        } else if !playing {
            playingPassageID = nil
        }

        guard let folder else { return }
        let normalized = folder.resolvingSymlinksInPath().standardizedFileURL

        if playing {
            if loadedFolder == normalized, !trackPlayers.isEmpty {
                _ = startLoadedPlayers(at: clamped, stopAt: nil, trackFilter: nil, passages: passages)
            } else {
                _ = startFullMeeting(in: normalized, at: clamped, passages: passages)
            }
        } else if loadedFolder == normalized, !trackPlayers.isEmpty {
            for item in trackPlayers {
                if clamped < item.player.duration - 0.05 {
                    item.player.currentTime = clamped
                }
            }
        }
    }

    /// Skips forward or backward by `delta` seconds.
    func skip(by delta: TimeInterval, in folder: URL?, passages: [Passage]) {
        seek(to: currentTime + delta, in: folder, passages: passages)
    }

    /// Cycles playback speed across 1x → 1.25x → 1.5x → 2x → 0.75x → 1x.
    func cyclePlaybackRate() {
        let nextIndex: Int
        if let currentIdx = Self.playbackRates.firstIndex(where: { abs($0 - playbackRate) < 0.01 }) {
            nextIndex = (currentIdx + 1) % Self.playbackRates.count
        } else {
            nextIndex = 0
        }
        setPlaybackRate(Self.playbackRates[nextIndex])
    }

    func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        guard !trackPlayers.isEmpty else { return }
        if playing {
            let now = primaryPlayer?.currentTime ?? currentTime
            _ = startLoadedPlayers(at: now, stopAt: stopAtTime, trackFilter: citationTrackFilter, passages: activePassages)
        } else {
            for item in trackPlayers {
                item.player.enableRate = true
                item.player.rate = rate
            }
        }
    }

    /// Starts full-meeting continuous dual-track playback beginning at `passage.seconds`.
    @discardableResult
    func playFromPassage(_ passage: Passage, in folder: URL?, passages: [Passage]) -> String? {
        guard let folder else { return nil }
        let normalized = folder.resolvingSymlinksInPath().standardizedFileURL
        let safeStart = max(0, passage.seconds - 0.10)
        return startFullMeeting(in: normalized, at: safeStart, passages: passages, initialPassageID: passage.id)
    }

    /// Plays `passage` from its track inside `folder`, respecting the user's `PlaybackMode` setting
    /// while keeping the meeting timeline and waveform pill live-synchronized.
    @discardableResult
    func play(_ passage: Passage, in folder: URL?, passages: [Passage]) -> String? {
        guard let folder else { return nil }
        let normalized = folder.resolvingSymlinksInPath().standardizedFileURL
        let mode = PlaybackMode(rawValue: UserDefaults.standard.string(forKey: "playbackMode") ?? "") ?? .exact

        if mode == .continuous {
            return playFromPassage(passage, in: normalized, passages: passages)
        }

        guard let url = WhisperTranscriptionService.shared.audioURL(in: normalized, track: passage.source) else {
            return "Audio track \(passage.source) is not available for this note."
        }

        stopPlaybackOnly()
        loadedFolder = normalized
        activePassages = passages

        do {
            let audio = try AVAudioPlayer(contentsOf: url)
            guard audio.duration > 0.05 else {
                return "The \(passage.source) audio track is empty."
            }
            audio.enableRate = true
            audio.rate = playbackRate
            audio.volume = 1.0

            let watcher = PlaybackWatcher { [weak self] finishedID in
                Task { @MainActor [weak self] in
                    guard let self, self.primaryPlayerID == finishedID else { return }
                    self.stopPlaybackOnly()
                }
            }
            audio.delegate = watcher
            _ = audio.prepareToPlay()

            let safeStart = min(max(0, passage.seconds - 0.12), max(0, audio.duration - 0.25))
            let stopAt: Double?
            switch mode {
            case .exact:
                if let exactEnd = passage.endSeconds, exactEnd > passage.seconds {
                    stopAt = min(audio.duration, max(exactEnd + 0.25, passage.seconds + 1.2))
                } else if let next = passages.first(where: { $0.source == passage.source && $0.seconds > passage.seconds }) {
                    stopAt = min(audio.duration, max(next.seconds, passage.seconds + 1.2))
                } else {
                    stopAt = nil
                }
            case .tenSeconds:
                stopAt = min(audio.duration, safeStart + 10)
            case .fifteenSeconds:
                stopAt = min(audio.duration, safeStart + 15)
            case .continuous:
                stopAt = nil
            }

            if duration <= 0 {
                duration = audio.duration
                hasAudioLoaded = true
            }
            trackPlayers = [(passage.source, audio)]
            primaryPlayerID = ObjectIdentifier(audio)
            playerDelegate = watcher

            return startLoadedPlayers(
                at: safeStart,
                stopAt: stopAt,
                trackFilter: passage.source,
                passages: passages,
                initialPassageID: passage.id
            )
        } catch {
            return "Playback failed: \(error.localizedDescription)"
        }
    }

    /// Stops playback and resets playhead state (keeps loaded waveform metadata if same folder).
    func stop() {
        stopPlaybackOnly()
        currentTime = 0
    }

    // MARK: - Internal Multi-Track Sync

    private var primaryPlayer: AVAudioPlayer? {
        guard let id = primaryPlayerID else { return trackPlayers.first?.player }
        return trackPlayers.first(where: { ObjectIdentifier($0.player) == id })?.player ?? trackPlayers.first?.player
    }

    private func stopPlaybackOnly() {
        playbackTimer?.cancel()
        playbackTimer = nil
        for item in trackPlayers {
            item.player.stop()
        }
        trackPlayers.removeAll()
        primaryPlayerID = nil
        playerDelegate = nil
        stopAtTime = nil
        citationTrackFilter = nil
        if playing { playing = false }
        if playingPassageID != nil { playingPassageID = nil }
    }

    @discardableResult
    private func startFullMeeting(
        in folder: URL,
        at startTime: TimeInterval,
        passages: [Passage],
        initialPassageID: String? = nil
    ) -> String? {
        let trackList = Self.trackURLs(in: folder)
        guard !trackList.isEmpty else {
            return "No audio recording is available for this note."
        }

        stopPlaybackOnly()
        loadedFolder = folder
        activePassages = passages

        var created: [(track: String, player: AVAudioPlayer)] = []
        for entry in trackList {
            if let player = try? AVAudioPlayer(contentsOf: entry.url), player.duration > 0.05 {
                player.enableRate = true
                player.rate = playbackRate
                player.volume = 1.0
                _ = player.prepareToPlay()
                created.append((entry.track, player))
            }
        }

        guard !created.isEmpty else {
            return "The meeting audio recording is empty."
        }

        // Attach completion delegate to the longest track so shorter tracks never prematurely end playback.
        guard let longest = created.max(by: { $0.player.duration < $1.player.duration }) else {
            return "The meeting audio recording is empty."
        }
        let maxDuration = longest.player.duration
        duration = max(duration, maxDuration)
        hasAudioLoaded = true

        let watcher = PlaybackWatcher { [weak self] finishedID in
            Task { @MainActor [weak self] in
                guard let self, self.primaryPlayerID == finishedID else { return }
                self.finishNaturally()
            }
        }
        longest.player.delegate = watcher
        trackPlayers = created
        primaryPlayerID = ObjectIdentifier(longest.player)
        playerDelegate = watcher

        return startLoadedPlayers(
            at: startTime,
            stopAt: nil,
            trackFilter: nil,
            passages: passages,
            initialPassageID: initialPassageID
        )
    }

    @discardableResult
    private func startLoadedPlayers(
        at targetTime: TimeInterval,
        stopAt: Double?,
        trackFilter: String?,
        passages: [Passage],
        initialPassageID: String? = nil
    ) -> String? {
        guard let primary = primaryPlayer else { return "Audio player unavailable." }

        playbackTimer?.cancel()
        playbackTimer = nil
        stopAtTime = stopAt
        citationTrackFilter = trackFilter
        activePassages = passages

        let clampedStart = min(max(0, targetTime), max(0, primary.duration - 0.05))
        let multiTrack = trackPlayers.count > 1
        let syncedDeviceStart = primary.deviceCurrentTime + 0.035

        var startedAny = false
        for item in trackPlayers {
            let p = item.player
            p.enableRate = true
            p.rate = playbackRate
            if clampedStart < p.duration - 0.04 {
                p.currentTime = clampedStart
                let ok = multiTrack ? p.play(atTime: syncedDeviceStart) : p.play()
                if ObjectIdentifier(p) == primaryPlayerID {
                    startedAny = ok
                } else {
                    startedAny = startedAny || ok
                }
            } else {
                p.pause()
            }
        }

        guard startedAny else {
            stopPlaybackOnly()
            return "Could not start audio playback on the current output device."
        }

        currentTime = clampedStart
        playing = true
        if let initialPassageID {
            playingPassageID = initialPassageID
        } else {
            playingPassageID = Self.activePassage(at: clampedStart, in: passages, trackFilter: trackFilter)?.id
        }

        let expectedPrimaryID = ObjectIdentifier(primary)
        let capturedPassages = passages
        let capturedStopAt = stopAt
        let capturedFilter = trackFilter

        playbackTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled,
                      let self,
                      let active = self.primaryPlayer,
                      ObjectIdentifier(active) == expectedPrimaryID else { break }

                if !active.isPlaying {
                    // Allow a brief grace window while scheduled `play(atTime:)` starts
                    if active.currentTime >= active.duration - 0.15 {
                        self.finishNaturally()
                        break
                    }
                    continue
                }

                let t = active.currentTime
                self.currentTime = t

                if let capturedStopAt, t >= capturedStopAt {
                    self.pause()
                    self.playingPassageID = nil
                    break
                }

                if capturedStopAt == nil {
                    let matchedID = Self.activePassage(at: t, in: capturedPassages, trackFilter: capturedFilter)?.id
                    if self.playingPassageID != matchedID {
                        self.playingPassageID = matchedID
                    }
                }
            }
        }

        return nil
    }

    private func finishNaturally() {
        playbackTimer?.cancel()
        playbackTimer = nil
        for item in trackPlayers {
            item.player.stop()
        }
        playing = false
        playingPassageID = nil
        currentTime = duration
    }

    // MARK: - Helpers

    nonisolated static func trackURLs(in folder: URL) -> [(track: String, url: URL)] {
        ["Microphone", "Call"].compactMap { track in
            guard let url = WhisperTranscriptionService.shared.audioURL(in: folder, track: track) else { return nil }
            return (track, url)
        }
    }

    private static func activePassage(at time: TimeInterval, in passages: [Passage], trackFilter: String?) -> Passage? {
        let candidates = trackFilter.map { filter in passages.filter { $0.source == filter } } ?? passages
        return candidates.last(where: { $0.seconds <= time + 0.15 })
    }

    /// Fast strided amplitude envelope extraction for arbitrary-length `.caf` / `.m4a` files.
    nonisolated static func extractWaveform(from urls: [URL], barCount: Int) -> (duration: TimeInterval, bars: [Float]) {
        guard !urls.isEmpty, barCount > 0 else { return (0, []) }

        var maxDuration: TimeInterval = 0
        var combined = Array(repeating: Float(0), count: barCount)

        for url in urls {
            guard let file = try? AVAudioFile(forReading: url) else { continue }
            let format = file.processingFormat
            let sampleRate = format.sampleRate
            let totalFrames = file.length
            guard sampleRate > 0, totalFrames > 0 else { continue }

            let fileDur = Double(totalFrames) / sampleRate
            if fileDur > maxDuration { maxDuration = fileDur }

            let framesPerBucket = max(1, totalFrames / Int64(barCount))
            let sampleChunk: AVAudioFrameCount = UInt32(min(Int64(2048), framesPerBucket))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: sampleChunk) else { continue }

            for bucket in 0..<barCount {
                let startFrame = Int64(bucket) * framesPerBucket
                guard startFrame < totalFrames else { break }
                file.framePosition = startFrame
                buffer.frameLength = 0
                let remaining = totalFrames - startFrame
                let toRead = AVAudioFrameCount(min(Int64(sampleChunk), remaining))
                guard toRead > 0 else { break }
                do {
                    try file.read(into: buffer, frameCount: toRead)
                } catch {
                    continue
                }
                let frameLen = Int(buffer.frameLength)
                guard frameLen > 0, let channelData = buffer.floatChannelData else { continue }

                var sumSquares: Float = 0
                let ch0 = channelData[0]
                for i in 0..<frameLen {
                    let s = ch0[i]
                    sumSquares += s * s
                }
                let rms = sqrtf(sumSquares / Float(frameLen))
                if rms > combined[bucket] {
                    combined[bucket] = rms
                }
            }
        }

        guard maxDuration > 0 else { return (0, []) }

        let peak = combined.max() ?? 0
        let normalized: [Float]
        if peak > 0.0005 {
            normalized = combined.map { value in
                let linear = min(1, max(0, value / peak))
                let shaped = powf(linear, 0.58)
                return min(1.0, max(0.12, shaped))
            }
        } else {
            normalized = Array(repeating: Float(0.18), count: barCount)
        }
        return (maxDuration, normalized)
    }
}

private final class PlaybackWatcher: NSObject, AVAudioPlayerDelegate, Sendable {
    let onFinish: @Sendable (ObjectIdentifier) -> Void

    init(onFinish: @escaping @Sendable (ObjectIdentifier) -> Void) {
        self.onFinish = onFinish
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish(ObjectIdentifier(player))
    }
}
