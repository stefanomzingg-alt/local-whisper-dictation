import AppKit
import AVFoundation
import Combine
import Foundation
import SwiftUI

private struct DictationAnalyticsEvent: Codable, Identifiable {
    let startedAt: Date
    let durationSeconds: Double
    let firstTextLatencySeconds: Double?
    let wordCount: Int
    let characterCount: Int
    let outcome: String
    let onDeviceOnly: Bool

    var id: Date { startedAt }
}

private struct DictationHistoryEntry: Codable, Identifiable {
    let id: UUID
    let startedAt: Date
    let completedAt: Date
    let durationSeconds: Double
    let transcriptionLatencySeconds: Double
    let text: String
    let delivery: String
    let targetApplicationName: String?
    let targetBundleIdentifier: String?
    let pastedApplicationName: String?
    let pastedBundleIdentifier: String?
    let onDeviceOnly: Bool

    static let dashboardBundleIdentifier = "com.sz.dictationcontrol"

    var startedInDashboard: Bool {
        targetBundleIdentifier == Self.dashboardBundleIdentifier
    }

    var destinationApplicationName: String? {
        startedInDashboard ? nil : pastedApplicationName ?? targetApplicationName
    }

    var destinationBundleIdentifier: String? {
        startedInDashboard ? nil : pastedBundleIdentifier ?? targetBundleIdentifier
    }
}

private struct ApplicationUsage: Identifiable {
    let applicationName: String
    let bundleIdentifier: String?
    let count: Int

    var id: String { bundleIdentifier ?? applicationName }
}

private struct ActivitySegment: Codable, Identifiable {
    let id: UUID
    let startedAt: Date
    let endedAt: Date
    let durationSeconds: Double
    let applicationName: String
    let bundleIdentifier: String?
    let windowTitle: String?
    let interactionRole: String?
    let onDeviceOnly: Bool
}

private struct LocalDiagnosticEvent: Codable, Identifiable {
    let timestamp: Date
    let severity: String
    let source: String
    let code: String
    let message: String

    var id: String { "\(timestamp.timeIntervalSince1970)-\(source)-\(code)" }

    var isIssue: Bool {
        severity.caseInsensitiveCompare("warning") == .orderedSame
            || severity.caseInsensitiveCompare("error") == .orderedSame
    }
}

private enum LocalServiceHealth: Equatable {
    case checking
    case ready
    case unavailable

    var title: String {
        switch self {
        case .checking: return "Checking local service"
        case .ready: return "Ready"
        case .unavailable: return "Unavailable"
        }
    }

    var detail: String {
        switch self {
        case .checking: return "Checking 127.0.0.1:5107"
        case .ready: return "Whisper is loaded and accepting local requests"
        case .unavailable: return "The local transcription service did not respond"
        }
    }

    var tint: Color {
        switch self {
        case .checking: return .orange
        case .ready: return .green
        case .unavailable: return .red
        }
    }

    var icon: String {
        switch self {
        case .checking: return "arrow.triangle.2.circlepath"
        case .ready: return "checkmark.circle.fill"
        case .unavailable: return "exclamationmark.octagon.fill"
        }
    }
}

private struct LocalMLXAnalysisStatus: Decodable {
    let ready: Bool
    let loading: Bool?
    let model: String
    let provider: String
}

private struct TimesheetEntry: Identifiable {
    let id: String
    let startedAt: Date
    let durationSeconds: Double
    let applicationDurations: [String: TimeInterval]
    let applicationBundleIdentifiers: [String: String]
    let assignment: String?

    var primaryApplication: String {
        applicationDurations.max { $0.value < $1.value }?.key ?? "Unknown app"
    }

    var applicationSummary: String {
        applicationDurations
            .sorted { $0.value > $1.value }
            .prefix(2)
            .map { "\($0.key) \(durationLabel($0.value))" }
            .joined(separator: "  |  ")
    }

    var primaryApplicationBundleIdentifier: String? {
        applicationBundleIdentifiers[primaryApplication]
    }
}

private struct WorkdayEntry: Identifiable {
    let id: String
    let startedAt: Date
    let durationSeconds: TimeInterval
    let applicationDurations: [String: TimeInterval]
    let applicationBundleIdentifiers: [String: String]
    let assignment: String?
    let dictations: [DictationHistoryEntry]
    let notes: [WorkNote]
    let windowTitles: [String: String]

    var primaryApplication: String {
        applicationDurations.max { $0.value < $1.value }?.key ?? "Unknown app"
    }

    var applicationSummary: String {
        applicationDurations
            .sorted { $0.value > $1.value }
            .prefix(3)
            .map { "\($0.key) \(durationLabel($0.value))" }
            .joined(separator: "  |  ")
    }

    var primaryApplicationBundleIdentifier: String? {
        applicationBundleIdentifiers[primaryApplication]
    }

    var hasContext: Bool {
        assignment?.isEmpty == false || meaningfulDictation != nil || !notes.isEmpty || windowContext != nil
    }

    var contextTitle: String {
        if let assignment, !assignment.isEmpty { return assignment }
        if let dictation = meaningfulDictation {
            return "Dictation into \(dictation.destinationApplicationName ?? "an app")"
        }
        if !notes.isEmpty { return "Local work note" }
        if windowContext != nil { return "Active window" }
        return "Needs context"
    }

    var contextDetail: String? {
        if let note = notes.first { return note.text }
        return meaningfulDictation?.text ?? windowContext
    }

    var contextIcon: String {
        if assignment?.isEmpty == false { return "folder.fill" }
        if meaningfulDictation != nil { return "waveform" }
        if !notes.isEmpty { return "note.text" }
        if windowContext != nil { return "macwindow" }
        return "questionmark.circle"
    }

    var contextTint: Color {
        if assignment?.isEmpty == false { return .blue }
        if meaningfulDictation != nil { return .teal }
        if !notes.isEmpty { return .orange }
        if windowContext != nil { return .purple }
        return .secondary
    }

    private var windowContext: String? {
        let ignoredTitles = Set(["new tab", "untitled", "unknown"])
        let titles = windowTitles
            .sorted { $0.key < $1.key }
            .compactMap { application, title -> String? in
                let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !normalized.isEmpty,
                      normalized.caseInsensitiveCompare(application) != .orderedSame,
                      !ignoredTitles.contains(normalized.lowercased()) else {
                    return nil
                }
                return "\(application): \(normalized)"
            }
        return titles.isEmpty ? nil : titles.joined(separator: "  |  ")
    }

    private var meaningfulDictation: DictationHistoryEntry? {
        dictations.first { entry in
            let words = entry.text.split { $0.isWhitespace || $0.isNewline }
            return words.count >= 3 && entry.text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 16
        }
    }
}

private struct WorkNote: Codable, Identifiable {
    let id: UUID
    let createdAt: Date
    let text: String
    let projectLabel: String?
    let onDeviceOnly: Bool
}

private enum DictationActivationMode: String, Codable, CaseIterable, Identifiable {
    case holdToLock
    case tapToDictate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .holdToLock: return "Hold to lock"
        case .tapToDictate: return "Tap to dictate"
        }
    }

    var detail: String {
        switch self {
        case .holdToLock:
            return "Release to send, or hold for 1.5 seconds to keep listening hands-free."
        case .tapToDictate:
            return "Tap once to begin hands-free dictation, then tap again to send."
        }
    }
}

private struct DictationSettings: Codable {
    let automaticPasteEnabled: Bool
    let activationMode: DictationActivationMode
    let detailedActivityCaptureEnabled: Bool

    init(
        automaticPasteEnabled: Bool = true,
        activationMode: DictationActivationMode = .tapToDictate,
        detailedActivityCaptureEnabled: Bool = false
    ) {
        self.automaticPasteEnabled = automaticPasteEnabled
        self.activationMode = activationMode
        self.detailedActivityCaptureEnabled = detailedActivityCaptureEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case automaticPasteEnabled
        case activationMode
        case detailedActivityCaptureEnabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        automaticPasteEnabled = try container.decodeIfPresent(Bool.self, forKey: .automaticPasteEnabled) ?? true
        activationMode = try container.decodeIfPresent(DictationActivationMode.self, forKey: .activationMode) ?? .tapToDictate
        detailedActivityCaptureEnabled = try container.decodeIfPresent(Bool.self, forKey: .detailedActivityCaptureEnabled) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(automaticPasteEnabled, forKey: .automaticPasteEnabled)
        try container.encode(activationMode, forKey: .activationMode)
        try container.encode(detailedActivityCaptureEnabled, forKey: .detailedActivityCaptureEnabled)
    }
}

private enum WorkLogKind: Equatable {
    case dictation
    case note
}

private struct DailyWorkLogItem: Identifiable {
    let id: String
    let timestamp: Date
    let kind: WorkLogKind
    let title: String
    let detail: String
    let metadata: String
    let projectLabel: String?
    let workNoteID: UUID?
    let bundleIdentifier: String?
}

private struct DashboardTrendBucket: Identifiable {
    let start: Date
    let end: Date
    let label: String

    var id: Date { start }
}

private enum DashboardRange: String, CaseIterable, Identifiable {
    case day
    case week
    case month
    case year

    var id: String { rawValue }

    var title: String {
        switch self {
        case .day: return "Day"
        case .week: return "Week"
        case .month: return "Month"
        case .year: return "Year"
        }
    }

    var periodLabel: String {
        switch self {
        case .day: return "today"
        case .week: return "this week"
        case .month: return "this month"
        case .year: return "this year"
        }
    }

    func interval(through end: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        let start: Date
        switch self {
        case .day:
            start = calendar.startOfDay(for: end)
        case .week:
            start = calendar.dateInterval(of: .weekOfYear, for: end)?.start ?? calendar.startOfDay(for: end)
        case .month:
            start = calendar.dateInterval(of: .month, for: end)?.start ?? calendar.startOfDay(for: end)
        case .year:
            start = calendar.dateInterval(of: .year, for: end)?.start ?? calendar.startOfDay(for: end)
        }
        return DateInterval(start: start, end: end)
    }

    func trendBuckets(through end: Date = Date(), calendar: Calendar = .current) -> [DashboardTrendBucket] {
        let interval = interval(through: end, calendar: calendar)
        switch self {
        case .day:
            let hour = calendar.component(.hour, from: end)
            let bucketCount = max(1, hour / 3 + 1)
            return (0..<bucketCount).compactMap { index in
                guard let start = calendar.date(byAdding: .hour, value: index * 3, to: interval.start) else {
                    return nil
                }
                let bucketEnd = min(calendar.date(byAdding: .hour, value: 3, to: start) ?? end, end)
                return DashboardTrendBucket(start: start, end: bucketEnd, label: start.formatted(.dateTime.hour(.defaultDigits(amPM: .abbreviated))) )
            }
        case .week:
            let dayCount = max(1, (calendar.dateComponents([.day], from: interval.start, to: end).day ?? 0) + 1)
            return (0..<dayCount).compactMap { index in
                guard let start = calendar.date(byAdding: .day, value: index, to: interval.start) else {
                    return nil
                }
                let bucketEnd = min(calendar.date(byAdding: .day, value: 1, to: start) ?? end, end)
                return DashboardTrendBucket(start: start, end: bucketEnd, label: dayLabel(start))
            }
        case .month:
            let dayCount = max(1, (calendar.dateComponents([.day], from: interval.start, to: end).day ?? 0) + 1)
            return stride(from: 0, to: dayCount, by: 5).compactMap { offset in
                guard let start = calendar.date(byAdding: .day, value: offset, to: interval.start) else {
                    return nil
                }
                let bucketEnd = min(calendar.date(byAdding: .day, value: 5, to: start) ?? end, end)
                return DashboardTrendBucket(start: start, end: bucketEnd, label: "\(calendar.component(.day, from: start))")
            }
        case .year:
            let monthCount = max(1, (calendar.dateComponents([.month], from: interval.start, to: end).month ?? 0) + 1)
            return (0..<monthCount).compactMap { index in
                guard let start = calendar.date(byAdding: .month, value: index, to: interval.start) else {
                    return nil
                }
                let bucketEnd = min(calendar.date(byAdding: .month, value: 1, to: start) ?? end, end)
                return DashboardTrendBucket(start: start, end: bucketEnd, label: start.formatted(.dateTime.month(.narrow)))
            }
        }
    }
}

private struct DashboardPeriodSummary {
    let range: DashboardRange
    let events: [DictationAnalyticsEvent]
    let history: [DictationHistoryEntry]
    let activitySeconds: TimeInterval
    let applicationUsage: [ApplicationUsage]

    var completedEvents: [DictationAnalyticsEvent] {
        events.filter { $0.outcome == "completed" }
    }

    var speechSeconds: TimeInterval {
        completedEvents.reduce(0) { $0 + $1.durationSeconds }
    }

    var wordCount: Int {
        completedEvents.reduce(0) { $0 + $1.wordCount }
    }

    var averageLatency: Double? {
        let samples = completedEvents.compactMap(\.firstTextLatencySeconds)
        guard !samples.isEmpty else { return nil }
        return samples.reduce(0, +) / Double(samples.count)
    }

    var averageSpeechSeconds: TimeInterval? {
        guard !completedEvents.isEmpty else { return nil }
        return speechSeconds / Double(completedEvents.count)
    }

    var wordsPerMinute: Int? {
        guard speechSeconds > 0 else { return nil }
        return Int((Double(wordCount) / speechSeconds * 60).rounded())
    }

    var estimatedTypingTimeSavedSeconds: TimeInterval {
        max(0, Double(wordCount) / 40 * 60 - speechSeconds)
    }

    var directPasteCount: Int {
        history.filter { $0.delivery == "pasted" }.count
    }
}

@MainActor
private final class AnalyticsStore: ObservableObject {
    @Published private(set) var events: [DictationAnalyticsEvent] = []
    @Published private(set) var history: [DictationHistoryEntry] = []
    @Published private(set) var activity: [ActivitySegment] = []
    @Published private(set) var diagnostics: [LocalDiagnosticEvent] = []
    @Published private(set) var timeAssignments: [String: String] = [:]
    @Published private(set) var workNotes: [WorkNote] = []
    @Published private(set) var automaticPasteEnabled = true
    @Published private(set) var activationMode: DictationActivationMode = .tapToDictate
    @Published private(set) var detailedActivityCaptureEnabled = false
    @Published private(set) var lastLoadedAt = Date()
    @Published private(set) var serviceHealth: LocalServiceHealth = .checking
    @Published private(set) var serviceHealthCheckedAt: Date?
    @Published private(set) var localMLXStatus: LocalMLXAnalysisStatus?

    private var isCheckingServiceHealth = false
    private var isCheckingLocalMLXStatus = false

    private let fileManager = FileManager.default
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    var analyticsURL: URL? {
        supportURL?.appendingPathComponent("analytics.jsonl")
    }

    var historyURL: URL? {
        supportURL?.appendingPathComponent("history.jsonl")
    }

    var activityURL: URL? {
        supportURL?.appendingPathComponent("activity.jsonl")
    }

    var diagnosticsURL: URL? {
        supportURL?.appendingPathComponent("diagnostics.jsonl")
    }

    var timeAssignmentsURL: URL? {
        supportURL?.appendingPathComponent("time-assignments.json")
    }

    var workNotesURL: URL? {
        supportURL?.appendingPathComponent("work-notes.json")
    }

    private var settingsURL: URL? {
        supportURL?.appendingPathComponent("settings.json")
    }

    var todayEvents: [DictationAnalyticsEvent] {
        events.filter { Calendar.current.isDateInToday($0.startedAt) }
    }

    var completedToday: [DictationAnalyticsEvent] {
        todayEvents.filter { $0.outcome == "completed" }
    }

    var diagnosticIssues: [LocalDiagnosticEvent] {
        diagnostics.filter(\.isIssue)
    }

    var latestDiagnostic: LocalDiagnosticEvent? {
        diagnostics.first
    }

    var averageLatency: Double? {
        let samples = completedToday.compactMap(\.firstTextLatencySeconds)
        guard !samples.isEmpty else { return nil }
        return samples.reduce(0, +) / Double(samples.count)
    }

    var wordsToday: Int {
        completedToday.reduce(0) { $0 + $1.wordCount }
    }

    var speechSecondsToday: TimeInterval {
        completedToday.reduce(0) { $0 + $1.durationSeconds }
    }

    var averageSpeechSeconds: TimeInterval? {
        guard !completedToday.isEmpty else { return nil }
        return speechSecondsToday / Double(completedToday.count)
    }

    var dictatedWordsPerMinute: Int? {
        guard speechSecondsToday > 0 else { return nil }
        return Int((Double(wordsToday) / speechSecondsToday * 60).rounded())
    }

    var estimatedTypingTimeSavedSeconds: TimeInterval {
        let keyboardSeconds = Double(wordsToday) / 40 * 60
        return max(0, keyboardSeconds - speechSecondsToday)
    }

    var successRate: Double? {
        guard !todayEvents.isEmpty else { return nil }
        return Double(completedToday.count) / Double(todayEvents.count)
    }

    var pastedTodayCount: Int {
        history.filter { Calendar.current.isDateInToday($0.completedAt) && $0.delivery == "pasted" }.count
    }

    var recentDeliverySample: [DictationHistoryEntry] {
        Array(history.prefix(6))
    }

    var recentPasteRate: Double? {
        guard !recentDeliverySample.isEmpty else { return nil }
        let pasted = recentDeliverySample.filter { $0.delivery == "pasted" }.count
        return Double(pasted) / Double(recentDeliverySample.count)
    }

    var recentDirectPasteCount: Int {
        recentDeliverySample.filter { $0.delivery == "pasted" }.count
    }

    var pasteRateToday: Double? {
        let todayHistory = history.filter { Calendar.current.isDateInToday($0.completedAt) }
        guard !todayHistory.isEmpty else { return nil }
        return Double(todayHistory.filter { $0.delivery == "pasted" }.count) / Double(todayHistory.count)
    }

    var applicationUsage: [ApplicationUsage] {
        applicationUsage(for: history)
    }

    func periodSummary(for range: DashboardRange) -> DashboardPeriodSummary {
        let interval = range.interval()
        let periodEvents = events.filter { interval.contains($0.startedAt) }
        let periodHistory = history.filter { interval.contains($0.completedAt) }
        let activeSeconds = activity.reduce(0) { total, segment in
            let clippedStart = max(segment.startedAt, interval.start)
            let clippedEnd = min(segment.endedAt, interval.end)
            return total + max(0, clippedEnd.timeIntervalSince(clippedStart))
        }
        return DashboardPeriodSummary(
            range: range,
            events: periodEvents,
            history: periodHistory,
            activitySeconds: activeSeconds,
            applicationUsage: applicationUsage(for: periodHistory)
        )
    }

    private func applicationUsage(for entries: [DictationHistoryEntry]) -> [ApplicationUsage] {
        let eligibleEntries = entries.filter { !$0.startedInDashboard && entryHasTrackedApplication($0) }
        let counts = Dictionary(grouping: eligibleEntries) { entry in
            "\(entry.targetBundleIdentifier ?? "unknown")|\(entry.targetApplicationName ?? "Unknown app")"
        }
        let usage = counts.compactMap { _, entries -> ApplicationUsage? in
            guard let entry = entries.first else { return nil }
            return ApplicationUsage(
                applicationName: entry.targetApplicationName ?? "Unknown app",
                bundleIdentifier: entry.targetBundleIdentifier,
                count: entries.count
            )
        }
        return usage.sorted {
            $0.count == $1.count ? $0.applicationName < $1.applicationName : $0.count > $1.count
        }
    }

    private func entryHasTrackedApplication(_ entry: DictationHistoryEntry) -> Bool {
        entry.targetApplicationName != nil || entry.targetBundleIdentifier != nil
    }

    func trackedDuration(for range: TimesheetRange) -> TimeInterval {
        timesheetEntries(for: range).reduce(0) { $0 + $1.durationSeconds }
    }

    func activeApplicationCount(for range: TimesheetRange) -> Int {
        Set(timesheetEntries(for: range).flatMap { $0.applicationDurations.keys }).count
    }

    func topApplication(for range: TimesheetRange) -> String? {
        let totals = timesheetEntries(for: range).reduce(into: [String: TimeInterval]()) { result, entry in
            for (application, duration) in entry.applicationDurations {
                result[application, default: 0] += duration
            }
        }
        return totals.max { $0.value < $1.value }?.key
    }

    func timesheetEntries(for range: TimesheetRange) -> [TimesheetEntry] {
        let interval = dateInterval(for: range)
        let calendar = Calendar.current
        var buckets: [Date: [String: TimeInterval]] = [:]
        var bundleIdentifiers: [Date: [String: String]] = [:]

        for segment in activity {
            let clippedStart = max(segment.startedAt, interval.start)
            let clippedEnd = min(segment.endedAt, interval.end)
            guard clippedStart < clippedEnd else { continue }

            var cursor = clippedStart
            while cursor < clippedEnd {
                let bucketStart = fifteenMinuteStart(for: cursor, calendar: calendar)
                guard let bucketEnd = calendar.date(byAdding: .minute, value: 15, to: bucketStart) else { break }
                let intervalEnd = min(clippedEnd, bucketEnd)
                let duration = intervalEnd.timeIntervalSince(cursor)
                var applications = buckets[bucketStart, default: [:]]
                applications[segment.applicationName, default: 0] += duration
                buckets[bucketStart] = applications

                if let bundleIdentifier = segment.bundleIdentifier {
                    var identifiers = bundleIdentifiers[bucketStart, default: [:]]
                    identifiers[segment.applicationName] = bundleIdentifier
                    bundleIdentifiers[bucketStart] = identifiers
                }
                cursor = intervalEnd
            }
        }

        return buckets.map { startedAt, applications in
            let identifier = assignmentIdentifier(for: startedAt)
            return TimesheetEntry(
                id: identifier,
                startedAt: startedAt,
                durationSeconds: applications.values.reduce(0, +),
                applicationDurations: applications,
                applicationBundleIdentifiers: bundleIdentifiers[startedAt, default: [:]],
                assignment: timeAssignments[identifier]
            )
        }
        .sorted { $0.startedAt > $1.startedAt }
    }

    func unassignedEntries(for range: TimesheetRange) -> [TimesheetEntry] {
        timesheetEntries(for: range).filter { ($0.assignment ?? "").isEmpty }
    }

    func workdayEntries(for range: TimesheetRange) -> [WorkdayEntry] {
        let calendar = Calendar.current
        return timesheetEntries(for: range).map { entry in
            let blockEnd = calendar.date(byAdding: .minute, value: 15, to: entry.startedAt) ?? entry.startedAt
            let dictations = history.filter { item in
                !item.startedInDashboard && item.completedAt >= entry.startedAt && item.completedAt < blockEnd
            }
            let notes = workNotes.filter { note in
                note.createdAt >= entry.startedAt && note.createdAt < blockEnd
            }
            let relevantSegments = activity
                .filter { segment in
                    segment.startedAt < blockEnd && segment.endedAt > entry.startedAt
                }
                .sorted { $0.endedAt > $1.endedAt }
            var windowTitles: [String: String] = [:]
            for segment in relevantSegments {
                guard let windowTitle = segment.windowTitle,
                      !windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      windowTitles[segment.applicationName] == nil else {
                    continue
                }
                windowTitles[segment.applicationName] = windowTitle
            }
            return WorkdayEntry(
                id: entry.id,
                startedAt: entry.startedAt,
                durationSeconds: entry.durationSeconds,
                applicationDurations: entry.applicationDurations,
                applicationBundleIdentifiers: entry.applicationBundleIdentifiers,
                assignment: entry.assignment,
                dictations: dictations,
                notes: notes,
                windowTitles: windowTitles
            )
        }
    }

    func contextCoverage(for entries: [WorkdayEntry]) -> Double? {
        let total = entries.reduce(0) { $0 + $1.durationSeconds }
        guard total > 0 else { return nil }
        let contextualized = entries
            .filter(\.hasContext)
            .reduce(0) { $0 + $1.durationSeconds }
        return contextualized / total
    }

    func setAssignment(_ value: String, for identifier: String) {
        let assignment = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if assignment.isEmpty {
            timeAssignments.removeValue(forKey: identifier)
        } else {
            timeAssignments[identifier] = assignment
        }
        saveAssignments()
    }

    func dailyWorkLog(for date: Date = Date()) -> [DailyWorkLogItem] {
        let dictationItems = history
            .filter { Calendar.current.isDate($0.completedAt, inSameDayAs: date) }
            .map { entry in
                let sourceApplication = entry.targetApplicationName ?? "No destination"
                let destinationApplication = entry.destinationApplicationName ?? sourceApplication
                let title: String
                if entry.startedInDashboard {
                    title = "Local dictation test"
                } else {
                    switch entry.delivery {
                case "pasted":
                    title = "Dictated into \(destinationApplication)"
                case "copied_accessibility_required":
                    title = "Dictation copied from \(sourceApplication)"
                case "copied_focus_changed":
                    title = "Dictation copied after leaving \(sourceApplication)"
                case "copied_auto_paste_disabled":
                    title = "Dictation copied from \(sourceApplication)"
                default:
                    title = "Dictation from \(sourceApplication)"
                }
                }
                return DailyWorkLogItem(
                    id: "dictation-\(entry.id.uuidString)",
                    timestamp: entry.completedAt,
                    kind: .dictation,
                    title: title,
                    detail: entry.text,
                    metadata: "\(deliveryText(entry.delivery)) - \(durationLabel(entry.durationSeconds))",
                    projectLabel: assignment(for: entry.completedAt),
                    workNoteID: nil,
                    bundleIdentifier: entry.startedInDashboard
                        ? DictationHistoryEntry.dashboardBundleIdentifier
                        : entry.destinationBundleIdentifier
                )
            }
        let noteItems = workNotes
            .filter { Calendar.current.isDate($0.createdAt, inSameDayAs: date) }
            .map { note in
                DailyWorkLogItem(
                    id: "note-\(note.id.uuidString)",
                    timestamp: note.createdAt,
                    kind: .note,
                    title: note.projectLabel?.isEmpty == false ? note.projectLabel! : "Work note",
                    detail: note.text,
                    metadata: "Manual local note",
                    projectLabel: note.projectLabel,
                    workNoteID: note.id,
                    bundleIdentifier: nil
                )
            }
        return (dictationItems + noteItems).sorted { $0.timestamp > $1.timestamp }
    }

    func dailyBrief(for date: Date = Date()) -> String {
        let timeEntries = timesheetEntries(for: .day).sorted { $0.startedAt < $1.startedAt }
        let logItems = dailyWorkLog(for: date).sorted { $0.timestamp < $1.timestamp }
        var lines = ["Logbook", dateLabel(date), ""]

        if timeEntries.isEmpty {
            lines.append("Active-app time: no intervals recorded yet")
        } else {
            lines.append("Active-app time: \(durationLabel(timeEntries.reduce(0) { $0 + $1.durationSeconds }))")
            lines.append("Time entries:")
            for entry in timeEntries {
                let label = entry.assignment.map { " | \($0)" } ?? ""
                lines.append("- \(timeLabel(entry.startedAt)) | \(entry.applicationSummary) | \(durationLabel(entry.durationSeconds))\(label)")
            }
        }

        lines.append("")
        lines.append("Context:")
        if logItems.isEmpty {
            lines.append("- No dictated or manual work notes yet")
        } else {
            for item in logItems {
                let label = item.projectLabel.map { " | \($0)" } ?? ""
                lines.append("- \(timeLabel(item.timestamp)) | \(item.title)\(label): \(item.detail)")
            }
        }
        return lines.joined(separator: "\n")
    }

    func reload() {
        defer { lastLoadedAt = Date() }
        events = readLines(from: analyticsURL, as: DictationAnalyticsEvent.self)
            .sorted { $0.startedAt > $1.startedAt }
        history = readLines(from: historyURL, as: DictationHistoryEntry.self)
            .sorted { $0.completedAt > $1.completedAt }
        activity = readLines(from: activityURL, as: ActivitySegment.self)
            .sorted { $0.startedAt > $1.startedAt }
        diagnostics = readLines(from: diagnosticsURL, as: LocalDiagnosticEvent.self)
            .filter { $0.code != "nvidia_request_failed" && $0.source != "nvidia-analysis" }
            .sorted { $0.timestamp > $1.timestamp }
        timeAssignments = readAssignments()
        workNotes = readWorkNotes()
        let settings = readSettings()
        automaticPasteEnabled = settings.automaticPasteEnabled
        activationMode = settings.activationMode
        detailedActivityCaptureEnabled = settings.detailedActivityCaptureEnabled
        refreshLocalServiceHealth()
        refreshLocalMLXStatus()
    }

    func clear() {
        if let analyticsURL { try? fileManager.removeItem(at: analyticsURL) }
        if let historyURL { try? fileManager.removeItem(at: historyURL) }
        if let activityURL { try? fileManager.removeItem(at: activityURL) }
        if let diagnosticsURL { try? fileManager.removeItem(at: diagnosticsURL) }
        if let timeAssignmentsURL { try? fileManager.removeItem(at: timeAssignmentsURL) }
        if let workNotesURL { try? fileManager.removeItem(at: workNotesURL) }
        events = []
        history = []
        activity = []
        diagnostics = []
        timeAssignments = [:]
        workNotes = []
        lastLoadedAt = Date()
    }

    func usage(for date: Date) -> Int {
        events.filter { Calendar.current.isDate($0.startedAt, inSameDayAs: date) }.count
    }

    func setAssignment(_ value: String, for entry: TimesheetEntry) {
        setAssignment(value, for: entry.id)
    }

    func addWorkNote(_ text: String, projectLabel: String) {
        let noteText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !noteText.isEmpty else { return }
        let label = projectLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        workNotes.append(
            WorkNote(
                id: UUID(),
                createdAt: Date(),
                text: noteText,
                projectLabel: label.isEmpty ? nil : label,
                onDeviceOnly: true
            )
        )
        workNotes.sort { $0.createdAt > $1.createdAt }
        saveWorkNotes()
    }

    func deleteWorkNote(_ id: UUID) {
        workNotes.removeAll { $0.id == id }
        saveWorkNotes()
    }

    func setAutomaticPasteEnabled(_ enabled: Bool) {
        automaticPasteEnabled = enabled
        saveSettings()
    }

    func setActivationMode(_ mode: DictationActivationMode) {
        activationMode = mode
        saveSettings()
    }

    func setDetailedActivityCaptureEnabled(_ enabled: Bool) {
        detailedActivityCaptureEnabled = enabled
        saveSettings()
    }

    func revealLocalData() {
        guard let supportURL else { return }
        try? fileManager.createDirectory(at: supportURL, withIntermediateDirectories: true)
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: supportURL.path)
    }

    private func refreshLocalServiceHealth() {
        guard !isCheckingServiceHealth else { return }
        isCheckingServiceHealth = true
        var request = URLRequest(url: URL(string: "http://127.0.0.1:5107/health")!)
        request.timeoutInterval = 2
        URLSession.shared.dataTask(with: request) { [weak self] _, response, error in
            let isReady = error == nil
                && ((response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false)
            DispatchQueue.main.async {
                guard let self else { return }
                self.serviceHealth = isReady ? .ready : .unavailable
                self.serviceHealthCheckedAt = Date()
                self.isCheckingServiceHealth = false
            }
        }.resume()
    }

    private func refreshLocalMLXStatus() {
        guard !isCheckingLocalMLXStatus else { return }
        isCheckingLocalMLXStatus = true
        var request = URLRequest(url: URL(string: "http://127.0.0.1:5108/health")!)
        request.timeoutInterval = 2
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            let decoded: LocalMLXAnalysisStatus?
            if error == nil,
               let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               let data {
                decoded = try? JSONDecoder().decode(LocalMLXAnalysisStatus.self, from: data)
            } else {
                decoded = nil
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.localMLXStatus = decoded
                self.isCheckingLocalMLXStatus = false
            }
        }.resume()
    }

    private var supportURL: URL? {
        if let override = ProcessInfo.processInfo.environment["DICTATION_CONTROL_DATA_DIR"],
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return support.appendingPathComponent("WhisperDictation", isDirectory: true)
    }

    private func dateInterval(for range: TimesheetRange) -> DateInterval {
        let calendar = Calendar.current
        let now = Date()
        switch range {
        case .day:
            return DateInterval(start: calendar.startOfDay(for: now), end: now)
        case .week:
            let start = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? calendar.startOfDay(for: now)
            return DateInterval(start: start, end: now)
        }
    }

    private func fifteenMinuteStart(for date: Date, calendar: Calendar) -> Date {
        var components = calendar.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute], from: date)
        components.minute = ((components.minute ?? 0) / 15) * 15
        components.second = 0
        return calendar.date(from: components) ?? date
    }

    private func assignmentIdentifier(for date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private func assignment(for timestamp: Date) -> String? {
        let bucket = fifteenMinuteStart(for: timestamp, calendar: Calendar.current)
        return timeAssignments[assignmentIdentifier(for: bucket)]
    }

    private func readAssignments() -> [String: String] {
        guard let timeAssignmentsURL,
              let data = try? Data(contentsOf: timeAssignmentsURL) else {
            return [:]
        }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private func saveAssignments() {
        guard let supportURL, let timeAssignmentsURL else { return }
        do {
            try fileManager.createDirectory(at: supportURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(timeAssignments).write(to: timeAssignmentsURL, options: .atomic)
        } catch {
            return
        }
    }

    private func readWorkNotes() -> [WorkNote] {
        guard let workNotesURL,
              let data = try? Data(contentsOf: workNotesURL) else {
            return []
        }
        return (try? decoder.decode([WorkNote].self, from: data)) ?? []
    }

    private func saveWorkNotes() {
        guard let supportURL, let workNotesURL else { return }
        do {
            try fileManager.createDirectory(at: supportURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(workNotes).write(to: workNotesURL, options: .atomic)
        } catch {
            return
        }
    }

    private func readSettings() -> DictationSettings {
        guard let settingsURL,
              let data = try? Data(contentsOf: settingsURL),
              let settings = try? JSONDecoder().decode(DictationSettings.self, from: data) else {
            return DictationSettings()
        }
        return settings
    }

    private func saveSettings() {
        guard let supportURL, let settingsURL else { return }
        do {
            try fileManager.createDirectory(at: supportURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(DictationSettings(
                automaticPasteEnabled: automaticPasteEnabled,
                activationMode: activationMode,
                detailedActivityCaptureEnabled: detailedActivityCaptureEnabled
            )).write(
                to: settingsURL,
                options: .atomic
            )
        } catch {
            return
        }
    }

    private func deliveryText(_ delivery: String) -> String {
        switch delivery {
        case "pasted": return "Pasted"
        case "copied_accessibility_required": return "Copied - access needed"
        case "copied_focus_changed": return "Copied - focus changed"
        case "copied_auto_paste_disabled": return "Copied - auto-paste off"
        default: return delivery.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func readLines<T: Decodable>(from url: URL?, as type: T.Type) -> [T] {
        guard let url,
              fileManager.fileExists(atPath: url.path),
              let contents = try? String(contentsOf: url, encoding: .utf8) else {
            return []
        }
        return contents
            .split(whereSeparator: \.isNewline)
            .compactMap { try? decoder.decode(T.self, from: Data($0.utf8)) }
    }
}

@MainActor
private final class DictationTestController: NSObject, ObservableObject {
    enum State: Equatable {
        case idle
        case requestingMicrophone
        case recording
        case transcribing
        case succeeded
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var transcript = ""
    @Published private(set) var transcriptionLatency: Double?

    private let serviceURL = URL(string: "http://127.0.0.1:5107/transcribe")!
    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var transcribeStartedAt: Date?

    var isRecording: Bool { state == .recording }
    var isBusy: Bool { state == .transcribing }
    var isRequestingMicrophone: Bool { state == .requestingMicrophone }

    func toggleRecording() {
        isRecording ? stopAndTranscribe() : startRecording()
    }

    func startRecording() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            state = .requestingMicrophone
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted {
                        self.startRecording()
                    } else {
                        self.state = .failed("Microphone access is required for a live test.")
                    }
                }
            }
            return
        case .denied, .restricted:
            state = .failed("Allow Microphone for Oratype in System Settings, then try again.")
            return
        @unknown default:
            state = .failed("Microphone availability could not be determined.")
            return
        }
        do {
            guard let applicationSupportURL = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first else {
                state = .failed("Could not prepare local test storage.")
                return
            }
            let recordingsURL = applicationSupportURL
                .appendingPathComponent("WhisperDictation", isDirectory: true)
                .appendingPathComponent("recordings", isDirectory: true)
            try FileManager.default.createDirectory(at: recordingsURL, withIntermediateDirectories: true)
            let url = recordingsURL.appendingPathComponent("dashboard-test-\(UUID().uuidString).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ]
            let newRecorder = try AVAudioRecorder(url: url, settings: settings)
            newRecorder.prepareToRecord()
            guard newRecorder.record() else {
                state = .failed("The microphone did not start recording.")
                return
            }
            transcript = ""
            transcriptionLatency = nil
            recordingURL = url
            recorder = newRecorder
            state = .recording
        } catch {
            state = .failed("Could not start the microphone test.")
        }
    }

    func stopAndTranscribe() {
        guard let recordingURL else { return }
        recorder?.stop()
        recorder = nil
        self.recordingURL = nil
        transcribeStartedAt = Date()
        state = .transcribing

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.sendToWhisper(recordingURL)
        }
    }

    private func sendToWhisper(_ audioURL: URL) {
        var request = URLRequest(url: serviceURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["audio": audioURL.path])

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            try? FileManager.default.removeItem(at: audioURL)
            DispatchQueue.main.async {
                guard let self else { return }
                self.transcriptionLatency = self.transcribeStartedAt.map { Date().timeIntervalSince($0) }
                guard error == nil,
                      let response = response as? HTTPURLResponse,
                      (200..<300).contains(response.statusCode),
                      let data,
                      let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let text = payload["text"] as? String,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    self.state = .failed("Whisper did not return a transcript. Check the local service and try again.")
                    return
                }
                self.transcript = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.state = .succeeded
            }
        }.resume()
    }

}

@main
private struct DictationControlApp: App {
    @StateObject private var store = AnalyticsStore()

    var body: some Scene {
        WindowGroup("Oratype") {
            DashboardView()
                .environmentObject(store)
                .frame(minWidth: 1180, minHeight: 760)
        }
        .windowResizability(.contentMinSize)
    }
}

private enum HistoryDeliveryFilter: String, CaseIterable, Identifiable {
    case all
    case pasted
    case copied

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .pasted: return "Pasted"
        case .copied: return "Copied"
        }
    }

    func matches(_ delivery: String) -> Bool {
        switch self {
        case .all: return true
        case .pasted: return delivery == "pasted"
        case .copied: return delivery.hasPrefix("copied_")
        }
    }
}

private enum TimesheetRange: String, CaseIterable, Identifiable {
    case day
    case week

    var id: String { rawValue }

    var title: String {
        switch self {
        case .day: return "Day"
        case .week: return "Week"
        }
    }
}

private enum SidebarDestination: String, CaseIterable, Identifiable, Hashable {
    case dashboard
    case activity
    case timesheet
    case workLog
    case tips
    case history
    case settings
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return "Overview"
        case .activity: return "Dictation"
        case .timesheet: return "Workday"
        case .workLog: return "Logbook"
        case .tips: return "Tips"
        case .history: return "Archive"
        case .settings: return "Settings"
        case .system: return "System"
        }
    }

    var subtitle: String {
        switch self {
        case .dashboard: return "Today's operation"
        case .activity: return "Recent capture and delivery"
        case .timesheet: return "Activity timeline and task context"
        case .workLog: return "Notes and dictated context"
        case .tips: return "Practical operation guidance"
        case .history: return "Searchable local transcripts"
        case .settings: return "Test and local controls"
        case .system: return "Service health and incident reports"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "square.grid.2x2.fill"
        case .activity: return "waveform"
        case .timesheet: return "calendar.badge.clock"
        case .workLog: return "doc.text.fill"
        case .tips: return "lightbulb.fill"
        case .history: return "archivebox.fill"
        case .settings: return "slider.horizontal.3"
        case .system: return "stethoscope"
        }
    }
}

private struct DashboardView: View {
    @EnvironmentObject private var store: AnalyticsStore
    @State private var showingClearConfirmation = false
    @State private var historySearch = ""
    @State private var selectedHistoryApp = "All apps"
    @State private var historyDeliveryFilter: HistoryDeliveryFilter = .all
    @State private var overviewRange: DashboardRange = .day
    @State private var timesheetRange: TimesheetRange = .day
    @State private var workNoteText = ""
    @State private var workNoteProject = ""
    @AppStorage("selectedDestination") private var selectedDestinationRaw = SidebarDestination.dashboard.rawValue
    @StateObject private var tester = DictationTestController()

    private let refreshTimer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            VStack(spacing: 0) {
                detailHeader
                Divider()
                currentPage
                    .id(activeDestination)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onAppear {
            store.reload()
        }
        .onReceive(refreshTimer) { _ in store.reload() }
        .alert("Clear local analytics?", isPresented: $showingClearConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) { store.clear() }
        } message: {
            Text("This permanently removes local time entries, labels, usage metrics, and saved transcript history from this Mac.")
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    store.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh local data")

                Button(role: .destructive) {
                    showingClearConfirmation = true
                } label: {
                    Image(systemName: "trash")
                }
                .help("Clear all local data")
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                AppBrandMark(size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Oratype")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Voice-powered work memory")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 16)

            List(selection: selectedDestinationBinding) {
                Section("Workspace") {
                    ForEach(SidebarDestination.allCases) { destination in
                        sidebarRow(destination)
                            .tag(destination)
                    }
                }
            }
            .listStyle(.sidebar)

            VStack(alignment: .leading, spacing: 5) {
                Label("On-device only", systemImage: "lock.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.green)
                Text("App activity and transcripts stay on this Mac.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
        .frame(minWidth: 205, idealWidth: 225, maxWidth: 250)
    }

    private var detailHeader: some View {
        HStack(spacing: 14) {
            Image(systemName: activeDestination.icon)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .background(Color.accentColor.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(activeDestination.title)
                    .font(.system(size: 18, weight: .semibold))
                Text(activeDestination == .dashboard ? "\(overviewRange.periodLabel.capitalized) performance" : activeDestination.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Label("On-device only", systemImage: "lock.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.green)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 16)
    }

    private var activeDestination: SidebarDestination {
        SidebarDestination(rawValue: selectedDestinationRaw) ?? .dashboard
    }

    private var selectedDestinationBinding: Binding<SidebarDestination?> {
        Binding(
            get: { SidebarDestination(rawValue: selectedDestinationRaw) },
            set: { selectedDestinationRaw = ($0 ?? .dashboard).rawValue }
        )
    }

    private func sidebarRow(_ destination: SidebarDestination) -> some View {
        HStack(spacing: 8) {
            Label(destination.title, systemImage: destination.icon)
            Spacer(minLength: 0)
            if let badge = sidebarBadge(for: destination) {
                Text(badge)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func sidebarBadge(for destination: SidebarDestination) -> String? {
        switch destination {
        case .dashboard, .tips, .settings:
            return nil
        case .activity:
            return store.todayEvents.isEmpty ? nil : "\(store.todayEvents.count)"
        case .timesheet:
            let duration = store.trackedDuration(for: .day)
            return duration > 0 ? durationLabel(duration) : nil
        case .workLog:
            let count = store.dailyWorkLog().count
            return count > 0 ? "\(count)" : nil
        case .history:
            return store.history.isEmpty ? nil : "\(store.history.count)"
        case .system:
            return store.diagnosticIssues.isEmpty ? nil : "\(store.diagnosticIssues.count)"
        }
    }

    @ViewBuilder
    private var currentPage: some View {
        switch activeDestination {
        case .dashboard:
            dashboardPage
        case .activity:
            activityPage
        case .timesheet:
            timesheetPage
        case .workLog:
            workLogPage
        case .tips:
            tipsPage
        case .history:
            historyPage
        case .settings:
            settingsPage
        case .system:
            diagnosticsPage
        }
    }

    private var dashboardPage: some View {
        let summary = store.periodSummary(for: overviewRange)
        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                overviewRangePicker
                metrics(for: summary)
                overview(for: summary)
                HStack(alignment: .top, spacing: 20) {
                    recentSessions(for: summary)
                    VStack(alignment: .leading, spacing: 20) {
                        applicationUsage(for: summary)
                        dashboardSummary(for: summary)
                    }
                    .frame(width: 300)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(28)
        }
    }

    private var activityPage: some View {
        let summary = store.periodSummary(for: .week)
        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top, spacing: 20) {
                    overview(for: summary).frame(maxWidth: .infinity)
                    applicationUsage(for: summary).frame(maxWidth: .infinity)
                }
                activityFeed(entries: store.history, limit: 30, title: "Recent activity", subtitle: "Latest dictations, destinations, and delivery state")
            }
            .padding(28)
        }
    }

    private var timesheetPage: some View {
        ScrollView {
            timesheet.padding(28)
        }
    }

    private var workLogPage: some View {
        ScrollView {
            internalWorkLog.padding(28)
        }
    }

    private var tipsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 20) {
                    workflowTips.frame(maxWidth: .infinity)
                    liveSignals.frame(width: 330)
                }
                accuracyTips
            }
            .padding(28)
        }
    }

    private var historyPage: some View {
        ScrollView {
            transcriptHistory.padding(28)
        }
    }

    private var settingsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 20) {
                    dictationBehavior.frame(maxWidth: .infinity)
                    localDataPanel.frame(width: 330)
                }
                activityCapturePanel
                applicationIconPanel
                testPanel.frame(maxWidth: 520, alignment: .leading)
            }
            .padding(28)
        }
    }

    private var diagnosticsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 20) {
                    localServicePanel.frame(maxWidth: .infinity)
                    diagnosticsSummaryPanel.frame(width: 340)
                }
                localMLXAnalysisPanel
                diagnosticsTimeline
            }
            .padding(28)
        }
    }

    private var localServicePanel: some View {
        DashboardPanel(title: "Local transcription service", subtitle: "Live check of the background Whisper process") {
            HStack(spacing: 12) {
                Image(systemName: store.serviceHealth.icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(store.serviceHealth.tint)
                    .frame(width: 42, height: 42)
                    .background(store.serviceHealth.tint.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(store.serviceHealth.title)
                        .font(.system(size: 17, weight: .semibold))
                    Text(store.serviceHealth.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            Divider()

            HStack {
                Label("Local endpoint", systemImage: "network")
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                Text("127.0.0.1:5107")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if let checkedAt = store.serviceHealthCheckedAt {
                HStack {
                    Label("Last checked", systemImage: "clock")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Text(timeLabel(checkedAt))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var diagnosticsSummaryPanel: some View {
        DashboardPanel(title: "Reports", subtitle: "Local operational history") {
            StatusRow(
                icon: "exclamationmark.triangle.fill",
                title: "Issues recorded",
                value: "\(store.diagnosticIssues.count)",
                tint: store.diagnosticIssues.isEmpty ? .green : .orange
            )
            Divider()
            StatusRow(
                icon: "list.bullet.rectangle",
                title: "Events retained",
                value: "\(store.diagnostics.count)",
                tint: .blue
            )
            Divider()
            if let event = store.latestDiagnostic {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Latest report")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(event.message)
                        .font(.system(size: 11))
                        .lineLimit(2)
                }
            } else {
                Text("No reports recorded yet. Service events and failures will appear here automatically.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                store.revealLocalData()
            } label: {
                Label("Reveal raw reports", systemImage: "folder")
            }
            .buttonStyle(.bordered)
        }
    }

    private var localMLXAnalysisPanel: some View {
        DashboardPanel(title: "Timeline intelligence", subtitle: "Local Apple MLX labels for closed five-minute windows") {
            if let status = store.localMLXStatus {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 0) {
                        LocalMLXMetric(title: "Model", value: status.model, tint: .purple)
                        Divider().frame(height: 38)
                        LocalMLXMetric(title: "Cadence", value: "5 min", tint: .green)
                        Divider().frame(height: 38)
                        LocalMLXMetric(title: "Status", value: status.ready ? "Warm" : (status.loading == true ? "Warming" : "Ready on demand"), tint: status.ready ? .mint : .orange)
                    }

                    HStack(spacing: 10) {
                        Image(systemName: "lock.fill")
                            .foregroundStyle(.mint)
                        Text("Runs through \(status.provider) on this Mac. Timeline analysis stays local and does not call a cloud API.")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                    Text("The first background label loads the model once. Later labels normally return in about one to two seconds and never run while dictation is recording or transcribing.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("New activity windows retain the exact model used; older timeline entries are never relabeled.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small)
                    Text("Checking the local Apple MLX service.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var diagnosticsTimeline: some View {
        DashboardPanel(title: "System reports", subtitle: "Service starts, recovery events, and failures") {
            if store.diagnostics.isEmpty {
                Text("No system reports recorded yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(Array(store.diagnostics.prefix(100))) { event in
                    DiagnosticEventRow(event: event)
                    if event.id != store.diagnostics.prefix(100).last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    private var overviewRangePicker: some View {
        HStack(alignment: .firstTextBaseline) {
            SectionHeading(title: "Performance", detail: "Dictation and active-app data for the selected period")
            Spacer()
            Picker("Overview period", selection: $overviewRange) {
                ForEach(DashboardRange.allCases) { range in
                    Text(range.title).tag(range)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 290)
        }
    }

    private func metrics(for summary: DashboardPeriodSummary) -> some View {
        DashboardPanel(title: summary.range.title, subtitle: summary.range.periodLabel.capitalized) {
            VStack(spacing: 15) {
                HStack(spacing: 0) {
                    MetricStripItem(
                        icon: "mic.fill",
                        title: "Speech time",
                        value: preciseDurationLabel(summary.speechSeconds),
                        detail: "Recorded \(summary.range.periodLabel)",
                        accent: .teal
                    )
                    Divider().frame(height: 62)
                    MetricStripItem(
                        icon: "waveform",
                        title: "Dictations",
                        value: "\(summary.completedEvents.count)",
                        detail: completedDetail(for: summary),
                        accent: .orange
                    )
                    Divider().frame(height: 62)
                    MetricStripItem(
                        icon: "textformat",
                        title: "Words",
                        value: "\(summary.wordCount)",
                        detail: averageWordsDetail(for: summary),
                        accent: .blue
                    )
                    Divider().frame(height: 62)
                    MetricStripItem(
                        icon: "keyboard",
                        title: "Typing saved",
                        value: preciseDurationLabel(summary.estimatedTypingTimeSavedSeconds),
                        detail: "Estimate at 40 wpm",
                        accent: .purple
                    )
                }
                Divider()
                HStack(spacing: 10) {
                    CompactMetric(icon: "clock.fill", label: "Avg session", value: averageSpeechLabel(for: summary), tint: .teal)
                    CompactMetric(icon: "speedometer", label: "Speech pace", value: wordsPerMinuteLabel(for: summary), tint: .blue)
                    CompactMetric(icon: "desktopcomputer", label: "Active app time", value: preciseDurationLabel(summary.activitySeconds), tint: .orange)
                    CompactMetric(icon: "bolt.fill", label: "First text", value: latencyLabel(summary.averageLatency), tint: .pink)
                }
            }
        }
    }

    private var timesheet: some View {
        let entries = store.workdayEntries(for: timesheetRange)
        let contextlessEntries = entries.filter { !$0.hasContext }
        let contextlessDuration = contextlessEntries.reduce(0) { $0 + $1.durationSeconds }
        let coverage = store.contextCoverage(for: entries)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeading(title: "Workday", detail: workdayDetail(entries: entries, coverage: coverage))
                Spacer()
                Picker("Timesheet range", selection: $timesheetRange) {
                    ForEach(TimesheetRange.allCases) { range in
                        Text(range.title).tag(range)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 150)
            }

            HStack(spacing: 10) {
                CompactMetric(
                    icon: "clock.fill",
                    label: "Active time",
                    value: preciseDurationLabel(entries.reduce(0) { $0 + $1.durationSeconds }),
                    tint: .orange
                )
                CompactMetric(
                    icon: "text.bubble.fill",
                    label: "Context coverage",
                    value: contextCoverageLabel(coverage),
                    tint: .teal
                )
                CompactMetric(
                    icon: "square.stack.3d.up.fill",
                    label: "Time blocks",
                    value: "\(entries.count)",
                    tint: .blue
                )
                CompactMetric(
                    icon: "app.fill",
                    label: "Active apps",
                    value: "\(store.activeApplicationCount(for: timesheetRange))",
                    tint: .pink
                )
            }
            .padding(.horizontal, 4)

            HStack(alignment: .top, spacing: 20) {
                DashboardPanel(title: "Timeline", subtitle: "App time with local dictation and note context") {
                    if entries.isEmpty {
                        EmptyState(
                            icon: "calendar.badge.clock",
                            title: "No active time yet",
                            detail: "Timeline entries appear after a tracked app is active."
                        )
                        .frame(maxWidth: .infinity, minHeight: 300)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                    WorkdayTimelineRow(entry: entry) { assignment in
                                        store.setAssignment(assignment, for: entry.id)
                                    }
                                if index < entries.count - 1 {
                                        Divider().padding(.leading, 104)
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 470)
                    }
                }
                .frame(maxWidth: .infinity)

                DashboardPanel(title: "Needs context", subtitle: "Blocks without a project, dictation, or note") {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(preciseDurationLabel(contextlessDuration))
                            .font(.system(size: 30, weight: .semibold, design: .rounded))
                        Text("\(contextlessEntries.count) time block\(contextlessEntries.count == 1 ? "" : "s")")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        Divider()

                        if contextlessEntries.isEmpty && !entries.isEmpty {
                            Label("Every block has local context", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.green)
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(contextlessEntries.prefix(8)) { entry in
                                    WorkdayNeedsContextRow(entry: entry)
                                }
                            }
                        }

                        Spacer(minLength: 0)
                        Text("Project labels and context remain on this Mac.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(minHeight: 300, alignment: .top)
                }
                .frame(width: 310)
            }
        }
    }

    private var internalWorkLog: some View {
        let items = store.dailyWorkLog()

        return HStack(alignment: .top, spacing: 20) {
            DashboardPanel(title: "Logbook", subtitle: "Daily context from local dictation and your notes") {
                HStack {
                    Text("\(items.count) context item\(items.count == 1 ? "" : "s") today")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    IconAction(icon: "doc.on.doc", help: "Copy today's logbook") {
                        copyToClipboard(store.dailyBrief())
                    }
                }

                if items.isEmpty {
                    EmptyState(
                        icon: "text.badge.plus",
                        title: "No context yet",
                        detail: "Dictated highlights and quick notes become a private daily log here."
                    )
                    .frame(maxWidth: .infinity, minHeight: 170)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(items.prefix(12).enumerated()), id: \.element.id) { index, item in
                            DailyWorkLogRow(item: item) { noteID in
                                store.deleteWorkNote(noteID)
                            }
                            if index < min(items.count, 12) - 1 {
                                Divider().padding(.leading, 38)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)

            DashboardPanel(title: "Add note", subtitle: "Private context for today") {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("What did you work on?", text: $workNoteText, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(3...6)
                    TextField("Project or label (optional)", text: $workNoteProject)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        store.addWorkNote(workNoteText, projectLabel: workNoteProject)
                        workNoteText = ""
                        workNoteProject = ""
                    } label: {
                        Label("Add local note", systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(workNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Divider()

                    Text("Logbook adds project context and notes. Archive remains the place for full raw transcripts. Nothing is uploaded automatically.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 310)
        }
    }

    private func overview(for summary: DashboardPeriodSummary) -> some View {
        DashboardPanel(title: "Activity trend", subtitle: "Dictation volume and recorded speech \(summary.range.periodLabel)") {
            HStack(alignment: .top, spacing: 20) {
                PeriodActivityTrend(range: summary.range, events: summary.events)
                    .frame(maxWidth: .infinity)
                Divider().frame(height: 142)
                PeriodSpeechTrend(range: summary.range, events: summary.events)
                    .frame(maxWidth: .infinity)
            }
            .frame(height: 142)
        }
    }

    private func dashboardSummary(for summary: DashboardPeriodSummary) -> some View {
        DashboardPanel(title: "Delivery health", subtitle: "Results \(summary.range.periodLabel)") {
            VStack(spacing: 0) {
                StatusRow(
                    icon: "checkmark.circle.fill",
                    title: "Direct paste",
                    value: deliveryDetail(for: summary),
                    tint: .green
                )
                Divider()
                StatusRow(
                    icon: "bolt.fill",
                    title: "First text",
                    value: latencyLabel(summary.averageLatency),
                    tint: .pink
                )
                Divider()
                StatusRow(
                    icon: "doc.on.clipboard.fill",
                    title: "Auto-paste",
                    value: store.automaticPasteEnabled ? "On" : "Copy only",
                    tint: store.automaticPasteEnabled ? .teal : .orange
                )
                Divider()
                StatusRow(
                    icon: "note.text",
                    title: "Top destination",
                    value: summary.applicationUsage.first?.applicationName ?? "No app yet",
                    tint: .orange
                )
            }
        }
    }

    private var testPanel: some View {
        DashboardPanel(title: "Test local dictation", subtitle: testSubtitle) {
            VStack(alignment: .leading, spacing: 12) {
                TestStateView(state: tester.state, latency: tester.transcriptionLatency)

                if tester.isRecording {
                    HStack(spacing: 7) {
                        Circle().fill(.red).frame(width: 8, height: 8)
                        Text("Recording from this Mac")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.red)
                    }
                }

                if !tester.transcript.isEmpty {
                    Text(tester.transcript)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        .lineLimit(4)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }

                Button(action: tester.toggleRecording) {
                    Label(testButtonTitle, systemImage: testButtonIcon)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(tester.isRecording ? .red : .accentColor)
                .disabled(tester.isBusy || tester.isRequestingMicrophone)

                if case .failed = tester.state {
                    Button("Open Microphone Settings", action: openMicrophoneSettings)
                        .buttonStyle(.borderless)
                        .font(.system(size: 11, weight: .medium))
                }
            }
        }
    }

    private var dictationBehavior: some View {
        DashboardPanel(title: "Dictation behavior", subtitle: "Applies on the next dictation") {
            VStack(alignment: .leading, spacing: 12) {
                Label("Start mode", systemImage: "hand.tap.fill")
                    .font(.system(size: 12, weight: .semibold))

                Picker(
                    "Start mode",
                    selection: Binding(
                        get: { store.activationMode },
                        set: { store.setActivationMode($0) }
                    )
                ) {
                    ForEach(DictationActivationMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(store.activationMode.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                Toggle(
                    "Paste automatically after a completed dictation",
                    isOn: Binding(
                        get: { store.automaticPasteEnabled },
                        set: { store.setAutomaticPasteEnabled($0) }
                    )
                )
                .toggleStyle(.switch)

                Text(store.automaticPasteEnabled
                    ? "The transcript is delivered once to the app that was active when you started dictating."
                    : "Completed dictations are copied to the clipboard without sending a paste command.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                Label("Press Escape while recording to discard without transcribing.", systemImage: "escape")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var activityCapturePanel: some View {
        DashboardPanel(title: "Activity capture", subtitle: "Evidence used to explain the Workday timeline") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(
                    "Record the focused window title",
                    isOn: Binding(
                        get: { store.detailedActivityCaptureEnabled },
                        set: { store.setDetailedActivityCaptureEnabled($0) }
                    )
                )
                .toggleStyle(.switch)

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "macwindow")
                        .foregroundStyle(.purple)
                        .frame(width: 20)
                    Text(store.detailedActivityCaptureEnabled
                        ? "Workday records the active app, time range, focused window title, interaction type, and any local dictation in that block. Typed keys and screenshots are not captured."
                        : "Workday records only the active app and time range. Turn this on to add document, tab, conversation-title, and interaction context where macOS exposes it.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                Label("Stored only in your local Oratype data folder", systemImage: "lock.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.green)
            }
        }
    }

    private var applicationIconPanel: some View {
        DashboardPanel(title: "App identity and icons", subtitle: "Recognized locally from installed Mac applications") {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "app.badge.checkmark")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.teal)
                    .frame(width: 34, height: 34)
                    .background(Color.teal.opacity(0.12), in: Circle())

                VStack(alignment: .leading, spacing: 5) {
                    Text("\(ApplicationIconCatalog.supportedApplicationCount) common Mac app identities")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Oratype matches bundle IDs and familiar names, then reads the icon directly from the app already installed on this Mac. Chrome and Brave web apps such as Gmail, Drive, Docs, Sheets, and Slides are included when installed.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            HStack {
                Label("No remote logo downloads", systemImage: "lock.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.green)
                Spacer()
                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
                } label: {
                    Label("Open Applications", systemImage: "folder")
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var localDataPanel: some View {
        DashboardPanel(title: "Local data", subtitle: "Stored only on this Mac") {
            VStack(alignment: .leading, spacing: 12) {
                StatusRow(
                    icon: "tray.full",
                    title: "Transcript archive",
                    value: "\(store.history.count) saved",
                    tint: .blue
                )
                Divider()
                StatusRow(
                    icon: "clock",
                    title: "Active-app segments",
                    value: "\(store.activity.count) recorded",
                    tint: .teal
                )
                Divider()
                Button {
                    store.revealLocalData()
                } label: {
                    Label("Reveal local data", systemImage: "folder")
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func recentSessions(for summary: DashboardPeriodSummary) -> some View {
        activityFeed(
            entries: summary.history,
            limit: 3,
            title: "Recent dictation",
            subtitle: summary.history.isEmpty ? "No dictations \(summary.range.periodLabel)" : "Latest delivery and destination \(summary.range.periodLabel)"
        )
    }

    private func activityFeed(
        entries: [DictationHistoryEntry],
        limit: Int,
        title: String,
        subtitle: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if entries.isEmpty {
                EmptyState(
                    icon: "waveform.badge.mic",
                    title: "No sessions recorded yet",
                    detail: "Your local usage metrics will appear after the first completed dictation."
                )
                .frame(maxWidth: .infinity, minHeight: 210)
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(entries.prefix(limit)) { entry in
                        RecentDictationRow(entry: entry)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var transcriptHistory: some View {
        DashboardPanel(
            title: "Transcript history",
            subtitle: store.history.isEmpty ? "Local transcripts will appear after the next dictation" : "Stored only on this Mac"
        ) {
            if store.history.isEmpty {
                EmptyState(
                    icon: "clock.arrow.circlepath",
                    title: "No saved transcripts yet",
                    detail: "Completed dictations are kept locally with delivery status and timing."
                )
                .frame(maxWidth: .infinity, minHeight: 170)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    historyFilters
                    if filteredHistory.isEmpty {
                        EmptyState(
                            icon: "line.3.horizontal.decrease.circle",
                            title: "No transcripts match these filters",
                            detail: "Adjust the app, delivery status, or search text."
                        )
                        .frame(maxWidth: .infinity, minHeight: 130)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(filteredHistory.prefix(50).enumerated()), id: \.element.id) { index, entry in
                                TranscriptHistoryRow(entry: entry)
                                if index < min(filteredHistory.count, 50) - 1 {
                                    Divider().padding(.leading, 38)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func applicationUsage(for summary: DashboardPeriodSummary) -> some View {
        DashboardPanel(title: "App usage", subtitle: "Where dictation started \(summary.range.periodLabel)") {
            if summary.applicationUsage.isEmpty {
                EmptyState(
                    icon: "app.badge",
                    title: "No app usage yet",
                    detail: "Your usage by app appears after the next completed dictation in this period."
                )
                .frame(maxWidth: .infinity, minHeight: 110)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(summary.applicationUsage.prefix(4).enumerated()), id: \.element.id) { index, item in
                        ApplicationUsageRow(item: item)
                        if index < min(summary.applicationUsage.count, 4) - 1 {
                            Divider().padding(.leading, 34)
                        }
                    }
                }
            }
        }
    }

    private var workflowTips: some View {
        DashboardPanel(title: "Use it cleanly", subtitle: "The controls that matter day to day") {
            VStack(alignment: .leading, spacing: 14) {
                TipRow(
                    icon: store.activationMode == .tapToDictate ? "hand.tap.fill" : "lock.fill",
                    tint: .green,
                    title: store.activationMode == .tapToDictate ? "Tap to dictate" : "Hold to lock",
                    detail: store.activationMode.detail
                )
                TipRow(icon: "escape", tint: .orange, title: "Discard safely", detail: "Press Escape at any point while recording to discard the current audio without transcribing it.")
                TipRow(icon: "doc.on.clipboard", tint: .teal, title: "Delivery behavior", detail: store.automaticPasteEnabled ? "The completed transcript pastes once into the app that was active when recording began." : "Completed transcripts stay on the clipboard until you paste them yourself.")
                TipRow(icon: "text.expand", tint: .blue, title: "Read long entries", detail: "Logbook and recent dictation rows expand in place. Archive always shows the full transcript.")
            }
            .padding(.top, 2)
        }
    }

    private var liveSignals: some View {
        DashboardPanel(title: "Live signals", subtitle: "What your local data says right now") {
            VStack(spacing: 0) {
                StatusRow(icon: "checkmark.circle.fill", title: "Recent delivery", value: recentDeliveryDetail, tint: .green)
                Divider()
                StatusRow(icon: "bolt.fill", title: "First text", value: latencyLabel(store.averageLatency), tint: .pink)
                Divider()
                StatusRow(icon: "app.fill", title: "Most used app", value: store.applicationUsage.first?.applicationName ?? "No app yet", tint: .blue)
                Divider()
                StatusRow(icon: "clock.fill", title: "Today's active time", value: preciseDurationLabel(store.trackedDuration(for: .day)), tint: .orange)
            }
        }
    }

    private var accuracyTips: some View {
        DashboardPanel(title: "Recognition quality", subtitle: "Small habits that improve local transcription") {
            VStack(alignment: .leading, spacing: 14) {
                TipRow(icon: "text.quote", tint: .blue, title: "Speak in complete clauses", detail: "Brief natural pauses give the model clear boundaries without needing commands or punctuation dictation.")
                TipRow(icon: "at", tint: .teal, title: "Handle names and acronyms", detail: "Say unfamiliar names slowly once, then continue at your normal pace. Review them in Archive when accuracy matters.")
                TipRow(icon: "waveform.path.ecg", tint: .orange, title: "Prioritize microphone distance", detail: "A closer microphone and less room noise improve recognition before any software adjustment does.")
                TipRow(icon: "timer", tint: .pink, title: latencyTipTitle, detail: latencyTipDetail)
            }
        }
    }

    private func completedDetail(for summary: DashboardPeriodSummary) -> String {
        "\(summary.completedEvents.count) completed"
    }

    private func averageWordsDetail(for summary: DashboardPeriodSummary) -> String {
        guard !summary.completedEvents.isEmpty else { return "Completed sessions" }
        let average = Double(summary.wordCount) / Double(summary.completedEvents.count)
        return "\(Int(average.rounded())) avg. per session"
    }

    private func averageSpeechLabel(for summary: DashboardPeriodSummary) -> String {
        guard let average = summary.averageSpeechSeconds else { return "--" }
        return preciseDurationLabel(average)
    }

    private func wordsPerMinuteLabel(for summary: DashboardPeriodSummary) -> String {
        guard let wordsPerMinute = summary.wordsPerMinute else { return "--" }
        return "\(wordsPerMinute) wpm"
    }

    private func deliveryDetail(for summary: DashboardPeriodSummary) -> String {
        guard !summary.history.isEmpty else { return "No deliveries" }
        return "\(summary.directPasteCount) of \(summary.history.count) direct"
    }

    private var recentDeliveryDetail: String {
        guard !store.recentDeliverySample.isEmpty else { return "No recent deliveries" }
        return "\(store.recentDirectPasteCount) of \(store.recentDeliverySample.count) direct"
    }

    private var latencyDetail: String {
        store.averageLatency == nil ? "Waiting for first session" : "Start to first text"
    }

    private var timesheetDetail: String {
        let duration = durationLabel(store.trackedDuration(for: timesheetRange))
        let apps = store.activeApplicationCount(for: timesheetRange)
        let topApplication = store.topApplication(for: timesheetRange) ?? "No app yet"
        return "\(duration) tracked across \(apps) app\(apps == 1 ? "" : "s") - top: \(topApplication)"
    }

    private func workdayDetail(entries: [WorkdayEntry], coverage: Double?) -> String {
        let duration = preciseDurationLabel(entries.reduce(0) { $0 + $1.durationSeconds })
        let topApplication = store.topApplication(for: timesheetRange) ?? "No app yet"
        let context = coverage.map { "\(Int(($0 * 100).rounded()))% with context" } ?? "No context yet"
        return "\(duration) active - \(context) - top: \(topApplication)"
    }

    private var historyFilters: some View {
        HStack(spacing: 10) {
            TextField("Search transcripts", text: $historySearch)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 300)

            Picker("Delivery", selection: $historyDeliveryFilter) {
                ForEach(HistoryDeliveryFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 245)

            Picker("App", selection: $selectedHistoryApp) {
                Text("All apps").tag("All apps")
                ForEach(store.applicationUsage) { item in
                    Text(item.applicationName).tag(item.applicationName)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: 220)

            Spacer(minLength: 0)
        }
    }

    private var filteredHistory: [DictationHistoryEntry] {
        store.history.filter { entry in
            let matchesApp = selectedHistoryApp == "All apps" || entry.targetApplicationName == selectedHistoryApp
            let matchesDelivery = historyDeliveryFilter.matches(entry.delivery)
            let query = historySearch.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchesSearch = query.isEmpty || entry.text.localizedCaseInsensitiveContains(query)
            return matchesApp && matchesDelivery && matchesSearch
        }
    }

    private var testSubtitle: String {
        switch tester.state {
        case .idle:
            return "Microphone to warm Whisper service"
        case .requestingMicrophone:
            return "Waiting for microphone approval"
        case .recording:
            return "Speak, then stop and transcribe"
        case .transcribing:
            return "Running locally"
        case .succeeded:
            return "Completed without pasting anywhere"
        case .failed:
            return "Needs attention"
        }
    }

    private var testButtonTitle: String {
        if tester.isRequestingMicrophone { return "Waiting for microphone approval" }
        return tester.isRecording ? "Stop and transcribe" : "Start microphone test"
    }

    private var testButtonIcon: String {
        if tester.isRequestingMicrophone { return "mic.badge.clock" }
        return tester.isRecording ? "stop.fill" : "mic.fill"
    }

    private var latencyTipTitle: String {
        guard let latency = store.averageLatency else { return "Watch first-text latency" }
        return latency < 0.8 ? "Latency is healthy" : "Improve first-text latency"
    }

    private var latencyTipDetail: String {
        guard let latency = store.averageLatency else { return "The dashboard will measure it after live dictation." }
        return latency < 0.8 ? "Your average is \(String(format: "%.2f", latency)) seconds." : "Start speaking after the recorder cue and keep phrases direct."
    }

    private func openMicrophoneSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func copyToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

private struct PeriodActivityTrend: View {
    let range: DashboardRange
    let events: [DictationAnalyticsEvent]

    var body: some View {
        let buckets = range.trendBuckets()
        let values = buckets.map { bucket in
            events.filter { $0.startedAt >= bucket.start && $0.startedAt < bucket.end }.count
        }
        let maximum = max(values.max() ?? 0, 1)
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(values.reduce(0, +))")
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                Text("dictations\n\(range.periodLabel)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 86, alignment: .leading)

            Divider().frame(height: 86)

            HStack(alignment: .bottom, spacing: buckets.count > 8 ? 7 : 12) {
                ForEach(Array(buckets.enumerated()), id: \.element.id) { index, bucket in
                    VStack(spacing: 6) {
                        Text(values[index] == 0 ? "-" : "\(values[index])")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(values[index] == 0 ? .tertiary : .secondary)
                        Capsule()
                            .fill(Color.secondary.opacity(0.12))
                            .frame(width: 18, height: 58)
                            .overlay(alignment: .bottom) {
                                Capsule()
                                    .fill(values[index] == 0 ? Color.clear : Color.accentColor)
                                    .frame(
                                        width: 18,
                                        height: max(5, 58 * CGFloat(values[index]) / CGFloat(maximum))
                                    )
                            }
                        Text(bucket.label)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

private struct PeriodSpeechTrend: View {
    let range: DashboardRange
    let events: [DictationAnalyticsEvent]

    var body: some View {
        let buckets = range.trendBuckets()
        let values = buckets.map { bucket in
            events
                .filter { $0.startedAt >= bucket.start && $0.startedAt < bucket.end }
                .reduce(0) { $0 + $1.durationSeconds }
        }
        let total = values.reduce(0, +)
        let maximum = max(values.max() ?? 0, 1)

        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(preciseDurationLabel(total))
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("speech\n\(range.periodLabel)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 86, alignment: .leading)

            Divider().frame(height: 86)

            HStack(alignment: .bottom, spacing: buckets.count > 8 ? 7 : 12) {
                ForEach(Array(buckets.enumerated()), id: \.element.id) { index, bucket in
                    VStack(spacing: 6) {
                        Text(values[index] == 0 ? "-" : "\u{2022}")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(values[index] == 0 ? .tertiary : .secondary)
                            .lineLimit(1)
                            .help("\(bucket.label): \(compactDuration(values[index])) of speech")
                        Capsule()
                            .fill(Color.secondary.opacity(0.12))
                            .frame(width: 18, height: 58)
                            .overlay(alignment: .bottom) {
                                Capsule()
                                    .fill(values[index] == 0 ? Color.clear : Color.teal)
                                    .frame(
                                        width: 18,
                                        height: max(5, 58 * CGFloat(values[index]) / CGFloat(maximum))
                                    )
                            }
                        Text(bucket.label)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func compactDuration(_ seconds: Double) -> String {
        if seconds < 60 { return "\(Int(seconds.rounded()))s" }
        return "\(Int((seconds / 60).rounded()))m"
    }
}

private struct TestStateView: View {
    let state: DictationTestController.State
    let latency: Double?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 20)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
    }

    private var icon: String {
        switch state {
        case .idle: return "mic"
        case .requestingMicrophone: return "mic.badge.clock"
        case .recording: return "record.circle.fill"
        case .transcribing: return "waveform.path"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch state {
        case .idle: return .blue
        case .requestingMicrophone: return .orange
        case .recording: return .red
        case .transcribing: return .orange
        case .succeeded: return .green
        case .failed: return .red
        }
    }

    private var message: String {
        switch state {
        case .idle:
            return "Record a short phrase. This test does not paste into another app."
        case .requestingMicrophone:
            return "Allow microphone access in the macOS prompt to start the live test."
        case .recording:
            return "Listening now. Stop when you have finished speaking."
        case .transcribing:
            return "The local Whisper model is transcribing your audio."
        case .succeeded:
            if let latency {
                return "Local transcript returned in \(String(format: "%.2f", latency)) seconds."
            }
            return "Local transcript completed."
        case .failed(let message):
            return message
        }
    }
}

private struct MetricCard: View {
    let title: String
    let value: String
    let detail: String
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 27, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(accent)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .topLeading) {
            Rectangle().fill(accent).frame(height: 3)
        }
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
    }
}

private struct MetricStripItem: View {
    let icon: String
    let title: String
    let value: String
    let detail: String
    let accent: Color

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 28, height: 28)
                .background(accent.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 25, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(accent)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 13)
        .padding(.vertical, 2)
    }
}

private struct CompactMetric: View {
    let icon: String
    let label: String
    let value: String
    let tint: Color

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 20, height: 20)
                .background(tint.opacity(0.12), in: Circle())
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LocalMLXMetric: View {
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
    }
}

private struct DashboardPanel<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.16), lineWidth: 1))
    }
}

private struct SectionHeading: View {
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
}

private struct IconAction: View {
    let icon: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .help(help)
    }
}

private struct StatusRow: View {
    let icon: String
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 24)
                .background(tint.opacity(0.12), in: Circle())
            Text(title).font(.system(size: 12, weight: .medium))
            Spacer()
            Text(value)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 9)
    }
}

private struct DiagnosticEventRow: View {
    let event: LocalDiagnosticEvent

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(tint.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                    Text(event.source.replacingOccurrences(of: "-", with: " ").capitalized)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Text(event.message)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(timeLabel(event.timestamp))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text(event.severity.uppercased())
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(tint.opacity(0.12), in: Capsule())
        }
        .padding(.vertical, 7)
    }

    private var title: String {
        switch event.code {
        case "mlx_metal_stream_failure": return "MLX Metal service restart"
        case "model_load_failed": return "Whisper model failed to load"
        case "transcription_runtime_error", "transcription_request_failed": return "Transcription failed"
        case "activity_analysis_failed": return "Activity analysis failed"
        case "service_starting": return "Service starting"
        case "service_ready": return "Service ready"
        case "controller_started": return "Dictation controller started"
        default: return event.code.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private var icon: String {
        if event.severity.caseInsensitiveCompare("error") == .orderedSame {
            return "exclamationmark.octagon.fill"
        }
        if event.severity.caseInsensitiveCompare("warning") == .orderedSame {
            return "exclamationmark.triangle.fill"
        }
        return event.code == "service_ready" ? "checkmark.circle.fill" : "info.circle.fill"
    }

    private var tint: Color {
        if event.severity.caseInsensitiveCompare("error") == .orderedSame { return .red }
        if event.severity.caseInsensitiveCompare("warning") == .orderedSame { return .orange }
        return event.code == "service_ready" ? .green : .blue
    }
}

private struct SessionRow: View {
    let event: DictationAnalyticsEvent

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: outcomeIcon)
                .foregroundStyle(outcomeColor)
                .frame(width: 26, height: 26)
                .background(outcomeColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(sessionLabel)
                    .font(.system(size: 12, weight: .medium))
                Text("\(event.wordCount) words  |  \(durationLabel(event.durationSeconds))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let latency = event.firstTextLatencySeconds {
                Text("\(String(format: "%.2f", latency))s")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 10)
    }

    private var outcomeIcon: String {
        event.outcome == "completed" ? "checkmark" : "exclamationmark"
    }

    private var outcomeColor: Color {
        event.outcome == "completed" ? .green : .orange
    }

    private var sessionLabel: String {
        event.outcome == "completed" ? timeLabel(event.startedAt) : event.outcome.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

private struct AppBrandMark: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: "DictationControlMark", withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: "waveform")
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.teal)
                    .frame(width: size, height: size)
                    .background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: size * 0.26))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
    }
}

private struct LocalApplicationBundle {
    let url: URL
    let bundleIdentifier: String?
    let normalizedName: String
}

private struct RecognizedApplication {
    let aliases: [String]
    let bundleIdentifiers: [String]
    let bundleNames: [String]
    let fallbackSymbol: String
}

private enum ApplicationIconCatalog {
    // This catalog contains common Mac developer, browser, communication, and
    // research apps. It is only used to locate an app the user already has.
    private static let entries: [RecognizedApplication] = [
        RecognizedApplication(aliases: ["oratype", "dictation control", "whisper dictation"], bundleIdentifiers: ["com.sz.dictationcontrol", "com.sz.whisperdictation"], bundleNames: ["Oratype Dashboard.app", "Oratype.app"], fallbackSymbol: "waveform"),
        RecognizedApplication(aliases: ["finder"], bundleIdentifiers: ["com.apple.finder"], bundleNames: ["Finder.app"], fallbackSymbol: "folder.fill"),
        RecognizedApplication(aliases: ["safari"], bundleIdentifiers: ["com.apple.Safari"], bundleNames: ["Safari.app"], fallbackSymbol: "safari.fill"),
        RecognizedApplication(aliases: ["google chrome", "chrome"], bundleIdentifiers: ["com.google.Chrome"], bundleNames: ["Google Chrome.app"], fallbackSymbol: "globe"),
        RecognizedApplication(aliases: ["brave browser", "brave"], bundleIdentifiers: ["com.brave.Browser"], bundleNames: ["Brave Browser.app"], fallbackSymbol: "shield.fill"),
        RecognizedApplication(aliases: ["arc"], bundleIdentifiers: ["company.thebrowser.Browser"], bundleNames: ["Arc.app"], fallbackSymbol: "arcade.stick"),
        RecognizedApplication(aliases: ["firefox"], bundleIdentifiers: ["org.mozilla.firefox"], bundleNames: ["Firefox.app"], fallbackSymbol: "flame.fill"),
        RecognizedApplication(aliases: ["comet", "perplexity"], bundleIdentifiers: ["ai.perplexity.comet"], bundleNames: ["Comet.app"], fallbackSymbol: "circle.lefthalf.filled"),
        RecognizedApplication(aliases: ["mail", "apple mail"], bundleIdentifiers: ["com.apple.mail"], bundleNames: ["Mail.app"], fallbackSymbol: "envelope.fill"),
        RecognizedApplication(aliases: ["gmail", "google mail"], bundleIdentifiers: ["com.google.Chrome.app.fmgjjmmmlfnkbppncabfkddbjimcfncm"], bundleNames: ["Gmail.app"], fallbackSymbol: "envelope.fill"),
        RecognizedApplication(aliases: ["google drive", "drive"], bundleIdentifiers: ["com.google.Chrome.app.aghbiahbpaijignceidepookljebhfak"], bundleNames: ["Google Drive.app"], fallbackSymbol: "externaldrive.fill"),
        RecognizedApplication(aliases: ["google docs", "docs"], bundleIdentifiers: ["com.google.Chrome.app.mpnpojknpmmopombnjdcgaaiekajbnjb"], bundleNames: ["Docs.app"], fallbackSymbol: "doc.text.fill"),
        RecognizedApplication(aliases: ["google sheets", "sheets"], bundleIdentifiers: ["com.google.Chrome.app.fhihpiojkbmbpdjeoajapmgkhlnakfjf"], bundleNames: ["Sheets.app"], fallbackSymbol: "tablecells.fill"),
        RecognizedApplication(aliases: ["google slides", "slides"], bundleIdentifiers: ["com.google.Chrome.app.kefjledonklijopmnomlcbpllchaibag"], bundleNames: ["Slides.app"], fallbackSymbol: "rectangle.on.rectangle"),
        RecognizedApplication(aliases: ["messages", "imessage"], bundleIdentifiers: ["com.apple.MobileSMS"], bundleNames: ["Messages.app"], fallbackSymbol: "message.fill"),
        RecognizedApplication(aliases: ["slack"], bundleIdentifiers: ["com.tinyspeck.slackmacgap"], bundleNames: ["Slack.app"], fallbackSymbol: "number"),
        RecognizedApplication(aliases: ["discord"], bundleIdentifiers: ["com.hnc.Discord"], bundleNames: ["Discord.app"], fallbackSymbol: "bubble.left.and.bubble.right.fill"),
        RecognizedApplication(aliases: ["notion"], bundleIdentifiers: ["notion.id"], bundleNames: ["Notion.app"], fallbackSymbol: "note.text"),
        RecognizedApplication(aliases: ["obsidian"], bundleIdentifiers: ["md.obsidian"], bundleNames: ["Obsidian.app"], fallbackSymbol: "diamond.fill"),
        RecognizedApplication(aliases: ["chatgpt", "openai", "codex", "chatgpt classic"], bundleIdentifiers: ["com.openai.codex", "com.openai.chat"], bundleNames: ["ChatGPT.app", "ChatGPT Classic.app"], fallbackSymbol: "sparkles"),
        RecognizedApplication(aliases: ["claude", "claude code"], bundleIdentifiers: ["com.anthropic.claudefordesktop"], bundleNames: ["Claude.app"], fallbackSymbol: "sun.max.fill"),
        RecognizedApplication(aliases: ["xcode"], bundleIdentifiers: ["com.apple.dt.Xcode"], bundleNames: ["Xcode.app"], fallbackSymbol: "hammer.fill"),
        RecognizedApplication(aliases: ["visual studio code", "vs code", "vscode"], bundleIdentifiers: ["com.microsoft.VSCode"], bundleNames: ["Visual Studio Code.app"], fallbackSymbol: "chevron.left.forwardslash.chevron.right"),
        RecognizedApplication(aliases: ["visual studio code insiders", "vscode insiders"], bundleIdentifiers: ["com.microsoft.VSCodeInsiders"], bundleNames: ["Visual Studio Code - Insiders.app"], fallbackSymbol: "chevron.left.forwardslash.chevron.right"),
        RecognizedApplication(aliases: ["cursor"], bundleIdentifiers: ["com.todesktop.230313mzl4w4u92"], bundleNames: ["Cursor.app"], fallbackSymbol: "cursorarrow.rays"),
        RecognizedApplication(aliases: ["pycharm"], bundleIdentifiers: ["com.jetbrains.pycharm"], bundleNames: ["PyCharm.app"], fallbackSymbol: "chevron.left.forwardslash.chevron.right"),
        RecognizedApplication(aliases: ["intellij idea", "intellij"], bundleIdentifiers: ["com.jetbrains.intellij"], bundleNames: ["IntelliJ IDEA.app"], fallbackSymbol: "chevron.left.forwardslash.chevron.right"),
        RecognizedApplication(aliases: ["webstorm"], bundleIdentifiers: ["com.jetbrains.WebStorm"], bundleNames: ["WebStorm.app"], fallbackSymbol: "chevron.left.forwardslash.chevron.right"),
        RecognizedApplication(aliases: ["zed"], bundleIdentifiers: ["dev.zed.Zed"], bundleNames: ["Zed.app"], fallbackSymbol: "text.cursor"),
        RecognizedApplication(aliases: ["terminal", "terminal app"], bundleIdentifiers: ["com.apple.Terminal"], bundleNames: ["Terminal.app"], fallbackSymbol: "terminal.fill"),
        RecognizedApplication(aliases: ["iterm", "iterm2"], bundleIdentifiers: ["com.googlecode.iterm2"], bundleNames: ["iTerm.app", "iTerm2.app"], fallbackSymbol: "terminal.fill"),
        RecognizedApplication(aliases: ["warp"], bundleIdentifiers: ["dev.warp.Warp-Stable"], bundleNames: ["Warp.app"], fallbackSymbol: "terminal.fill"),
        RecognizedApplication(aliases: ["ghostty"], bundleIdentifiers: ["com.mitchellh.ghostty"], bundleNames: ["Ghostty.app"], fallbackSymbol: "terminal.fill"),
        RecognizedApplication(aliases: ["wezterm"], bundleIdentifiers: ["com.github.wez.wezterm"], bundleNames: ["WezTerm.app"], fallbackSymbol: "terminal.fill"),
        RecognizedApplication(aliases: ["github desktop"], bundleIdentifiers: ["com.github.GitHubClient"], bundleNames: ["GitHub Desktop.app"], fallbackSymbol: "chevron.left.forwardslash.chevron.right"),
        RecognizedApplication(aliases: ["gitkraken"], bundleIdentifiers: ["com.axosoft.gitkraken"], bundleNames: ["GitKraken.app"], fallbackSymbol: "arrow.triangle.branch"),
        RecognizedApplication(aliases: ["sourcetree"], bundleIdentifiers: ["com.torusknot.SourceTreeNotMAS"], bundleNames: ["Sourcetree.app"], fallbackSymbol: "arrow.triangle.branch"),
        RecognizedApplication(aliases: ["tower"], bundleIdentifiers: ["com.fournova.Tower3"], bundleNames: ["Tower.app"], fallbackSymbol: "arrow.triangle.branch"),
        RecognizedApplication(aliases: ["postman"], bundleIdentifiers: ["com.postmanlabs.mac"], bundleNames: ["Postman.app"], fallbackSymbol: "paperplane.fill"),
        RecognizedApplication(aliases: ["insomnia"], bundleIdentifiers: ["com.konghq.insomnia"], bundleNames: ["Insomnia.app"], fallbackSymbol: "paperplane.fill"),
        RecognizedApplication(aliases: ["docker", "docker desktop"], bundleIdentifiers: ["com.docker.docker"], bundleNames: ["Docker.app"], fallbackSymbol: "shippingbox.fill"),
        RecognizedApplication(aliases: ["tableplus"], bundleIdentifiers: ["com.tinyapp.TablePlus"], bundleNames: ["TablePlus.app"], fallbackSymbol: "cylinder.fill"),
        RecognizedApplication(aliases: ["dbeaver", "dbeaver ultimate"], bundleIdentifiers: ["org.jkiss.dbeaver.core.product", "com.dbeaver.product.ultimate"], bundleNames: ["DBeaver.app", "DBeaverUltimate.app"], fallbackSymbol: "cylinder.fill"),
        RecognizedApplication(aliases: ["figma"], bundleIdentifiers: ["com.figma.Desktop"], bundleNames: ["Figma.app"], fallbackSymbol: "square.grid.2x2.fill"),
        RecognizedApplication(aliases: ["raycast"], bundleIdentifiers: ["com.raycast.macos"], bundleNames: ["Raycast.app"], fallbackSymbol: "command"),
        RecognizedApplication(aliases: ["1password"], bundleIdentifiers: ["com.1password.1password"], bundleNames: ["1Password.app"], fallbackSymbol: "key.fill"),
        RecognizedApplication(aliases: ["linear"], bundleIdentifiers: ["com.linear"], bundleNames: ["Linear.app"], fallbackSymbol: "line.3.horizontal"),
        RecognizedApplication(aliases: ["jira"], bundleIdentifiers: ["com.atlassian.Jira"], bundleNames: ["Jira.app"], fallbackSymbol: "checklist"),
        RecognizedApplication(aliases: ["calendar"], bundleIdentifiers: ["com.apple.iCal"], bundleNames: ["Calendar.app"], fallbackSymbol: "calendar"),
        RecognizedApplication(aliases: ["notes", "apple notes"], bundleIdentifiers: ["com.apple.Notes"], bundleNames: ["Notes.app"], fallbackSymbol: "note.text"),
        RecognizedApplication(aliases: ["microsoft teams", "teams"], bundleIdentifiers: ["com.microsoft.teams"], bundleNames: ["Microsoft Teams.app"], fallbackSymbol: "person.3.fill"),
        RecognizedApplication(aliases: ["zoom"], bundleIdentifiers: ["us.zoom.xos"], bundleNames: ["zoom.us.app"], fallbackSymbol: "video.fill")
    ]

    private static let applicationRoots: [URL] = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        URL(fileURLWithPath: "/System/Applications", isDirectory: true),
        URL(fileURLWithPath: "/System/Library/CoreServices", isDirectory: true),
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Applications", isDirectory: true)
    ]

    private static let localApplications: [LocalApplicationBundle] = {
        let fileManager = FileManager.default
        var results: [LocalApplicationBundle] = []
        var seenPaths = Set<String>()

        for root in applicationRoots where fileManager.fileExists(atPath: root.path) {
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else {
                continue
            }

            while let url = enumerator.nextObject() as? URL {
                let depth = url.pathComponents.count - root.pathComponents.count
                if depth > 2 {
                    enumerator.skipDescendants()
                    continue
                }
                guard url.pathExtension.caseInsensitiveCompare("app") == .orderedSame else {
                    continue
                }
                enumerator.skipDescendants()
                guard seenPaths.insert(url.path).inserted else { continue }
                results.append(
                    LocalApplicationBundle(
                        url: url,
                        bundleIdentifier: Bundle(url: url)?.bundleIdentifier,
                        normalizedName: normalizedKey(for: url.deletingPathExtension().lastPathComponent)
                    )
                )
            }
        }

        return results
    }()

    static func fallbackSymbol(
        bundleIdentifier: String?,
        applicationName: String?,
        defaultSymbol: String
    ) -> String {
        matchedEntry(bundleIdentifier: bundleIdentifier, applicationName: applicationName)?.fallbackSymbol ?? defaultSymbol
    }

    static var supportedApplicationCount: Int {
        entries.count
    }

    static func applicationImage(bundleIdentifier: String?, applicationName: String?) -> NSImage? {
        let entry = matchedEntry(bundleIdentifier: bundleIdentifier, applicationName: applicationName)
        let identifiers = [bundleIdentifier]
            .compactMap { $0 }
            + (entry?.bundleIdentifiers ?? [])

        for identifier in identifiers {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
                return NSWorkspace.shared.icon(forFile: url.path)
            }
        }

        if let application = localApplication(
            bundleIdentifier: bundleIdentifier,
            applicationName: applicationName,
            entry: entry
        ) {
            return NSWorkspace.shared.icon(forFile: application.url.path)
        }

        guard let applicationName else { return nil }
        let name = normalizedKey(for: applicationName)
        return NSWorkspace.shared.runningApplications.first {
            normalizedKey(for: $0.localizedName ?? "") == name
        }?.icon
    }

    private static func matchedEntry(
        bundleIdentifier: String?,
        applicationName: String?
    ) -> RecognizedApplication? {
        if let bundleIdentifier,
           let entry = entries.first(where: { $0.bundleIdentifiers.contains(bundleIdentifier) }) {
            return entry
        }
        guard let applicationName else { return nil }
        let name = normalizedKey(for: applicationName)
        return entries.first { entry in
            entry.aliases.contains { alias in
                let normalizedAlias = normalizedKey(for: alias)
                return name == normalizedAlias
                    || name.hasPrefix("\(normalizedAlias) ")
                    || name.hasSuffix(" \(normalizedAlias)")
                    || name.contains(" \(normalizedAlias) ")
            }
        }
    }

    private static func localApplication(
        bundleIdentifier: String?,
        applicationName: String?,
        entry: RecognizedApplication?
    ) -> LocalApplicationBundle? {
        let identifiers = [bundleIdentifier]
            .compactMap { $0 }
            + (entry?.bundleIdentifiers ?? [])
        if let application = localApplications.first(where: { application in
            guard let identifier = application.bundleIdentifier else { return false }
            return identifiers.contains(identifier)
        }) {
            return application
        }

        let bundleNames = (entry?.bundleNames ?? []).map {
            normalizedKey(for: URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent)
        }
        let applicationNameKey = applicationName.map(normalizedKey(for:))
        return localApplications.first { application in
            bundleNames.contains(application.normalizedName)
                || applicationNameKey == application.normalizedName
        }
    }

    private static func normalizedKey(for value: String) -> String {
        let sanitized = value
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
            .replacingOccurrences(of: ".app", with: " ")
        return sanitized
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

private struct ApplicationIcon: View {
    let bundleIdentifier: String?
    let applicationName: String?
    let fallbackSymbol: String
    let tint: Color

    init(
        bundleIdentifier: String?,
        applicationName: String? = nil,
        fallbackSymbol: String,
        tint: Color
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.applicationName = applicationName
        self.fallbackSymbol = fallbackSymbol
        self.tint = tint
    }

    var body: some View {
        Group {
            if isDictationControl {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.blue)
            } else if let applicationImage {
                Image(nsImage: applicationImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(3)
            } else {
                Image(systemName: resolvedFallbackSymbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tint)
            }
        }
        .frame(width: 26, height: 26)
        .background(tint.opacity(0.12), in: Circle())
    }

    private var isDictationControl: Bool {
        bundleIdentifier == DictationHistoryEntry.dashboardBundleIdentifier
            || bundleIdentifier == "com.sz.whisperdictation"
    }

    private var applicationImage: NSImage? {
        ApplicationIconCatalog.applicationImage(
            bundleIdentifier: bundleIdentifier,
            applicationName: applicationName
        )
    }

    private var resolvedFallbackSymbol: String {
        ApplicationIconCatalog.fallbackSymbol(
            bundleIdentifier: bundleIdentifier,
            applicationName: applicationName,
            defaultSymbol: fallbackSymbol
        )
    }
}

private struct RecentDictationRow: View {
    let entry: DictationHistoryEntry
    @State private var isExpanded = false
    @State private var showsExpansionControl = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ApplicationIcon(
                bundleIdentifier: entry.startedInDashboard
                    ? DictationHistoryEntry.dashboardBundleIdentifier
                    : entry.destinationBundleIdentifier,
                applicationName: entry.startedInDashboard ? "Oratype" : entry.destinationApplicationName,
                fallbackSymbol: entry.delivery == "pasted" ? "checkmark" : "doc.on.clipboard",
                tint: deliveryTint
            )
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    ActivityChip(text: timeLabel(entry.completedAt), tint: .secondary)
                    Text(destinationName)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    ActivityChip(text: deliveryLabel, tint: deliveryTint)
                }
                if entry.startedInDashboard {
                    Text("Started from Oratype")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Text(entry.text)
                    .font(.system(size: 12))
                    .lineLimit(isExpanded ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .background {
                        GeometryReader { proxy in
                            Color.clear
                                .onAppear { updateExpansionControl(for: proxy.size.width) }
                                .onChange(of: proxy.size.width) { _, width in
                                    updateExpansionControl(for: width)
                                }
                        }
                    }
                HStack(spacing: 6) {
                    ActivityChip(icon: "mic.fill", text: preciseDurationLabel(entry.durationSeconds), tint: .teal)
                    ActivityChip(icon: "bolt.fill", text: String(format: "%.2fs", entry.transcriptionLatencySeconds), tint: .pink)
                    Spacer(minLength: 0)
                    if showsExpansionControl {
                        IconAction(
                            icon: isExpanded ? "chevron.up" : "chevron.down",
                            help: isExpanded ? "Collapse transcript" : "Expand transcript"
                        ) {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                isExpanded.toggle()
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.11), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.14), radius: 3, y: 1)
    }

    private var destinationName: String {
        entry.destinationApplicationName ?? "No destination detected"
    }

    private var deliveryLabel: String {
        switch entry.delivery {
        case "pasted": return "Pasted"
        case "copied_auto_paste_disabled": return "Copied"
        default: return "Copied"
        }
    }

    private var deliveryTint: Color {
        entry.delivery == "pasted" ? .green : .orange
    }

    private func updateExpansionControl(for width: CGFloat) {
        let shouldShow = textNeedsExpansion(entry.text, width: width)
        guard showsExpansionControl != shouldShow else { return }
        showsExpansionControl = shouldShow
        if !shouldShow { isExpanded = false }
    }
}

private struct ActivityChip: View {
    let icon: String?
    let text: String
    let tint: Color

    init(icon: String? = nil, text: String, tint: Color) {
        self.icon = icon
        self.text = text
        self.tint = tint
    }

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(tint.opacity(0.12), in: Capsule())
    }
}

private struct TranscriptHistoryRow: View {
    let entry: DictationHistoryEntry

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ApplicationIcon(
                bundleIdentifier: entry.startedInDashboard
                    ? DictationHistoryEntry.dashboardBundleIdentifier
                    : entry.destinationBundleIdentifier,
                applicationName: entry.startedInDashboard ? "Oratype" : entry.destinationApplicationName,
                fallbackSymbol: deliveryIcon,
                tint: deliveryColor
            )

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(historyTimestamp(entry.completedAt))
                        .font(.system(size: 12, weight: .medium))
                    Text(deliveryLabel)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(deliveryColor)
                    Text("\(durationLabel(entry.durationSeconds))  |  \(String(format: "%.2fs", entry.transcriptionLatencySeconds))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Text(destinationLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(entry.text)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 8)

            IconAction(icon: "doc.on.doc", help: "Copy transcript") {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(entry.text, forType: .string)
            }
        }
        .padding(.vertical, 10)
    }

    private var deliveryLabel: String {
        switch entry.delivery {
        case "pasted": return "Pasted"
        case "copied_accessibility_required": return "Copied: access needed"
        case "copied_focus_changed": return "Copied: focus changed"
        case "copied_auto_paste_disabled": return "Copied: auto-paste off"
        default: return entry.delivery.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private var destinationLabel: String {
        if entry.startedInDashboard {
            return "No destination detected; started from Oratype."
        }
        let source = entry.targetApplicationName ?? "No destination detected"
        switch entry.delivery {
        case "pasted":
            let destination = entry.pastedApplicationName ?? source
            return "Started in \(source), pasted into \(destination)"
        case "copied_accessibility_required":
            return "Started in \(source); copied because Accessibility is off"
        case "copied_focus_changed":
            return "Started in \(source); copied because the active app changed"
        case "copied_auto_paste_disabled":
            return "Started in \(source); copied because automatic paste is off"
        default:
            return "Started in \(source)"
        }
    }

    private var deliveryIcon: String {
        entry.delivery == "pasted" ? "checkmark" : "doc.on.clipboard"
    }

    private var deliveryColor: Color {
        entry.delivery == "pasted" ? .green : .orange
    }
}

private struct ApplicationUsageRow: View {
    let item: ApplicationUsage

    var body: some View {
        HStack(spacing: 9) {
            ApplicationIcon(
                bundleIdentifier: item.bundleIdentifier,
                applicationName: item.applicationName,
                fallbackSymbol: "app.fill",
                tint: .teal
            )
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.applicationName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text("\(item.count)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help("\(item.count) dictation\(item.count == 1 ? "" : "s")")
        }
        .padding(.vertical, 7)
    }
}

private struct TimesheetRow: View {
    let entry: TimesheetEntry
    let saveAssignment: (String) -> Void
    @State private var assignment: String

    init(entry: TimesheetEntry, saveAssignment: @escaping (String) -> Void) {
        self.entry = entry
        self.saveAssignment = saveAssignment
        _assignment = State(initialValue: entry.assignment ?? "")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(timesheetTimeLabel(entry.startedAt))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .leading)

            ApplicationIcon(
                bundleIdentifier: entry.primaryApplicationBundleIdentifier,
                applicationName: entry.primaryApplication,
                fallbackSymbol: "app.fill",
                tint: .teal
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.primaryApplication)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(entry.applicationSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(durationLabel(entry.durationSeconds))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .trailing)

            TextField("Project / label", text: $assignment)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
                .frame(width: 180)
                .onSubmit(save)

            IconAction(icon: "checkmark", help: "Save project label", action: save)
        }
        .padding(.vertical, 8)
    }

    private func save() {
        saveAssignment(assignment)
    }
}

private struct WorkdayTimelineRow: View {
    let entry: WorkdayEntry
    let saveAssignment: (String) -> Void
    @State private var assignment: String

    init(entry: WorkdayEntry, saveAssignment: @escaping (String) -> Void) {
        self.entry = entry
        self.saveAssignment = saveAssignment
        _assignment = State(initialValue: entry.assignment ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(timeLabel(entry.startedAt))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                    Text("to \(timeLabel(endTime))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .frame(width: 80, alignment: .leading)

                ApplicationIcon(
                    bundleIdentifier: entry.primaryApplicationBundleIdentifier,
                    applicationName: entry.primaryApplication,
                    fallbackSymbol: "app.fill",
                    tint: .teal
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.primaryApplication)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Text(entry.applicationSummary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(preciseDurationLabel(entry.durationSeconds))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)
            }

            HStack(alignment: .top, spacing: 9) {
                Image(systemName: entry.contextIcon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(entry.contextTint)
                    .frame(width: 20, height: 20)
                    .background(entry.contextTint.opacity(0.12), in: Circle())

                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.contextTitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(entry.hasContext ? .primary : .secondary)
                    if let detail = entry.contextDetail {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                TextField("Project / task", text: $assignment)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                    .frame(width: 190)
                    .onSubmit(save)

                IconAction(icon: "checkmark", help: "Save project or task label", action: save)
            }
            .padding(.leading, 92)
        }
        .padding(.vertical, 11)
    }

    private var endTime: Date {
        Calendar.current.date(byAdding: .minute, value: 15, to: entry.startedAt) ?? entry.startedAt
    }

    private func save() {
        saveAssignment(assignment)
    }
}

private struct WorkdayNeedsContextRow: View {
    let entry: WorkdayEntry

    var body: some View {
        HStack(spacing: 8) {
            Text(timeLabel(entry.startedAt))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .leading)
            ApplicationIcon(
                bundleIdentifier: entry.primaryApplicationBundleIdentifier,
                applicationName: entry.primaryApplication,
                fallbackSymbol: "app.fill",
                tint: .orange
            )
            .frame(width: 22, height: 22)
            Text(entry.primaryApplication)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(preciseDurationLabel(entry.durationSeconds))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }
}

private struct UnassignedTimeRow: View {
    let entry: TimesheetEntry

    var body: some View {
        HStack(spacing: 8) {
            Text(timeLabel(entry.startedAt))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .leading)
            ApplicationIcon(
                bundleIdentifier: entry.primaryApplicationBundleIdentifier,
                applicationName: entry.primaryApplication,
                fallbackSymbol: "app.fill",
                tint: .orange
            )
            .frame(width: 22, height: 22)
            Text(entry.primaryApplication)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(durationLabel(entry.durationSeconds))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }
}

private struct DailyWorkLogRow: View {
    let item: DailyWorkLogItem
    let deleteWorkNote: (UUID) -> Void
    @State private var isExpanded = false
    @State private var showsExpansionControl = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ApplicationIcon(
                bundleIdentifier: item.bundleIdentifier,
                fallbackSymbol: icon,
                tint: tint
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(timeLabel(item.timestamp))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(item.title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                }
                Text(item.detail)
                    .font(.system(size: 12))
                    .lineLimit(isExpanded ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .background {
                        GeometryReader { proxy in
                            Color.clear
                                .onAppear { updateExpansionControl(for: proxy.size.width) }
                                .onChange(of: proxy.size.width) { _, width in
                                    updateExpansionControl(for: width)
                                }
                        }
                    }
                Text(item.metadata)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 8)

            VStack(spacing: 8) {
                if showsExpansionControl {
                    IconAction(
                        icon: isExpanded ? "chevron.up" : "chevron.down",
                        help: isExpanded ? "Collapse entry" : "Expand entry"
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            isExpanded.toggle()
                        }
                    }
                }

                if let workNoteID = item.workNoteID {
                    IconAction(icon: "trash", help: "Delete local work note") {
                        deleteWorkNote(workNoteID)
                    }
                }
            }
        }
        .padding(.vertical, 10)
    }

    private var icon: String {
        item.kind == .dictation ? "waveform" : "note.text"
    }

    private var tint: Color {
        item.kind == .dictation ? .blue : .orange
    }

    private func updateExpansionControl(for width: CGFloat) {
        let shouldShow = textNeedsExpansion(item.detail, width: width)
        guard showsExpansionControl != shouldShow else { return }
        showsExpansionControl = shouldShow
        if !shouldShow { isExpanded = false }
    }
}

private struct TipRow: View {
    let icon: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct EmptyState: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: icon).font(.system(size: 25)).foregroundStyle(.secondary)
            Text(title).font(.system(size: 13, weight: .medium))
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
        }
    }
}

private func durationLabel(_ seconds: Double) -> String {
    if seconds < 60 {
        return "\(Int(seconds.rounded()))s"
    }
    return String(format: "%.1fm", seconds / 60)
}

private func preciseDurationLabel(_ seconds: Double) -> String {
    let totalSeconds = max(0, Int(seconds.rounded()))
    let minutes = totalSeconds / 60
    let remainingSeconds = totalSeconds % 60
    if minutes == 0 {
        return "\(remainingSeconds)s"
    }
    return "\(minutes)m \(remainingSeconds)s"
}

private func textNeedsExpansion(_ text: String, width: CGFloat, lineLimit: Int = 2) -> Bool {
    guard width > 0, !text.isEmpty else { return false }
    let font = NSFont.systemFont(ofSize: 12)
    let bounds = (text as NSString).boundingRect(
        with: CGSize(width: width, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: [.font: font],
        context: nil
    )
    let lineHeight = font.ascender - font.descender + font.leading
    return Int(ceil(bounds.height / lineHeight)) > lineLimit
}

private func latencyLabel(_ latency: Double?) -> String {
    guard let latency else { return "--" }
    return String(format: "%.2fs", latency)
}

private func percentageLabel(_ value: Double?) -> String {
    guard let value else { return "--" }
    return "\(Int((value * 100).rounded()))%"
}

private func contextCoverageLabel(_ value: Double?) -> String {
    guard let value else { return "--" }
    return String(format: "%.1f%%", value * 100)
}

private func dateLabel(_ date: Date) -> String {
    date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
}

private func dayLabel(_ date: Date) -> String {
    date.formatted(.dateTime.weekday(.narrow))
}

private func timeLabel(_ date: Date) -> String {
    date.formatted(.dateTime.hour().minute())
}

private func historyTimestamp(_ date: Date) -> String {
    date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
}

private func timesheetTimeLabel(_ date: Date) -> String {
    date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
}
