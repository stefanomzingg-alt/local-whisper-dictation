import AppKit
import AVFoundation
import ApplicationServices
import Foundation

private let transcribeURL = URL(string: "http://127.0.0.1:5107/transcribe")!
private let lockDelay: TimeInterval = 1.5
private let activityContextCheckInterval: TimeInterval = 2
private let minimumActivityDuration: TimeInterval = 3
private let analysisWindowMinutes = 5
private let analysisMinimumActiveSeconds: TimeInterval = 60
private let analysisTimerInterval: TimeInterval = 30
private let analysisRetryDelay: TimeInterval = 5 * 60
private let analysisCloseDelay: TimeInterval = 30
private let dictationControlBundleIdentifier = "com.sz.dictationcontrol"
private let minimumFreeRecordingBytes: Int64 = 512 * 1024 * 1024

private enum DictationHotkey: String {
    case function = "Fn"
    case rightOption = "Right Option"
}

private enum DictationIndicator {
    case idle
    case listening
    case locked
    case transcribing

    var symbolName: String {
        switch self {
        case .idle: return "waveform"
        case .listening: return "mic.fill"
        case .locked: return "lock.fill"
        case .transcribing: return "waveform.path.ecg"
        }
    }

    var tint: NSColor {
        switch self {
        case .idle: return .secondaryLabelColor
        case .listening: return .systemRed
        case .locked: return .systemOrange
        case .transcribing: return .systemBlue
        }
    }

    var tooltip: String {
        switch self {
        case .idle: return "Local Dictation - hold Fn or Right Option; keep holding 1.5 seconds to lock"
        case .listening: return "Dictation is listening - release to send, or keep holding to lock"
        case .locked: return "Dictation is locked - tap Fn or Right Option once to send"
        case .transcribing: return "Dictation is transcribing locally"
        }
    }
}

private struct RecordingSession {
    let startedAt: Date
    let targetProcessIdentifier: pid_t
    let targetApplicationName: String?
    let targetBundleIdentifier: String?
}

private struct TranscriptDelivery {
    let outcome: String
    let pastedApplicationName: String?
    let pastedBundleIdentifier: String?
}

private enum DictationActivationMode: String, Codable {
    case holdToLock
    case tapToDictate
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

private struct ActiveApplication {
    let startedAt: Date
    let processIdentifier: pid_t
    let applicationName: String
    let bundleIdentifier: String?
    let windowTitle: String?
    let interactionRole: String?
}

private struct ActivityContext {
    let windowTitle: String?
    let interactionRole: String?
}

private struct ActivitySegment: Encodable {
    let id = UUID()
    let startedAt: Date
    let endedAt: Date
    let durationSeconds: Double
    let applicationName: String
    let bundleIdentifier: String?
    let windowTitle: String?
    let interactionRole: String?
    let onDeviceOnly = true
}

private struct StoredActivitySegment: Decodable {
    let startedAt: Date
    let endedAt: Date
    let applicationName: String
    let windowTitle: String?
    let interactionRole: String?
}

private struct AIAnalysisRecord: Codable, Identifiable {
    let id: String
    let startedAt: Date
    let endedAt: Date
    let activeSeconds: TimeInterval
    let summary: String
    let theme: String
    let suggestedProject: String?
    let confidence: Double
    let evidenceTitles: [String]
    let model: String
    let createdAt: Date
}

fileprivate struct LocalWindowAnalysisPayload: Encodable {
    struct TimeEntry: Encodable {
        let name: String
        let seconds: Int
    }

    let windowStart: String
    let windowEnd: String
    let activeSeconds: Int
    let applications: [TimeEntry]
    let windowTitles: [String]
    let interactionStates: [String]
    let knownProjectLabels: [String]
}

private struct DictationAnalyticsEvent: Encodable {
    let startedAt: Date
    let durationSeconds: Double
    let firstTextLatencySeconds: Double?
    let wordCount: Int
    let characterCount: Int
    let outcome: String
    let onDeviceOnly = true
}

private struct DictationHistoryEntry: Encodable {
    let id = UUID()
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
    let onDeviceOnly = true
}

private struct LocalDiagnosticEvent: Encodable {
    let timestamp: Date
    let severity: String
    let source: String
    let code: String
    let message: String
}

private let diagnosticsURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/WhisperDictation-debug.log")

private func diagnostic(_ message: String) {
    let timestamp = ISO8601DateFormatter().string(from: Date())
    let line = "\(timestamp) \(message)\n"
    let data = Data(line.utf8)
    try? FileManager.default.createDirectory(
        at: diagnosticsURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    if !FileManager.default.fileExists(atPath: diagnosticsURL.path) {
        FileManager.default.createFile(atPath: diagnosticsURL.path, contents: nil)
    }
    guard let handle = try? FileHandle(forWritingTo: diagnosticsURL) else { return }
    defer { try? handle.close() }
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: data)
}

private func appendLocalDiagnostic(
    severity: String,
    source: String = "dictation-controller",
    code: String,
    message: String
) {
    appendJSONLine(
        LocalDiagnosticEvent(
            timestamp: Date(),
            severity: severity,
            source: source,
            code: code,
            message: String(message.prefix(240))
        ),
        to: "diagnostics.jsonl"
    )
}

private func whisperApplicationSupportURL() throws -> URL {
    guard let applicationSupportURL = FileManager.default.urls(
        for: .applicationSupportDirectory,
        in: .userDomainMask
    ).first else {
        throw CocoaError(.fileNoSuchFile)
    }
    let whisperURL = applicationSupportURL.appendingPathComponent("WhisperDictation", isDirectory: true)
    try FileManager.default.createDirectory(at: whisperURL, withIntermediateDirectories: true)
    return whisperURL
}

private func localRecordingsURL() throws -> URL {
    let recordingsURL = try whisperApplicationSupportURL().appendingPathComponent("recordings", isDirectory: true)
    try FileManager.default.createDirectory(at: recordingsURL, withIntermediateDirectories: true)
    return recordingsURL
}

private func appendJSONLine<T: Encodable>(_ entry: T, to filename: String) {
    do {
        let outputURL = try whisperApplicationSupportURL().appendingPathComponent(filename)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var line = try encoder.encode(entry)
        line.append(0x0A)
        if !FileManager.default.fileExists(atPath: outputURL.path) {
            FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: outputURL)
        defer { try? handle.close() }
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: line)
    } catch {
        diagnostic("Could not write local dictation log: \(error.localizedDescription)")
    }
}

private func readJSONLines<T: Decodable>(_ type: T.Type, from filename: String) -> [T] {
    guard let supportURL = try? whisperApplicationSupportURL() else { return [] }
    let inputURL = supportURL.appendingPathComponent(filename)
    guard FileManager.default.fileExists(atPath: inputURL.path),
          let contents = try? String(contentsOf: inputURL, encoding: .utf8) else {
        return []
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return contents
        .split(whereSeparator: \.isNewline)
        .compactMap { try? decoder.decode(T.self, from: Data($0.utf8)) }
}

private func analysisBucketStart(for date: Date, calendar: Calendar) -> Date {
    var components = calendar.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute], from: date)
    components.minute = ((components.minute ?? 0) / analysisWindowMinutes) * analysisWindowMinutes
    components.second = 0
    return calendar.date(from: components) ?? date
}

private func analysisIdentifier(startedAt: Date) -> String {
    ISO8601DateFormatter().string(from: startedAt)
}

private enum LocalWindowAnalysisError: LocalizedError {
    case invalidResponse
    case requestFailed(Int)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "The local MLX service returned an invalid analysis response."
        case .requestFailed(let status): return "The local MLX service failed with HTTP \(status)."
        }
    }
}

private enum LocalMLXWindowAnalysisClient {
    static let model = "Qwen3-4B-MLX-4bit (local)"
    private static let endpoint = URL(string: "http://127.0.0.1:5108/analyze-window")!

    private struct Response: Decodable {
        let summary: String
        let theme: String
        let suggestedProject: String?
        let confidence: Double?
        let model: String?
    }

    fileprivate static func generate(
        payload: LocalWindowAnalysisPayload,
        startedAt: Date,
        endedAt: Date
    ) async throws -> AIAnalysisRecord {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(payload)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 95
        let (data, response) = try await URLSession(configuration: configuration).data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LocalWindowAnalysisError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw LocalWindowAnalysisError.requestFailed(http.statusCode) }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        let knownProject = decoded.suggestedProject.flatMap { candidate in
            payload.knownProjectLabels.first { $0.caseInsensitiveCompare(candidate) == .orderedSame }
        }
        return AIAnalysisRecord(
            id: analysisIdentifier(startedAt: startedAt),
            startedAt: startedAt,
            endedAt: endedAt,
            activeSeconds: TimeInterval(payload.activeSeconds),
            summary: String(decoded.summary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240)),
            theme: String(decoded.theme.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)),
            suggestedProject: knownProject,
            confidence: min(1, max(0, decoded.confidence ?? 0)),
            evidenceTitles: payload.windowTitles,
            model: decoded.model ?? model,
            createdAt: Date()
        )
    }
}

private enum ActivityAnalysisClient {
    static func generate(
        payload: LocalWindowAnalysisPayload,
        startedAt: Date,
        endedAt: Date
    ) async throws -> AIAnalysisRecord {
        return try await LocalMLXWindowAnalysisClient.generate(
            payload: payload,
            startedAt: startedAt,
            endedAt: endedAt
        )
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var overlay: DictationOverlay!
    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var recordingSession: RecordingSession?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var functionKeyHeld = false
    private var rightOptionKeyHeld = false
    private var activeHotkey: DictationHotkey?
    private var lockTask: DispatchWorkItem?
    private var lockHintTasks: [DispatchWorkItem] = []
    private var isRecording = false
    private var isLocked = false
    private var isTranscribing = false
    private var lastTranscript = ""
    private var workspaceObservers: [NSObjectProtocol] = []
    private var activityFlushTimer: Timer?
    private var analysisTimer: Timer?
    private var isAnalyzingActivity = false
    private var analysisAttempts: [String: Date] = [:]
    private var recentActivitySegments: [StoredActivitySegment] = []
    private var storedAnalysisIdentifiers = Set<String>()
    private var activeApplication: ActiveApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        overlay = DictationOverlay()
        configureStatusItem()
        installKeyboardMonitors()
        if detailedActivityCaptureEnabled {
            startActivityTracking()
        }
        diagnostic("Launched. microphone=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue) accessibility=\(AXIsProcessTrusted()) inputMonitoring=\(CGPreflightListenEventAccess())")
        appendLocalDiagnostic(
            severity: "info",
            code: "controller_started",
            message: "The menu-bar dictation controller started."
        )
        requestPermissions()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.overlay.showReadyPreview()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        cancelLockTasks()
        recorder?.stop()
        if detailedActivityCaptureEnabled {
            stopActivityTracking()
        }
    }

    private func configureStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setStatusIndicator(.idle)

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Choose Hold or Tap mode in Dictation Settings.", action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Detailed activity tracking is opt-in and local only.", action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Stop Locked Dictation", action: #selector(stopLockedDictation), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Paste Last Transcript", action: #selector(pasteLastTranscript), keyEquivalent: ""))
        let autoPasteItem = NSMenuItem(title: "Paste automatically", action: #selector(toggleAutomaticPaste(_:)), keyEquivalent: "")
        autoPasteItem.state = automaticPasteEnabled ? .on : .off
        menu.addItem(autoPasteItem)
        menu.addItem(NSMenuItem(title: "Preview Status Panel", action: #selector(previewStatusPanel), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Open Dictation Dashboard", action: #selector(openDashboard), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Request Dictation Permissions", action: #selector(requestPermissions), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Open Accessibility Settings", action: #selector(openAccessibilitySettings), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Open Microphone Settings", action: #selector(openMicrophoneSettings), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Quit Local Dictation", action: #selector(quit), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    private func setStatusIndicator(_ indicator: DictationIndicator) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        let image = NSImage(
            systemSymbolName: indicator.symbolName,
            accessibilityDescription: indicator.tooltip
        )?.withSymbolConfiguration(configuration)
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.contentTintColor = indicator.tint
        statusItem.button?.toolTip = indicator.tooltip
    }

    private func startActivityTracking() {
        let notificationCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                self?.handleActivatedApplication(notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            }
        )
        workspaceObservers.append(
            notificationCenter.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.pauseActivityTracking()
            }
        )
        workspaceObservers.append(
            notificationCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.resumeActivityTracking()
            }
        )
        loadAnalysisCaches()
        resumeActivityTracking()
        activityFlushTimer = Timer.scheduledTimer(withTimeInterval: activityContextCheckInterval, repeats: true) { [weak self] _ in
            self?.detectActivityContextChange()
        }
        analysisTimer = Timer.scheduledTimer(withTimeInterval: analysisTimerInterval, repeats: true) { [weak self] _ in
            self?.scheduleClosedWindowAnalysisIfNeeded()
        }
        diagnostic("Started local active-app tracking")
    }

    private func stopActivityTracking() {
        flushActivitySegment()
        activityFlushTimer?.invalidate()
        activityFlushTimer = nil
        analysisTimer?.invalidate()
        analysisTimer = nil
        let notificationCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach(notificationCenter.removeObserver)
        workspaceObservers.removeAll()
        activeApplication = nil
    }

    private func scheduleClosedWindowAnalysisIfNeeded() {
        guard !isAnalyzingActivity, !isRecording, !isTranscribing else { return }
        let calendar = Calendar.current
        let reference = Date().addingTimeInterval(-analysisCloseDelay)
        let windowEnd = analysisBucketStart(for: reference, calendar: calendar)
        guard let windowStart = calendar.date(byAdding: .minute, value: -analysisWindowMinutes, to: windowEnd) else {
            return
        }
        let identifier = analysisIdentifier(startedAt: windowStart)
        if let previousAttempt = analysisAttempts[identifier],
           Date().timeIntervalSince(previousAttempt) < analysisRetryDelay {
            return
        }
        if storedAnalysisIdentifiers.contains(identifier) {
            return
        }

        let prepared = analysisPayload(
            from: recentActivitySegments,
            windowStart: windowStart,
            windowEnd: windowEnd
        )
        guard prepared.activeSeconds >= analysisMinimumActiveSeconds,
              prepared.hasContext else {
            return
        }

        analysisAttempts[identifier] = Date()
        isAnalyzingActivity = true
        Task { @MainActor [weak self] in
            do {
                let record = try await ActivityAnalysisClient.generate(
                    payload: prepared.payload,
                    startedAt: windowStart,
                    endedAt: windowEnd
                )
                appendJSONLine(record, to: "ai-analysis.jsonl")
                self?.storedAnalysisIdentifiers.insert(record.id)
                diagnostic("Stored \(record.model) analysis for closed window \(identifier)")
                self?.isAnalyzingActivity = false
            } catch {
                diagnostic("Activity analysis did not complete for \(identifier): \(error.localizedDescription)")
                appendLocalDiagnostic(
                    severity: "warning",
                    code: "activity_analysis_failed",
                    message: "The closed activity window could not be analyzed: \(error.localizedDescription)"
                )
                self?.isAnalyzingActivity = false
            }
        }
    }

    private func analysisPayload(
        from records: [StoredActivitySegment],
        windowStart: Date,
        windowEnd: Date
    ) -> (payload: LocalWindowAnalysisPayload, activeSeconds: TimeInterval, hasContext: Bool) {
        var applicationDurations: [String: TimeInterval] = [:]
        var titles: [String] = []
        var interactionStates: [String] = []
        var seenTitles = Set<String>()
        var seenStates = Set<String>()
        var activeSeconds: TimeInterval = 0

        for record in records {
            let clippedStart = max(record.startedAt, windowStart)
            let clippedEnd = min(record.endedAt, windowEnd)
            guard clippedStart < clippedEnd else { continue }
            let duration = clippedEnd.timeIntervalSince(clippedStart)
            activeSeconds += duration
            applicationDurations[record.applicationName, default: 0] += duration
            if let title = record.windowTitle,
               seenTitles.insert(title).inserted {
                titles.append(String(title.prefix(180)))
            }
            if let role = record.interactionRole,
               seenStates.insert(role).inserted {
                interactionStates.append(role)
            }
        }

        let formatter = ISO8601DateFormatter()
        let applications = applicationDurations
            .map { LocalWindowAnalysisPayload.TimeEntry(name: $0.key, seconds: Int($0.value.rounded())) }
            .sorted { $0.seconds > $1.seconds }
            .prefix(6)
        let knownProjectLabels = Array(Set(readAssignmentsForAnalysis().values))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted()
            .prefix(24)
        return (
            LocalWindowAnalysisPayload(
                windowStart: formatter.string(from: windowStart),
                windowEnd: formatter.string(from: windowEnd),
                activeSeconds: Int(activeSeconds.rounded()),
                applications: Array(applications),
                windowTitles: Array(titles.prefix(10)),
                interactionStates: Array(interactionStates.prefix(5)),
                knownProjectLabels: Array(knownProjectLabels)
            ),
            activeSeconds,
            !titles.isEmpty || !interactionStates.isEmpty || applicationDurations.count > 1
        )
    }

    private func readAssignmentsForAnalysis() -> [String: String] {
        guard let supportURL = try? whisperApplicationSupportURL() else { return [:] }
        let assignmentsURL = supportURL.appendingPathComponent("time-assignments.json")
        guard let data = try? Data(contentsOf: assignmentsURL) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private func loadAnalysisCaches() {
        let cutoff = Date().addingTimeInterval(-TimeInterval(analysisWindowMinutes * 6 * 60))
        recentActivitySegments = readJSONLines(StoredActivitySegment.self, from: "activity.jsonl")
            .filter { $0.endedAt >= cutoff }
        storedAnalysisIdentifiers = Set(
            readJSONLines(AIAnalysisRecord.self, from: "ai-analysis.jsonl").map(\.id)
        )
    }

    private func retainRecentActivitySegments() {
        let cutoff = Date().addingTimeInterval(-TimeInterval(analysisWindowMinutes * 6 * 60))
        recentActivitySegments.removeAll { $0.endedAt < cutoff }
    }

    private func pauseActivityTracking() {
        flushActivitySegment()
        activeApplication = nil
        diagnostic("Paused active-app tracking for screen sleep")
    }

    private func resumeActivityTracking() {
        beginActivityTracking(for: NSWorkspace.shared.frontmostApplication)
    }

    private func handleActivatedApplication(_ application: NSRunningApplication?) {
        if let activeApplication,
           activeApplication.processIdentifier == application?.processIdentifier {
            return
        }
        flushActivitySegment()
        beginActivityTracking(for: application)
    }

    private func beginActivityTracking(for application: NSRunningApplication?) {
        guard let application,
              isTrackable(application),
              let applicationName = application.localizedName else {
            activeApplication = nil
            return
        }
        let context = capturedActivityContext(for: application)
        activeApplication = ActiveApplication(
            startedAt: Date(),
            processIdentifier: application.processIdentifier,
            applicationName: applicationName,
            bundleIdentifier: application.bundleIdentifier,
            windowTitle: context.windowTitle,
            interactionRole: context.interactionRole
        )
    }

    private func detectActivityContextChange() {
        guard let activeApplication,
              let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier == activeApplication.processIdentifier else {
            return
        }

        let observed = capturedActivityContext(for: frontmost)
        let titleChanged = observed.windowTitle != nil && observed.windowTitle != activeApplication.windowTitle
        let roleChanged = observed.interactionRole != nil && observed.interactionRole != activeApplication.interactionRole
        guard titleChanged || roleChanged else { return }

        flushActivitySegment(
            contextOverride: ActivityContext(
                windowTitle: activeApplication.windowTitle,
                interactionRole: activeApplication.interactionRole
            )
        )
        beginActivityTracking(for: frontmost)
    }

    private func flushActivitySegment(contextOverride: ActivityContext? = nil) {
        guard let activeApplication else { return }
        let endedAt = Date()
        let duration = endedAt.timeIntervalSince(activeApplication.startedAt)
        guard duration >= minimumActivityDuration else { return }
        let context = contextOverride ?? currentActivityContext(for: activeApplication)
        let windowTitle = context.windowTitle ?? activeApplication.windowTitle
        let interactionRole = context.interactionRole ?? activeApplication.interactionRole
        appendJSONLine(
            ActivitySegment(
                startedAt: activeApplication.startedAt,
                endedAt: endedAt,
                durationSeconds: duration,
                applicationName: activeApplication.applicationName,
                bundleIdentifier: activeApplication.bundleIdentifier,
                windowTitle: windowTitle,
                interactionRole: interactionRole
            ),
            to: "activity.jsonl"
        )
        recentActivitySegments.append(
            StoredActivitySegment(
                startedAt: activeApplication.startedAt,
                endedAt: endedAt,
                applicationName: activeApplication.applicationName,
                windowTitle: windowTitle,
                interactionRole: interactionRole
            )
        )
        retainRecentActivitySegments()
        self.activeApplication = ActiveApplication(
            startedAt: endedAt,
            processIdentifier: activeApplication.processIdentifier,
            applicationName: activeApplication.applicationName,
            bundleIdentifier: activeApplication.bundleIdentifier,
            windowTitle: windowTitle,
            interactionRole: interactionRole
        )
    }

    private func currentActivityContext(for application: ActiveApplication) -> ActivityContext {
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier == application.processIdentifier else {
            return ActivityContext(
                windowTitle: application.windowTitle,
                interactionRole: application.interactionRole
            )
        }
        let current = capturedActivityContext(for: frontmost)
        return ActivityContext(
            windowTitle: current.windowTitle ?? application.windowTitle,
            interactionRole: current.interactionRole ?? application.interactionRole
        )
    }

    private func capturedActivityContext(for application: NSRunningApplication?) -> ActivityContext {
        ActivityContext(
            windowTitle: capturedWindowTitle(for: application),
            interactionRole: capturedInteractionRole(for: application)
        )
    }

    private func capturedWindowTitle(for application: NSRunningApplication?) -> String? {
        guard detailedActivityCaptureEnabled,
              let application,
              AXIsProcessTrusted() else {
            return nil
        }
        let applicationElement = AXUIElementCreateApplication(application.processIdentifier)
        var focusedWindowValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            applicationElement,
            kAXFocusedWindowAttribute as CFString,
            &focusedWindowValue
        ) == .success,
        let focusedWindowValue else {
            return nil
        }
        guard CFGetTypeID(focusedWindowValue) == AXUIElementGetTypeID() else { return nil }
        let windowElement = unsafeBitCast(focusedWindowValue, to: AXUIElement.self)
        var titleValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            windowElement,
            kAXTitleAttribute as CFString,
            &titleValue
        ) == .success,
        let title = titleValue as? String else {
            return nil
        }
        let normalized = sanitizedActivityTitle(title)
        guard !normalized.isEmpty else { return nil }
        return normalized
    }

    private func sanitizedActivityTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let redactedValues = replacingMatches(
            in: trimmed,
            pattern: #"(?i)([?&](?:api[_-]?key|token|access[_-]?token|authorization|secret|password|signature|sig)=)[^&#\s]+"#,
            with: "$1<redacted>"
        )
        let withoutQueries = replacingMatches(
            in: redactedValues,
            pattern: #"(?i)(\b(?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[^\s?#]*)?)\?[^\s]*"#,
            with: "$1"
        )
        let withoutLongIdentifiers = replacingMatches(
            in: withoutQueries,
            pattern: #"\b(?:[A-Fa-f0-9]{32,}|[1-9A-HJ-NP-Za-km-z]{32,}|[A-Za-z0-9_-]{40,})\b"#,
            with: "<redacted-id>"
        )
        return replacingMatches(
            in: withoutLongIdentifiers,
            pattern: #"(?i)(Bearer\s+)[^\s]+"#,
            with: "$1<redacted>"
        )
    }

    private func replacingMatches(in value: String, pattern: String, with template: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return value }
        let range = NSRange(value.startIndex..., in: value)
        return expression.stringByReplacingMatches(in: value, options: [], range: range, withTemplate: template)
    }

    private func capturedInteractionRole(for application: NSRunningApplication?) -> String? {
        guard detailedActivityCaptureEnabled,
              let application,
              AXIsProcessTrusted() else {
            return nil
        }
        let applicationElement = AXUIElementCreateApplication(application.processIdentifier)
        var focusedElementValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            applicationElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElementValue
        ) == .success,
        let focusedElementValue,
        CFGetTypeID(focusedElementValue) == AXUIElementGetTypeID() else {
            return nil
        }
        let focusedElement = unsafeBitCast(focusedElementValue, to: AXUIElement.self)
        var roleValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            focusedElement,
            kAXRoleAttribute as CFString,
            &roleValue
        ) == .success,
        let role = roleValue as? String else {
            return nil
        }
        switch role {
        case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField":
            return "editing"
        case "AXWebArea":
            return "browsing"
        case kAXTableRole, kAXOutlineRole, kAXListRole, kAXScrollAreaRole:
            return "reviewing"
        case kAXButtonRole, kAXMenuItemRole, kAXToolbarRole:
            return "interacting"
        default:
            return nil
        }
    }

    private func isTrackable(_ application: NSRunningApplication) -> Bool {
        let ignoredBundleIdentifiers: Set<String> = [
            "com.sz.whisperdictation",
            "com.sz.dictationcontrol",
            "com.sz.worklog",
            "com.apple.dock",
            "com.apple.controlcenter",
            "com.apple.systemuiserver",
            "com.apple.notificationcenterui",
            "com.apple.loginwindow",
            "com.apple.SecurityAgent",
        ]
        return application.bundleIdentifier.map { !ignoredBundleIdentifiers.contains($0) } ?? false
    }

    private func installKeyboardMonitors() {
        let eventMask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: eventMask) { [weak self] event in
            DispatchQueue.main.async { self?.handleKeyEvent(event) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: eventMask) { [weak self] event in
            self?.handleKeyEvent(event)
            return event
        }
        diagnostic("Installed global and local keyboard monitors")
    }

    private func handleKeyEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 {
            cancelCurrentDictation()
            return
        }
        if event.type == .flagsChanged {
            let fnPressed = event.modifierFlags.contains(.function)
            if fnPressed && !functionKeyHeld {
                functionKeyHeld = true
                diagnostic("Fn pressed")
                handleHotkeyPress(.function)
            } else if !fnPressed && functionKeyHeld {
                functionKeyHeld = false
                diagnostic("Fn released")
                handleHotkeyRelease(.function)
            }

            let rightOptionPressed = event.keyCode == 61 && event.modifierFlags.contains(.option)
            if rightOptionPressed && !rightOptionKeyHeld {
                rightOptionKeyHeld = true
                diagnostic("Right Option pressed")
                handleHotkeyPress(.rightOption)
            } else if event.keyCode == 61 && !rightOptionPressed && rightOptionKeyHeld {
                rightOptionKeyHeld = false
                diagnostic("Right Option released")
                handleHotkeyRelease(.rightOption)
            }
        }
    }

    private func handleHotkeyPress(_ hotkey: DictationHotkey) {
        guard !isTranscribing else {
            overlay.show("Finishing the previous dictation", symbol: "hourglass")
            return
        }
        if isLocked {
            diagnostic("\(hotkey.rawValue) tapped to stop locked dictation")
            stopAndTranscribe()
            return
        }
        startRecording(hotkey: hotkey)
    }

    private func handleHotkeyRelease(_ hotkey: DictationHotkey) {
        guard !isTranscribing else { return }
        guard activeHotkey == hotkey else { return }
        if isLocked {
            activeHotkey = nil
            diagnostic("\(hotkey.rawValue) released while dictation remains locked")
            return
        }
        cancelLockTasks()
        stopAndTranscribe()
    }

    private func startRecording(hotkey: DictationHotkey) {
        guard !isRecording, !isTranscribing else { return }
        let microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        diagnostic("Start requested. microphone=\(microphoneStatus.rawValue)")
        guard microphoneStatus == .authorized else {
            overlay.show("Allow microphone access", symbol: "mic.slash")
            requestMicrophonePermission()
            return
        }
        do {
            let recordingsURL = try localRecordingsURL()
            let capacity = try recordingsURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let availableBytes = capacity.volumeAvailableCapacityForImportantUsage,
               availableBytes < minimumFreeRecordingBytes {
                diagnostic("Recording blocked: only \(availableBytes) bytes are free on the recording volume")
                overlay.show("Free disk space to record", symbol: "externaldrive.badge.exclamationmark")
                return
            }
            let filename = "dictation-\(UUID().uuidString).m4a"
            let audioURL = recordingsURL.appendingPathComponent(filename)
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ]
            let newRecorder = try AVAudioRecorder(url: audioURL, settings: settings)
            newRecorder.prepareToRecord()
            guard newRecorder.record() else {
                diagnostic("Recorder did not start")
                overlay.show("Could not start recording", symbol: "exclamationmark.triangle")
                return
            }
            recorder = newRecorder
            recordingURL = audioURL
            let targetApplication = NSWorkspace.shared.frontmostApplication
            // The dashboard is an internal control surface, not a text destination.
            // Keep its identity for the local history, but never paste back into it.
            let targetIsDashboard = targetApplication?.bundleIdentifier == dictationControlBundleIdentifier
            recordingSession = RecordingSession(
                startedAt: Date(),
                targetProcessIdentifier: targetIsDashboard ? 0 : targetApplication?.processIdentifier ?? 0,
                targetApplicationName: targetApplication?.localizedName,
                targetBundleIdentifier: targetApplication?.bundleIdentifier
            )
            activeHotkey = hotkey
            isRecording = true
            diagnostic("Recording started")
            if dictationActivationMode == .tapToDictate {
                isLocked = true
                setStatusIndicator(.locked)
                overlay.showLocked()
                diagnostic("Dictation started in tap mode")
            } else {
                setStatusIndicator(.listening)
                overlay.showListening(lockAfter: lockDelay)
                scheduleLock(for: hotkey)
            }
            NSSound.beep()
        } catch {
            diagnostic("Recording error: \(error.localizedDescription)")
            overlay.show("Recording error", symbol: "exclamationmark.triangle")
        }
    }

    private func scheduleLock(for hotkey: DictationHotkey) {
        cancelLockTasks()
        for delay in [0.45, 1.0] {
            let hint = DispatchWorkItem { [weak self] in
                guard let self,
                      self.isRecording,
                      !self.isLocked,
                      self.activeHotkey == hotkey,
                      self.isHotkeyHeld(hotkey) else {
                    return
                }
                self.overlay.showLockCountdown(remaining: max(0, lockDelay - delay))
            }
            lockHintTasks.append(hint)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: hint)
        }
        let task = DispatchWorkItem { [weak self] in
            guard let self,
                  self.isRecording,
                  self.activeHotkey == hotkey,
                  self.isHotkeyHeld(hotkey) else {
                return
            }
            self.isLocked = true
            self.setStatusIndicator(.locked)
            self.overlay.showLocked()
            diagnostic("Dictation locked after \(lockDelay)s hold")
            NSSound.beep()
        }
        lockTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + lockDelay, execute: task)
    }

    private func cancelLockTasks() {
        lockTask?.cancel()
        lockTask = nil
        lockHintTasks.forEach { $0.cancel() }
        lockHintTasks.removeAll()
    }

    private func isHotkeyHeld(_ hotkey: DictationHotkey) -> Bool {
        switch hotkey {
        case .function: return functionKeyHeld
        case .rightOption: return rightOptionKeyHeld
        }
    }

    private func stopAndTranscribe() {
        guard isRecording,
              !isTranscribing,
              let audioURL = recordingURL,
              let recordingSession else { return }
        diagnostic("Recording stopped; sending audio to local service")
        isTranscribing = true
        cancelLockTasks()
        recorder?.stop()
        recorder = nil
        recordingURL = nil
        self.recordingSession = nil
        activeHotkey = nil
        isRecording = false
        isLocked = false
        setStatusIndicator(.transcribing)
        overlay.showTranscribing()
        NSSound.beep()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.transcribe(audioURL: audioURL, recordingSession: recordingSession)
        }
    }

    private func transcribe(audioURL: URL, recordingSession: RecordingSession) {
        let transcriptionStartedAt = Date()
        var request = URLRequest(url: transcribeURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["audio": audioURL.path])

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            try? FileManager.default.removeItem(at: audioURL)
            DispatchQueue.main.async {
                guard let self else { return }
                let httpResponse = response as? HTTPURLResponse
                let serverError = data.flatMap { data in
                    (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
                }
                guard error == nil,
                      let httpResponse,
                      (200..<300).contains(httpResponse.statusCode),
                      let data,
                      let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let text = payload["text"] as? String,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    let statusCode = httpResponse?.statusCode.description ?? "none"
                    let errorDescription = error?.localizedDescription ?? serverError ?? "none"
                    diagnostic("Transcription failed. status=\(statusCode) error=\(errorDescription)")
                    appendLocalDiagnostic(
                        severity: "error",
                        code: "transcription_request_failed",
                        message: "Local transcription failed with status \(statusCode): \(errorDescription)"
                    )
                    self.appendFailureEvent(for: recordingSession)
                    let overlayMessage = httpResponse?.statusCode == 400
                        ? "Whisper couldn't read recording"
                        : "Whisper service unavailable"
                    self.overlay.show(overlayMessage, symbol: "exclamationmark.triangle")
                    self.finishTranscription()
                    return
                }
                diagnostic("Transcription completed")
                let transcript = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let latency = Date().timeIntervalSince(transcriptionStartedAt)
                let delivery = self.deliverTranscript(transcript, recordingSession: recordingSession)
                self.appendCompletedSession(
                    transcript,
                    recordingSession: recordingSession,
                    transcriptionLatency: latency,
                    delivery: delivery
                )
                self.finishTranscription()
            }
        }.resume()
    }

    private func finishTranscription() {
        isTranscribing = false
        setStatusIndicator(.idle)
    }

    private func deliverTranscript(_ text: String, recordingSession: RecordingSession) -> TranscriptDelivery {
        lastTranscript = text
        guard automaticPasteEnabled else {
            diagnostic("Automatic paste is disabled; copied transcript")
            copyToClipboard(text)
            overlay.show("Copied - paste when ready", symbol: "doc.on.clipboard")
            return TranscriptDelivery(
                outcome: "copied_auto_paste_disabled",
                pastedApplicationName: nil,
                pastedBundleIdentifier: nil
            )
        }
        guard AXIsProcessTrusted() else {
            diagnostic("Accessibility is not trusted; copied transcript")
            copyToClipboard(text)
            overlay.show("Copied - enable Accessibility to paste", symbol: "doc.on.clipboard")
            return TranscriptDelivery(
                outcome: "copied_accessibility_required",
                pastedApplicationName: nil,
                pastedBundleIdentifier: nil
            )
        }
        guard recordingSession.targetProcessIdentifier != 0,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == recordingSession.targetProcessIdentifier else {
            diagnostic("Target app focus changed; copied transcript")
            copyToClipboard(text)
            overlay.show("Copied - select a text field, then paste", symbol: "doc.on.clipboard")
            return TranscriptDelivery(
                outcome: "copied_focus_changed",
                pastedApplicationName: nil,
                pastedBundleIdentifier: nil
            )
        }
        let pastedApplication = NSWorkspace.shared.frontmostApplication
        paste(text)
        diagnostic("Pasted transcript")
        overlay.show("Pasted", symbol: "checkmark.circle")
        NSSound.beep()
        return TranscriptDelivery(
            outcome: "pasted",
            pastedApplicationName: pastedApplication?.localizedName,
            pastedBundleIdentifier: pastedApplication?.bundleIdentifier
        )
    }

    private func appendCompletedSession(
        _ text: String,
        recordingSession: RecordingSession,
        transcriptionLatency: TimeInterval,
        delivery: TranscriptDelivery
    ) {
        let completedAt = Date()
        let duration = completedAt.timeIntervalSince(recordingSession.startedAt)
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        appendJSONLine(
            DictationAnalyticsEvent(
                startedAt: recordingSession.startedAt,
                durationSeconds: duration,
                firstTextLatencySeconds: transcriptionLatency,
                wordCount: words,
                characterCount: text.count,
                outcome: "completed"
            ),
            to: "analytics.jsonl"
        )
        appendJSONLine(
            DictationHistoryEntry(
                startedAt: recordingSession.startedAt,
                completedAt: completedAt,
                durationSeconds: duration,
                transcriptionLatencySeconds: transcriptionLatency,
                text: text,
                delivery: delivery.outcome,
                targetApplicationName: recordingSession.targetApplicationName,
                targetBundleIdentifier: recordingSession.targetBundleIdentifier,
                pastedApplicationName: delivery.pastedApplicationName,
                pastedBundleIdentifier: delivery.pastedBundleIdentifier
            ),
            to: "history.jsonl"
        )
    }

    private func appendFailureEvent(for recordingSession: RecordingSession) {
        appendJSONLine(
            DictationAnalyticsEvent(
                startedAt: recordingSession.startedAt,
                durationSeconds: Date().timeIntervalSince(recordingSession.startedAt),
                firstTextLatencySeconds: nil,
                wordCount: 0,
                characterCount: 0,
                outcome: "transcription_failed"
            ),
            to: "analytics.jsonl"
        )
    }

    @objc private func pasteLastTranscript() {
        guard !lastTranscript.isEmpty else {
            overlay.show("No transcript yet", symbol: "doc")
            return
        }
        guard AXIsProcessTrusted() else {
            copyToClipboard(lastTranscript)
            overlay.show("Copied - enable Accessibility to paste", symbol: "doc.on.clipboard")
            return
        }
        paste(lastTranscript)
        overlay.show("Pasted last transcript", symbol: "checkmark.circle")
    }

    @objc private func stopLockedDictation() {
        guard isRecording, isLocked else {
            overlay.show("No locked dictation", symbol: "lock.open")
            return
        }
        diagnostic("Stopped locked dictation from menu")
        stopAndTranscribe()
    }

    @objc private func toggleAutomaticPaste(_ sender: NSMenuItem) {
        automaticPasteEnabled.toggle()
        sender.state = automaticPasteEnabled ? .on : .off
        diagnostic("Automatic paste set to \(automaticPasteEnabled)")
    }

    @objc private func previewStatusPanel() {
        overlay.showReadyPreview()
    }

    private func cancelCurrentDictation() {
        guard isRecording else { return }
        diagnostic("Dictation canceled with Escape")
        cancelLockTasks()
        recorder?.stop()
        recorder = nil
        if let recordingURL {
            try? FileManager.default.removeItem(at: recordingURL)
        }
        recordingURL = nil
        recordingSession = nil
        activeHotkey = nil
        isRecording = false
        isLocked = false
        setStatusIndicator(.idle)
        overlay.show("Dictation discarded", symbol: "xmark.circle")
    }

    private var automaticPasteEnabled: Bool {
        get {
            dictationSettings.automaticPasteEnabled
        }
        set {
            saveDictationSettings(
                DictationSettings(
                    automaticPasteEnabled: newValue,
                    activationMode: dictationActivationMode,
                    detailedActivityCaptureEnabled: detailedActivityCaptureEnabled
                )
            )
            UserDefaults.standard.set(newValue, forKey: "automaticPasteEnabled")
        }
    }

    private var dictationActivationMode: DictationActivationMode {
        dictationSettings.activationMode
    }

    private var detailedActivityCaptureEnabled: Bool {
        dictationSettings.detailedActivityCaptureEnabled
    }

    private var dictationSettings: DictationSettings {
        guard let settingsURL = try? whisperApplicationSupportURL().appendingPathComponent("settings.json"),
              let data = try? Data(contentsOf: settingsURL),
              let settings = try? JSONDecoder().decode(DictationSettings.self, from: data) else {
            return DictationSettings(
                automaticPasteEnabled: UserDefaults.standard.object(forKey: "automaticPasteEnabled") as? Bool ?? true
            )
        }
        return settings
    }

    private func saveDictationSettings(_ settings: DictationSettings) {
        do {
            let settingsURL = try whisperApplicationSupportURL().appendingPathComponent("settings.json")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(settings).write(to: settingsURL, options: .atomic)
        } catch {
            diagnostic("Could not save dictation settings: \(error.localizedDescription)")
        }
    }

    private func paste(_ text: String) {
        let pasteboard = NSPasteboard.general
        let previousItems = pasteboard.pasteboardItems?.map(copyPasteboardItem) ?? []
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let dictatedChangeCount = pasteboard.changeCount
        sendPasteCommand()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard pasteboard.changeCount == dictatedChangeCount else { return }
            pasteboard.clearContents()
            if !previousItems.isEmpty {
                pasteboard.writeObjects(previousItems)
            }
        }
    }

    private func copyPasteboardItem(_ item: NSPasteboardItem) -> NSPasteboardItem {
        let copy = NSPasteboardItem()
        for type in item.types {
            if let data = item.data(forType: type) {
                copy.setData(data, forType: type)
            }
        }
        return copy
    }

    private func copyToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func sendPasteCommand() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }

    @objc private func requestPermissions() {
        diagnostic("Permission request. microphone=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue) accessibility=\(AXIsProcessTrusted()) inputMonitoring=\(CGPreflightListenEventAccess())")
        requestMicrophonePermission()
        let accessibilityPromptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [accessibilityPromptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if !CGPreflightListenEventAccess() {
            diagnostic("Requesting Input Monitoring access")
            _ = CGRequestListenEventAccess()
        }
    }

    private func requestMicrophonePermission() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else { return }
        diagnostic("Requesting microphone access")
        NSApp.activate(ignoringOtherApps: true)
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            diagnostic("Microphone permission result: \(granted)")
        }
    }

    @objc private func openMicrophoneSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openDashboard() {
        let dashboardURL = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("Oratype Dashboard.app", isDirectory: true)
        NSWorkspace.shared.openApplication(at: dashboardURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error {
                diagnostic("Could not open dashboard: \(error.localizedDescription)")
            }
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

@main
private enum WhisperDictationApplication {
    private static let appDelegate = AppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.delegate = appDelegate
        app.run()
    }
}

private final class DictationOverlay {
    private let panel: NSPanel
    private let symbolView = NSImageView()
    private let symbolBackground = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private var hideTask: DispatchWorkItem?

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 364, height: 78),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true

        let effect = NSVisualEffectView(frame: panel.contentView?.bounds ?? .zero)
        effect.autoresizingMask = [.width, .height]
        effect.material = .hudWindow
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.masksToBounds = true
        panel.contentView = effect

        symbolBackground.frame = NSRect(x: 14, y: 17, width: 44, height: 44)
        symbolBackground.wantsLayer = true
        symbolBackground.layer?.cornerRadius = 22
        effect.addSubview(symbolBackground)

        symbolView.frame = NSRect(x: 25, y: 28, width: 22, height: 22)
        effect.addSubview(symbolView)

        titleLabel.frame = NSRect(x: 72, y: 41, width: 272, height: 18)
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .labelColor
        effect.addSubview(titleLabel)

        detailLabel.frame = NSRect(x: 72, y: 20, width: 272, height: 18)
        detailLabel.font = .systemFont(ofSize: 12, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        effect.addSubview(detailLabel)
    }

    func show(_ message: String, symbol: String) {
        present(
            title: message,
            detail: "Local Dictation",
            symbol: symbol,
            tint: .controlAccentColor,
            persistent: false
        )
    }

    func showReadyPreview() {
        present(
            title: "Dictation ready",
            detail: "Hold Fn or Right Option to begin",
            symbol: "mic.fill",
            tint: .systemGreen,
            persistent: false,
            displayDuration: 4
        )
    }

    func showListening(lockAfter: TimeInterval) {
        present(
            title: "Listening",
            detail: "Release to send - hold \(formatted(seconds: lockAfter)) to lock",
            symbol: "mic.fill",
            tint: .systemRed,
            persistent: true
        )
    }

    func showLockCountdown(remaining: TimeInterval) {
        present(
            title: "Locking",
            detail: "Keep holding - locks in \(formatted(seconds: remaining))",
            symbol: "lock.open.fill",
            tint: .systemOrange,
            persistent: true
        )
    }

    func showLocked() {
        present(
            title: "Hands-free listening",
            detail: "Tap Fn or Right Option once to send",
            symbol: "lock.fill",
            tint: .systemOrange,
            persistent: true
        )
    }

    func showTranscribing() {
        present(
            title: "Transcribing locally",
            detail: "Whisper is turning speech into text",
            symbol: "waveform.path.ecg",
            tint: .systemBlue,
            persistent: true
        )
    }

    private func present(
        title: String,
        detail: String,
        symbol: String,
        tint: NSColor,
        persistent: Bool,
        displayDuration: TimeInterval = 2
    ) {
        if NSApp.isHidden {
            NSApp.unhideWithoutActivation()
        }
        hideTask?.cancel()
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        let configuration = NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        symbolView.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: "\(title): \(detail)"
        )?.withSymbolConfiguration(configuration)
        symbolView.contentTintColor = tint
        symbolBackground.layer?.backgroundColor = tint.withAlphaComponent(0.18).cgColor
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let screen {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - 182, y: frame.maxY - 110))
        }
        panel.orderFrontRegardless()
        diagnostic("Overlay shown. title=\(title) appHidden=\(NSApp.isHidden) visible=\(panel.isVisible)")

        if !persistent {
            let task = DispatchWorkItem { [weak panel] in panel?.orderOut(nil) }
            hideTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + displayDuration, execute: task)
        }
    }

    private func formatted(seconds: TimeInterval) -> String {
        String(format: "%.1fs", max(0, seconds))
    }
}
