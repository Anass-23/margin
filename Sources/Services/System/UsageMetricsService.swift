@preconcurrency import AVFoundation
import Foundation

enum UsageMetricKind: String, CaseIterable, Identifiable, Sendable {
    case minutes = "Minutes recorded"
    case meetings = "Meetings"
    case tokens = "Approx. tokens"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .minutes: return "Minutes"
        case .meetings: return "Meetings"
        case .tokens: return "Tokens"
        }
    }

    var icon: String {
        switch self {
        case .minutes: return "waveform"
        case .meetings: return "calendar"
        case .tokens: return "bolt.fill"
        }
    }
}

enum UsageDateRange: String, CaseIterable, Identifiable, Sendable {
    case sevenDays = "7 days"
    case fourteenDays = "14 days"
    case thirtyDays = "30 days"

    var id: String { rawValue }

    var dayCount: Int {
        switch self {
        case .sevenDays: return 7
        case .fourteenDays: return 14
        case .thirtyDays: return 30
        }
    }
}

struct MeetingUsageRecord: Identifiable, Sendable, Equatable {
    let id: URL
    let title: String
    let date: Date
    let projectID: UUID?
    let projectName: String
    let audioSeconds: Double
    let approxTokens: Int
    let passageCount: Int

    var minutes: Double { audioSeconds / 60.0 }
}

struct DailyUsageBucket: Identifiable, Sendable, Equatable {
    let dayStart: Date
    let meetings: Int
    let minutes: Double
    let approxTokens: Int

    var id: Date { dayStart }

    func value(for metric: UsageMetricKind) -> Double {
        switch metric {
        case .minutes: return minutes
        case .meetings: return Double(meetings)
        case .tokens: return Double(approxTokens)
        }
    }
}

struct ProjectUsageRow: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let meetings: Int
    let minutes: Double
    let approxTokens: Int
}

struct UsageSnapshot: Sendable, Equatable {
    let records: [MeetingUsageRecord]

    static let empty = UsageSnapshot(records: [])

    var totalMeetings: Int { records.count }
    var totalMinutes: Double { records.reduce(0) { $0 + $1.minutes } }
    var totalTokens: Int { records.reduce(0) { $0 + $1.approxTokens } }

    func dailyBuckets(
        endingOn endDate: Date,
        dayCount: Int,
        projectFilter: UUID? = nil,
        calendar: Calendar = .current
    ) -> [DailyUsageBucket] {
        let count = max(1, dayCount)
        let endDay = calendar.startOfDay(for: endDate)
        guard let startDay = calendar.date(byAdding: .day, value: -(count - 1), to: endDay) else {
            return []
        }

        let filtered = records.filter { rec in
            if let projectFilter, rec.projectID != projectFilter { return false }
            let day = calendar.startOfDay(for: rec.date)
            return day >= startDay && day <= endDay
        }

        var byDay: [Date: (meetings: Int, minutes: Double, tokens: Int)] = [:]
        for rec in filtered {
            let day = calendar.startOfDay(for: rec.date)
            var current = byDay[day] ?? (0, 0, 0)
            current.meetings += 1
            current.minutes += rec.minutes
            current.tokens += rec.approxTokens
            byDay[day] = current
        }

        return (0..<count).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: startDay) else { return nil }
            let agg = byDay[day] ?? (0, 0, 0)
            return DailyUsageBucket(
                dayStart: day,
                meetings: agg.meetings,
                minutes: agg.minutes,
                approxTokens: agg.tokens
            )
        }
    }

    func projectBreakdown(
        endingOn endDate: Date,
        dayCount: Int,
        projectFilter: UUID? = nil,
        calendar: Calendar = .current
    ) -> [ProjectUsageRow] {
        let count = max(1, dayCount)
        let endDay = calendar.startOfDay(for: endDate)
        guard let startDay = calendar.date(byAdding: .day, value: -(count - 1), to: endDay) else {
            return []
        }

        let filtered = records.filter { rec in
            if let projectFilter, rec.projectID != projectFilter { return false }
            let day = calendar.startOfDay(for: rec.date)
            return day >= startDay && day <= endDay
        }

        var grouped: [String: (meetings: Int, minutes: Double, tokens: Int)] = [:]
        for rec in filtered {
            var current = grouped[rec.projectName] ?? (0, 0, 0)
            current.meetings += 1
            current.minutes += rec.minutes
            current.tokens += rec.approxTokens
            grouped[rec.projectName] = current
        }

        return grouped
            .map { key, value in
                ProjectUsageRow(
                    id: key,
                    name: key,
                    meetings: value.meetings,
                    minutes: value.minutes,
                    approxTokens: value.tokens
                )
            }
            .sorted {
                if $0.minutes != $1.minutes { return $0.minutes > $1.minutes }
                return $0.meetings > $1.meetings
            }
    }
}

/// Off-main-thread scanner that aggregates real local meeting counts, audio duration, and approximate
/// on-device token throughput across a Margin library without blocking the UI.
enum UsageMetricsService {
    struct MeetingInput: Sendable {
        let folder: URL
        let title: String
        let date: Date
        let projectID: UUID?
        let projectName: String
        let notesCharCount: Int
    }

    nonisolated static func collect(inputs: [MeetingInput]) -> UsageSnapshot {
        let fm = FileManager.default
        let decoder = JSONDecoder()

        let records: [MeetingUsageRecord] = inputs.map { item in
            let audioSeconds = maxAudioDuration(in: item.folder)

            var totalChars = item.notesCharCount
            var passageCount = 0

            // Sum transcript characters (prefer active model file, fall back to any cached transcript)
            let transcriptCandidates = candidateJSONFiles(in: item.folder, prefix: "Transcript-", defaultName: "Whisper-transcript.json", fm: fm)
            if let firstTranscript = transcriptCandidates.first,
               let data = try? Data(contentsOf: firstTranscript),
               let passages = try? decoder.decode([Passage].self, from: data) {
                passageCount = passages.count
                // Transcript text is processed by Whisper and fed as prompt context to local Ollama
                totalChars += passages.reduce(0) { $0 + $1.text.count + 16 }
            }

            // Sum generated brief & follow-up email characters
            let reportCandidates = candidateJSONFiles(in: item.folder, prefix: "Report-", defaultName: "Whisper-report.json", fm: fm)
            if let firstReport = reportCandidates.first,
               let data = try? Data(contentsOf: firstReport),
               let report = try? decoder.decode(MeetingReport.self, from: data) {
                totalChars += report.summary.count
                totalChars += report.decisions.reduce(0) { $0 + $1.title.count + $1.rationale.count }
                totalChars += report.actionItems.reduce(0) { $0 + $1.task.count + $1.owner.count }
                totalChars += report.openQuestions.reduce(0) { $0 + $1.question.count + $1.context.count }
                if let email = report.followUpEmail {
                    totalChars += email.subject.count + email.body.count
                }
            }

            // Sum Ask Margin Q&A chat characters
            let chatURL = item.folder.appending(path: "Chat.json")
            if fm.fileExists(atPath: chatURL.path),
               let data = try? Data(contentsOf: chatURL),
               let turns = try? decoder.decode([ChatTurn].self, from: data) {
                totalChars += turns.reduce(0) { $0 + $1.question.count + $1.text.count }
            }

            // ~4 characters per token standard approximation (plus minimum audio speech estimate if untranscribed)
            var approxTokens = totalChars > 0 ? max(1, Int((Double(totalChars) / 4.0).rounded())) : 0
            if passageCount == 0 && audioSeconds > 1.0 {
                // ~2.5 spoken words/sec * ~1.3 tokens/word ≈ 3.25 tokens/sec of speech
                approxTokens += Int((audioSeconds * 3.25).rounded())
            }

            return MeetingUsageRecord(
                id: item.folder,
                title: item.title,
                date: item.date,
                projectID: item.projectID,
                projectName: item.projectName,
                audioSeconds: audioSeconds,
                approxTokens: approxTokens,
                passageCount: passageCount
            )
        }

        return UsageSnapshot(records: records)
    }

    nonisolated private static func candidateJSONFiles(
        in folder: URL,
        prefix: String,
        defaultName: String,
        fm: FileManager
    ) -> [URL] {
        var found: [URL] = []
        let primary = folder.appending(path: defaultName)
        if fm.fileExists(atPath: primary.path) {
            found.append(primary)
        }
        if let entries = try? fm.contentsOfDirectory(atPath: folder.path) {
            for name in entries where name.hasPrefix(prefix) && name.hasSuffix(".json") {
                found.append(folder.appending(path: name))
            }
        }
        return found
    }

    nonisolated private static func maxAudioDuration(in folder: URL) -> Double {
        let urls = AudioPlayerController.trackURLs(in: folder).map(\.url)
        var maxDur: Double = 0
        for url in urls {
            guard let file = try? AVAudioFile(forReading: url) else { continue }
            let sr = file.processingFormat.sampleRate
            guard sr > 0, file.length > 0 else { continue }
            let dur = Double(file.length) / sr
            if dur > maxDur { maxDur = dur }
        }
        return maxDur
    }
}
