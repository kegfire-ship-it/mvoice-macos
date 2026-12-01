import Foundation

/// Anonymous usage statistics: counters and durations only.
///
/// What leaves the Mac (see `tools/stats-server/README.md` and Settings → «Что отправляется»):
/// a random install id (no link to a person, erased when statistics are turned off), app and
/// macOS version, chip, interface language, the install day, a snapshot of settings
/// (on/off flags and enum choices), per-day counters (dictations, seconds of speech, word
/// count, insertion outcomes, which screens and features were used) and onboarding/model
/// download events. Never: dictated text, audio, app or window names, file paths, names, email.
///
/// Counting is a dictionary increment under a lock, safe from any thread and never on the
/// dictation path's critical work. State lives in UserDefaults; sending happens in the
/// background a few times a day and resends today's running totals (the server keeps the
/// latest copy of each day).
nonisolated final class AnalyticsService: @unchecked Sendable {
    static let shared = AnalyticsService()

    static let endpoint: URL = {
        #if DEBUG
        // Local testing against tools/stats-server: MVOICE_STATS_ENDPOINT=http://127.0.0.1:8788/mvoice/stats/collect
        if let override = ProcessInfo.processInfo.environment["MVOICE_STATS_ENDPOINT"],
           let url = URL(string: override)
        {
            return url
        }
        #endif
        return URL(string: "https://maxkegfire.com/mvoice/stats/collect")!
    }()

    /// Same key as `SettingsStore.shareDetailedAnalytics` (default: on).
    static let enabledDefaultsKey = "ShareAnonymousAnalytics"
    static let sendInterval: TimeInterval = 3 * 60 * 60
    private static let stateKey = "MVUsageStatsState"
    private static let maxDays = 45
    private static let maxEvents = 300

    struct Event: Codable, Equatable {
        var id: String
        var date: String
        var name: String
        var props: [String: String]
    }

    struct State: Codable, Equatable {
        var installID: String?
        var days: [String: [String: Int]] = [:]
        var events: [Event] = []
        var lastSentAt: Date?
        /// The last body sent, shown verbatim in Settings.
        var lastPayload: String?
    }

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var state: State
    private var saveScheduled = false
    private var isSending = false
    private var timer: Timer?
    private let session: URLSession
    private let saveQueue = DispatchQueue(label: "com.kegfire.mvoice.stats", qos: .utility)
    /// Collected on the main actor right before each send (SettingsStore is main-actor only).
    @MainActor var settingsSnapshotProvider: (() -> [String: String])?

    init(defaults: UserDefaults = .standard, session: URLSession? = nil) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.stateKey),
           let decoded = try? JSONDecoder().decode(State.self, from: data)
        {
            self.state = decoded
        } else {
            self.state = State()
        }
        self.session = session ?? {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 30
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            configuration.waitsForConnectivity = false
            return URLSession(configuration: configuration)
        }()
    }

    // MARK: - On / off

    var isEnabled: Bool {
        guard !AppSlot.isTestHost else { return false }
        return self.defaults.object(forKey: Self.enabledDefaultsKey) as? Bool ?? true
    }

    /// Called by the Settings switch. Turning it off erases the install id and everything not sent.
    func setDetailedAnalyticsEnabled(_ enabled: Bool) {
        self.defaults.set(enabled, forKey: Self.enabledDefaultsKey)
        self.lock.lock()
        if enabled {
            if self.state.installID == nil { self.state.installID = UUID().uuidString.lowercased() }
        } else {
            self.state = State()
        }
        self.lock.unlock()
        self.scheduleSave()
        if enabled {
            self.recordEvent("stats_enabled", props: [:])
            self.count("app_active", setTo: 1)
        }
    }

    /// Body of the last successful send, or what the next send would look like.
    func lastPayloadForDisplay() -> String? {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.state.lastPayload
    }

    @MainActor
    func previewPayload() -> String {
        let body = self.makeBody(settings: self.settingsSnapshotProvider?() ?? [:])
        return Self.prettyJSON(body) ?? "{}"
    }

    // MARK: - Lifecycle

    @MainActor
    func bootstrap() {
        guard self.isEnabled else { return }
        self.ensureInstallID()
        self.count("app_launches")
        self.count("app_active", setTo: 1)
        // First send a little after launch, so it never competes with startup work.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { AnalyticsService.shared.sendIfNeeded() }
        self.timer?.invalidate()
        let timer = Timer(timeInterval: 30 * 60, repeats: true) { _ in
            Task { @MainActor in AnalyticsService.shared.sendIfNeeded() }
        }
        timer.tolerance = 5 * 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: - Counters

    /// Adds `amount` to today's counter `name` (or raises it to `setTo`).
    func count(_ name: String, by amount: Int = 1, setTo: Int? = nil) {
        guard self.isEnabled, let key = Self.counterKey(name) else { return }
        let day = Self.dayString(Date())
        self.lock.lock()
        if self.state.installID == nil { self.state.installID = UUID().uuidString.lowercased() }
        var counters = self.state.days[day] ?? [:]
        if let setTo {
            counters[key] = max(counters[key] ?? 0, setTo)
        } else {
            counters[key] = min((counters[key] ?? 0) &+ max(amount, 0), 1_000_000_000)
        }
        self.state.days[day] = counters
        if self.state.days.count > Self.maxDays {
            for old in self.state.days.keys.sorted().prefix(self.state.days.count - Self.maxDays) {
                self.state.days[old] = nil
            }
        }
        self.lock.unlock()
        self.scheduleSave()
    }

    private func recordEvent(_ name: String, props: [String: String]) {
        guard self.isEnabled else { return }
        let cleanProps = props.compactMapValues(Self.token)
        let event = Event(id: UUID().uuidString.lowercased(), date: Self.dayString(Date()), name: name, props: cleanProps)
        self.lock.lock()
        if self.state.installID == nil { self.state.installID = UUID().uuidString.lowercased() }
        self.state.events.append(event)
        if self.state.events.count > Self.maxEvents {
            self.state.events.removeFirst(self.state.events.count - Self.maxEvents)
        }
        self.lock.unlock()
        self.scheduleSave()
    }

    /// Records one active-user signal per local day.
    func recordAppActivity() {
        self.count("app_active", setTo: 1)
    }

    func recordFirstOpen() {
        self.recordEvent("first_open", props: [:])
    }

    /// One accepted dictation: counts it, its seconds of speech and its word count (never the words).
    func recordUsage(
        mode: AnalyticsUsageMode,
        transcriptionModel: AnalyticsModelDescriptor? = nil,
        aiModel: AnalyticsModelDescriptor? = nil,
        audioMilliseconds: Int? = nil,
        words: Int = 0
    ) {
        self.count("app_active", setTo: 1)
        self.count("dictations")
        if let audioMilliseconds, audioMilliseconds > 0 {
            self.count("dictation_audio_ms", by: audioMilliseconds)
        }
        if words > 0 { self.count("dictation_words", by: words) }
        if let transcriptionModel { self.count("model." + transcriptionModel.model) }
    }

    func recordEmptyDictation() { self.count("dictations_empty") }
    func recordCancelledDictation() { self.count("dictations_cancelled") }
    func recordFailedDictation() { self.count("dictations_failed") }

    func recordModelUsage(
        role: AnalyticsModelRole,
        mode: AnalyticsUsageMode,
        descriptor: AnalyticsModelDescriptor
    ) {}

    func recordInsertionLatency(
        path: AnalyticsInsertionPath,
        outcome: AnalyticsInsertionOutcome,
        requestMilliseconds: Int,
        readyMilliseconds: Int?,
        toggleStopMilliseconds: Int?
    ) {
        self.count("insert." + outcome.rawValue)
        self.count("insert_path." + path.rawValue)
    }

    func recordScreen(_ item: SidebarItem) {
        let name = switch item {
        case .history: "history"
        case .customDictionary: "dictionary"
        case .voiceEngine: "model"
        }
        self.count("screen." + name)
    }

    func recordSettingsTab(_ section: SettingsSection) {
        self.count("settings_tab." + section.rawValue)
    }

    func recordDictionaryReplacements(_ count: Int) {
        guard count > 0 else { return }
        self.count("dict_replacements", by: count)
    }

    func recordDictionarySuggestionShown() { self.count("dict_suggest_shown") }

    func recordDictionarySuggestionOutcome(_ outcome: AutomaticDictionarySuggestionOutcome) {
        let name = switch outcome {
        case .accepted: "accepted"
        case .ignored: "ignored"
        case .dismissed: "dismissed"
        case .timedOut: "timed_out"
        }
        self.count("dict_suggest." + name)
    }

    func recordHistoryCopy() { self.count("history_copy") }
    func recordPasteLast() { self.count("paste_last") }
    func recordSpokenSend() { self.count("spoken_send") }
    func recordFeedbackSent() { self.count("feedback_sent") }
    func recordScreenshot() { self.count("screenshots") }

    // MARK: - Onboarding and model downloads

    func recordOnboardingStarted(origin: AnalyticsOnboardingOrigin) {
        self.recordEvent("onboarding_started", props: ["origin": origin.rawValue])
    }

    func recordOnboardingStepViewed(_ step: AnalyticsOnboardingStep, origin: AnalyticsOnboardingOrigin) {
        self.recordEvent("onboarding_step_viewed", props: ["step": step.rawValue, "origin": origin.rawValue])
    }

    func recordOnboardingStepCompleted(
        _ step: AnalyticsOnboardingStep,
        outcome: AnalyticsOnboardingOutcome,
        origin: AnalyticsOnboardingOrigin,
        completesFlow: Bool = false
    ) {
        self.recordEvent("onboarding_step_completed", props: [
            "step": step.rawValue, "outcome": outcome.rawValue, "origin": origin.rawValue,
            "completes_flow": completesFlow ? "1" : "0",
        ])
        if completesFlow {
            self.recordEvent("onboarding_completed", props: ["origin": origin.rawValue])
        }
    }

    func recordOnboardingTryoutAttemptStarted(startMethod: AnalyticsOnboardingTryoutStartMethod) {
        self.recordEvent("onboarding_tryout_attempt", props: ["method": startMethod.rawValue])
    }

    func recordOnboardingTryoutAttemptResult(
        outcome: AnalyticsOnboardingTryoutOutcome,
        failureStage: AnalyticsOnboardingTryoutFailureStage? = nil
    ) {}

    func finishOnboardingTryout(
        outcome: AnalyticsOnboardingTryoutOutcome,
        failureStage: AnalyticsOnboardingTryoutFailureStage? = nil
    ) {
        var props = ["outcome": outcome.rawValue]
        if let failureStage { props["stage"] = failureStage.rawValue }
        self.recordEvent("onboarding_tryout_finished", props: props)
    }

    func skipOnboardingTryout(origin: AnalyticsOnboardingOrigin) {
        self.recordEvent("onboarding_tryout_finished", props: ["outcome": "skipped", "origin": origin.rawValue])
    }

    func recordModelDownloadStarted(
        id: UUID,
        descriptor: AnalyticsModelDescriptor,
        source: AnalyticsModelDownloadSource
    ) {}

    func recordModelDownloadFinished(
        id: UUID,
        descriptor: AnalyticsModelDescriptor,
        source: AnalyticsModelDownloadSource,
        outcome: AnalyticsModelDownloadOutcome,
        duration: TimeInterval?
    ) {
        // A cached model passes through the «downloading» phase in a blink while its files are
        // checked; only a real download (or a failure) is worth counting.
        if outcome == .succeeded, (duration ?? 0) < 2 { return }
        var props = [
            "model": descriptor.model, "provider": descriptor.provider,
            "source": source.rawValue, "outcome": outcome.rawValue,
        ]
        if let duration { props["duration_s"] = String(max(0, Int(duration.rounded()))) }
        self.recordEvent("model_download_finished", props: props)
    }

    // MARK: - Sending

    @MainActor
    func sendIfNeeded(force: Bool = false) {
        guard self.isEnabled else { return }
        self.lock.lock()
        let lastSentAt = self.state.lastSentAt
        let busy = self.isSending
        self.lock.unlock()
        if busy { return }
        if !force, let lastSentAt, Date().timeIntervalSince(lastSentAt) < Self.sendInterval { return }
        let settings = self.settingsSnapshotProvider?() ?? [:]
        let body = self.makeBody(settings: settings)
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else { return }
        let sentDays = Set((body["days"] as? [[String: Any]] ?? []).compactMap { $0["date"] as? String })
        let sentEvents = Set((body["events"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
        let today = Self.dayString(Date())
        self.lock.lock()
        self.isSending = true
        self.lock.unlock()

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        let pretty = Self.prettyJSON(body)
        let task = self.session.dataTask(with: request) { [weak self] _, response, _ in
            guard let self else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            self.lock.lock()
            self.isSending = false
            if status == 200 || status == 422 {
                // 422: the server will never take this body; drop it rather than resend forever.
                for day in sentDays where day < today {
                    self.state.days[day] = nil
                }
                self.state.events.removeAll { sentEvents.contains($0.id) }
                self.state.lastSentAt = Date()
                if status == 200 { self.state.lastPayload = pretty }
            }
            self.lock.unlock()
            self.scheduleSave()
            DebugLogger.shared.info("USAGE_STATS sent status=\(status) bytes=\(data.count)", source: "Analytics")
        }
        task.priority = URLSessionTask.lowPriority
        task.resume()
    }

    func makeBody(settings: [String: String]) -> [String: Any] {
        self.lock.lock()
        let snapshot = self.state
        self.lock.unlock()
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var body: [String: Any] = [
            "v": 1,
            "install_id": snapshot.installID ?? "",
            "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
            "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0",
            "os": "\(version.majorVersion).\(version.minorVersion)",
            "chip": Self.chip,
            "lang": Bundle.main.preferredLocalizations.first ?? "en",
            "settings": settings.compactMapValues(Self.token),
            "days": snapshot.days.keys.sorted().map { ["date": $0, "counters": snapshot.days[$0] ?? [:]] },
            "events": snapshot.events.map { ["id": $0.id, "date": $0.date, "name": $0.name, "props": $0.props] },
        ]
        if let firstOpen = AnalyticsIdentityStore.shared.firstOpenAt {
            body["install_date"] = Self.dayString(firstOpen)
        }
        return body
    }

    // MARK: - Helpers

    private func ensureInstallID() {
        self.lock.lock()
        let created = self.state.installID == nil
        if created { self.state.installID = UUID().uuidString.lowercased() }
        self.lock.unlock()
        if created { self.scheduleSave() }
    }

    private func scheduleSave() {
        self.lock.lock()
        if self.saveScheduled {
            self.lock.unlock()
            return
        }
        self.saveScheduled = true
        self.lock.unlock()
        self.saveQueue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.saveScheduled = false
            let snapshot = self.state
            self.lock.unlock()
            if let data = try? JSONEncoder().encode(snapshot) {
                self.defaults.set(data, forKey: Self.stateKey)
            }
        }
    }

    /// Lowercase token of [a-z0-9_.-], at most 40 characters: the only string shape the server keeps.
    static func token(_ value: String) -> String? {
        let lowered = value.lowercased().replacingOccurrences(of: " ", with: "_")
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789_.-")
        let filtered = String(lowered.filter { allowed.contains($0) }.prefix(40))
        guard let first = filtered.first, first.isLetter || first.isNumber else { return nil }
        return filtered
    }

    static func counterKey(_ name: String) -> String? {
        guard let dot = name.firstIndex(of: ".") else { return token(name) }
        let prefix = name[..<dot]
        guard let suffix = token(String(name[name.index(after: dot)...])) else { return nil }
        return "\(prefix).\(suffix)"
    }

    static func dayString(_ date: Date) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents(in: .current, from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static var chip: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    static func prettyJSON(_ body: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
