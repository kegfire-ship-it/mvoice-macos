//
//  MVUpdater.swift
//  mVoice
//
//  Обновления mVoice через Sparkle 2. Лента и публичный ключ EdDSA — в Info.plist
//  (SUFeedURL, SUPublicEDKey). Приватный ключ живёт только в Связке ключей Mac,
//  публикует обновления scripts/publish-update.sh.
//
//  Sparkle остаётся движком (проверка ленты, подпись, установка), а всё, что видит человек,
//  рисует mVoice: MVUpdateUserDriver передаёт шаги Sparkle в `phase`, карточки в UpdateCards.swift
//  показывают её под значком в строке меню.
//
//  Два режима:
//  - «Устанавливать автоматически» (по умолчанию): Sparkle тихо скачивает версию, она ставится
//    при выходе из mVoice или выключении Mac. До этого — точка на значке и пункт меню
//    «Перезапустить и обновить».
//    После перезапуска один раз показывается «Что нового».
//  - Выключено: раз в сутки карточка «Доступна версия X» с кнопками Обновить / Позже / Пропустить.
//  Во время диктовки карточки не всплывают и перезапуска нет.
//

import AppKit
import Combine
import Foundation
#if canImport(Sparkle)
import Sparkle
#endif

/// One update as the cards show it.
struct MVUpdateInfo: Equatable {
    let version: String
    let build: String
    let notes: [String]
    let sizeBytes: UInt64
}

enum MVUpdateFailure: Equatable {
    case offline
    case download
    case signature
    case permission
    case other(String)
}

enum MVUpdatePhase: Equatable {
    case idle
    case checking
    case available(MVUpdateInfo)
    case downloading(received: UInt64, expected: UInt64)
    case extracting
    case readyToInstall(MVUpdateInfo)
    /// «Перезапустить» pressed while dictating: restart right after the text is inserted.
    case waitingForDictation(MVUpdateInfo)
    case installing
    case upToDate(String)
    case failed(MVUpdateFailure)
    case whatsNew(MVUpdateInfo)
}

@MainActor
final class MVUpdater: NSObject, ObservableObject {
    static let shared = MVUpdater()

    /// Можно ли сейчас нажать «Проверить обновления…» (Sparkle не занят другой проверкой).
    @Published private(set) var canCheckForUpdates = false
    /// What the update card shows right now.
    @Published private(set) var phase: MVUpdatePhase = .idle
    /// A newer version found and not skipped: purple dot on the menu bar icon, first menu item,
    /// button in Settings.
    @Published private(set) var pendingUpdate: MVUpdateInfo?
    /// The pending update is downloaded and installs on quit (automatic mode).
    @Published private(set) var pendingIsDownloaded = false

    /// Отладочные сборки (com.kegfire.mvoice.debug) Макс собирает сам из исходников,
    /// поэтому обновляться им незачем. Для проверки обновлений в отладочной сборке
    /// запустите её с аргументом `-MVUpdaterInDebug YES`.
    static var isEnabled: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "MVUpdaterInDebug")
        #else
        return true
        #endif
    }

    /// The menu bar manager, for the status item button and «is dictation running».
    weak var menuBar: MenuBarManager?

    private var foundReply: ((MVUpdateChoice) -> Void)?
    private var readyReply: ((MVUpdateChoice) -> Void)?
    private var cancelAction: (() -> Void)?
    private var acknowledgement: (() -> Void)?
    private var immediateInstall: (() -> Void)?
    /// The user is waiting for an answer: manual check, or they pressed «Обновить».
    private var userFacing = false
    private var busyTimer: Timer?
    private var pendingPresentation = false
    private var previewMode = false

    #if canImport(Sparkle)
    private var updater: SPUUpdater?
    private lazy var driver = MVUpdateUserDriver(owner: self)
    private var cancellables: Set<AnyCancellable> = []
    #endif

    override private init() {
        super.init()
    }

    // MARK: - Start

    /// Запускает Sparkle: фоновая проверка по расписанию (раз в сутки) и ручная по кнопке.
    func start() {
        MVWhatsNew.recordLaunch()
        // The main window may have appeared (and attached) before this ran.
        self.showWhatsNewIfPending()
        #if DEBUG
        if MVUpdatePreview.start(self) {
            self.previewMode = true
            return
        }
        #endif
        #if canImport(Sparkle)
        guard Self.isEnabled, self.updater == nil else { return }
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self.driver, delegate: self)
        do {
            try updater.start()
        } catch {
            DebugLogger.shared.error("Sparkle did not start: \(error.localizedDescription)", source: "MVUpdater")
            return
        }
        self.updater = updater
        #if DEBUG
        MVUpdatePreview.listenForRemoteActions(self)
        #endif
        DebugLogger.shared.info(
            "Sparkle started: feed \(updater.feedURL?.absoluteString ?? "-"), auto checks \(updater.automaticallyChecksForUpdates), auto install \(updater.automaticallyDownloadsUpdates)",
            source: "MVUpdater"
        )
        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in self?.canCheckForUpdates = value }
            .store(in: &self.cancellables)
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &self.cancellables)
        updater.publisher(for: \.automaticallyDownloadsUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &self.cancellables)
        #endif
    }

    /// Called once the menu bar icon exists: shows «Что нового» after an update.
    func attach(_ menuBar: MenuBarManager) {
        self.menuBar = menuBar
        self.showWhatsNewIfPending()
        if self.pendingPresentation { self.presentWhenFree() }
    }

    /// «Что нового» after an update. Runs from `start()` and from `attach(_:)`, whichever comes
    /// last: the card needs both the saved notes and the menu bar icon to hang from.
    private func showWhatsNewIfPending() {
        guard self.menuBar != nil, let info = MVWhatsNew.takePendingCard() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            self.setPhase(.whatsNew(info), present: true)
        }
    }

    // MARK: - Settings

    func checkForUpdates() {
        if self.previewMode {
            #if DEBUG
            MVUpdatePreview.restart(self)
            #endif
            return
        }
        #if canImport(Sparkle)
        self.updater?.checkForUpdates()
        #endif
    }

    var automaticallyChecksForUpdates: Bool {
        get {
            #if canImport(Sparkle)
            return self.updater?.automaticallyChecksForUpdates ?? false
            #else
            return false
            #endif
        }
        set {
            #if canImport(Sparkle)
            self.updater?.automaticallyChecksForUpdates = newValue
            #endif
        }
    }

    var automaticallyInstallsUpdates: Bool {
        get {
            #if canImport(Sparkle)
            return self.updater?.automaticallyDownloadsUpdates ?? false
            #else
            return false
            #endif
        }
        set {
            #if canImport(Sparkle)
            self.updater?.automaticallyDownloadsUpdates = newValue
            #endif
        }
    }

    var lastUpdateCheckDate: Date? {
        #if canImport(Sparkle)
        return self.updater?.lastUpdateCheckDate
        #else
        return nil
        #endif
    }

    /// Menu bar item / Settings button for a pending update.
    var pendingActionTitle: String? {
        guard let info = self.pendingUpdate else { return nil }
        return self.pendingIsDownloaded
            ? String(localized: "Перезапустить и обновить до \(info.version)")
            : String(localized: "Обновить до \(info.version)…")
    }

    func performPendingAction() {
        if self.pendingIsDownloaded, let info = self.pendingUpdate {
            self.restartNow(info)
        } else if self.phase != .idle {
            self.present()
        } else {
            self.checkForUpdates()
        }
    }

    // MARK: - Card buttons

    func userChoseInstall() {
        self.userFacing = true
        self.foundReply?(.install)
        self.foundReply = nil
    }

    func userChoseLater() {
        if let reply = self.foundReply {
            self.foundReply = nil
            reply(.dismiss)
        } else if let reply = self.readyReply {
            // Downloaded: Sparkle installs it when mVoice quits.
            self.readyReply = nil
            reply(.dismiss)
            self.pendingIsDownloaded = true
        }
        self.closeCard()
    }

    func userChoseSkip() {
        self.foundReply?(.skip)
        self.foundReply = nil
        self.pendingUpdate = nil
        self.closeCard()
    }

    func userChoseRestart() {
        guard case let .readyToInstall(info) = self.phase else { return }
        self.restartNow(info)
    }

    func userCancelledRestart() {
        guard case let .waitingForDictation(info) = self.phase else { return }
        self.stopBusyTimer()
        self.setPhase(.readyToInstall(info), present: false)
        self.userChoseLater()
    }

    func userCancelledDownload() {
        self.cancelAction?()
        self.cancelAction = nil
        self.closeCard()
    }

    func userDismissedCard() {
        switch self.phase {
        case .available, .readyToInstall:
            self.userChoseLater()
        case .downloading, .extracting, .checking, .waitingForDictation, .installing:
            // Keeps going without the card; progress stays in the menu.
            MVUpdatePresenter.shared.close()
        case .upToDate, .failed:
            self.finishAcknowledgement()
            self.closeCard()
        case .whatsNew, .idle:
            self.closeCard()
        }
    }

    func userRetried() {
        self.finishAcknowledgement()
        self.closeCard()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.checkForUpdates() }
    }

    func openDownloadPage() {
        self.finishAcknowledgement()
        self.closeCard()
        if let url = URL(string: "https://maxkegfire.com/mvoice/") { NSWorkspace.shared.open(url) }
    }

    func present() {
        MVUpdatePresenter.shared.show(self.menuBar)
    }

    // MARK: - Restart

    private func restartNow(_ info: MVUpdateInfo) {
        if self.isDictationBusy {
            self.setPhase(.waitingForDictation(info), present: true)
            self.startBusyTimer { [weak self] in self?.performRestart() }
        } else {
            self.performRestart()
        }
    }

    private func performRestart() {
        self.stopBusyTimer()
        self.setPhase(.installing, present: false)
        if self.previewMode {
            #if DEBUG
            MVUpdatePreview.finishRestart(self)
            #endif
        } else if let reply = self.readyReply {
            self.readyReply = nil
            reply(.install)
        } else if let install = self.immediateInstall {
            self.immediateInstall = nil
            install()
        }
    }

    // MARK: - Dictation guard

    var isDictationBusy: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "MVUpdatePreviewBusy") { return true }
        #endif
        return self.menuBar?.isDictationBusy ?? false
    }

    /// Calls `action` once dictation has been over for 3 seconds.
    private func startBusyTimer(_ action: @escaping () -> Void) {
        self.stopBusyTimer()
        var quietSince: Date?
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isDictationBusy {
                    quietSince = nil
                } else if let since = quietSince {
                    if Date().timeIntervalSince(since) >= 3 { action() }
                } else {
                    quietSince = Date()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.busyTimer = timer
    }

    private func stopBusyTimer() {
        self.busyTimer?.invalidate()
        self.busyTimer = nil
    }

    // MARK: - Driver plumbing (called by MVUpdateUserDriver)

    fileprivate func setPhase(_ phase: MVUpdatePhase, present: Bool) {
        self.phase = phase
        if present { self.presentWhenFree() }
    }

    /// Cards the user asked for open at once; background ones wait until dictation is over.
    private func presentWhenFree() {
        guard self.menuBar != nil else {
            self.pendingPresentation = true
            return
        }
        self.pendingPresentation = false
        if self.userFacing || !self.isDictationBusy {
            self.present()
        } else {
            self.startBusyTimer { [weak self] in
                guard let self else { return }
                self.stopBusyTimer()
                if self.phase != .idle { self.present() }
            }
        }
    }

    private func closeCard() {
        MVUpdatePresenter.shared.close()
        if case .installing = self.phase { return }
        self.phase = .idle
        self.userFacing = false
    }

    private func finishAcknowledgement() {
        let ack = self.acknowledgement
        self.acknowledgement = nil
        ack?()
    }

    fileprivate func driverCheckStarted(cancel: @escaping () -> Void) {
        self.userFacing = true
        self.cancelAction = cancel
        self.setPhase(.checking, present: true)
    }

    fileprivate func driverFound(_ info: MVUpdateInfo, downloaded: Bool, userInitiated: Bool, reply: @escaping (MVUpdateChoice) -> Void) {
        self.pendingUpdate = info
        self.userFacing = userInitiated
        MVWhatsNew.remember(info)
        if downloaded {
            self.readyReply = reply
            self.pendingIsDownloaded = true
            self.setPhase(.readyToInstall(info), present: true)
        } else {
            self.foundReply = reply
            self.setPhase(.available(info), present: true)
        }
    }

    fileprivate func driverReleaseNotes(_ notes: [String]) {
        guard !notes.isEmpty else { return }
        if case let .available(info) = self.phase, info.notes.isEmpty {
            let updated = MVUpdateInfo(version: info.version, build: info.build, notes: notes, sizeBytes: info.sizeBytes)
            self.pendingUpdate = updated
            MVWhatsNew.remember(updated)
            self.phase = .available(updated)
        }
    }

    fileprivate func driverNotFound(acknowledgement: @escaping () -> Void) {
        self.acknowledgement = acknowledgement
        self.pendingUpdate = nil
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        if self.userFacing {
            self.setPhase(.upToDate(version), present: true)
        } else {
            self.finishAcknowledgement()
        }
    }

    fileprivate func driverError(_ error: NSError, acknowledgement: @escaping () -> Void) {
        DebugLogger.shared.error("Update error \(error.domain) \(error.code): \(error.localizedDescription)", source: "MVUpdater")
        self.acknowledgement = acknowledgement
        self.cancelAction = nil
        self.stopBusyTimer()
        if self.userFacing {
            // Sparkle reports a feed it could not fetch with the same code as a failed download.
            let failure = self.phase == .checking && error.code == 2001 ? .offline : Self.failure(for: error)
            self.setPhase(.failed(failure), present: true)
        } else {
            // Background check without network etc.: stay quiet, Sparkle retries on the next check.
            self.finishAcknowledgement()
            self.closeCard()
        }
    }

    fileprivate func driverDownloadStarted(cancel: @escaping () -> Void) {
        self.cancelAction = cancel
        self.setPhase(.downloading(received: 0, expected: self.pendingUpdate?.sizeBytes ?? 0), present: false)
    }

    fileprivate func driverExpectedLength(_ length: UInt64) {
        if case let .downloading(received, _) = self.phase { self.phase = .downloading(received: received, expected: length) }
    }

    fileprivate func driverReceived(_ length: UInt64) {
        if case let .downloading(received, expected) = self.phase {
            self.phase = .downloading(received: received + length, expected: expected)
        }
    }

    fileprivate func driverExtracting() {
        self.cancelAction = nil
        if case .downloading = self.phase { self.phase = .extracting }
    }

    fileprivate func driverReadyToInstall(reply: @escaping (MVUpdateChoice) -> Void) {
        self.readyReply = reply
        guard let info = self.pendingUpdate else {
            reply(.install)
            return
        }
        self.setPhase(.readyToInstall(info), present: true)
    }

    fileprivate func driverInstalling() {
        self.phase = .installing
    }

    fileprivate func driverDismiss() {
        self.foundReply = nil
        self.readyReply = nil
        self.cancelAction = nil
        self.acknowledgement = nil
        switch self.phase {
        case .waitingForDictation, .whatsNew:
            return
        default:
            self.closeCard()
        }
    }

    fileprivate func delegateWillInstallOnQuit(_ info: MVUpdateInfo, install: @escaping () -> Void) {
        self.pendingUpdate = info
        self.pendingIsDownloaded = true
        self.immediateInstall = install
        MVWhatsNew.remember(info)
        DebugLogger.shared.info("Update \(info.version) downloaded, installs on quit", source: "MVUpdater")
    }

    fileprivate func delegateUserSkipped() {
        self.pendingUpdate = nil
        self.pendingIsDownloaded = false
    }

    private static func failure(for error: NSError) -> MVUpdateFailure {
        let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
        if error.domain == NSURLErrorDomain || underlying?.domain == NSURLErrorDomain {
            return .offline
        }
        switch error.code {
        case 2001: return .download // SUDownloadError
        case 3001, 3002, 1, 2: return .signature // signature / validation
        case 1005, 4012, 4001, 1003: return .permission // translocated, no write permission, auth, disk image
        case 1002, 1000: return .offline
        default: return .other(error.localizedDescription)
        }
    }

    // MARK: - Preview hooks (DEBUG cards without a server)

    #if DEBUG
    func previewSet(_ phase: MVUpdatePhase, pending: MVUpdateInfo?, present: Bool) {
        self.pendingUpdate = pending
        self.setPhase(phase, present: present)
    }

    func previewInstallChoice(_ handler: @escaping (MVUpdateChoice) -> Void) {
        self.foundReply = handler
    }

    func previewReadyChoice(_ handler: @escaping (MVUpdateChoice) -> Void) {
        self.readyReply = handler
    }

    func previewCancel(_ handler: @escaping () -> Void) {
        self.cancelAction = handler
    }
    #endif
}

/// Sparkle-independent copy of SPUUserUpdateChoice, so the cards compile without Sparkle.
enum MVUpdateChoice {
    case install
    case skip
    case dismiss
}

// MARK: - «Что нового» after an update

/// Remembers the notes of a found update; the first launch of that version shows them once.
enum MVWhatsNew {
    private static let notesKey = "MVUpdateNotes"
    private static let lastRunKey = "MVUpdateLastRunVersion"
    private static var cardForThisLaunch: MVUpdateInfo?

    static func remember(_ info: MVUpdateInfo) {
        let payload: [String: Any] = ["version": info.version, "build": info.build, "notes": info.notes]
        UserDefaults.standard.set(payload, forKey: Self.notesKey)
    }

    /// On launch: if the version changed since the last run and we have its notes, show them.
    static func recordLaunch() {
        let defaults = UserDefaults.standard
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let stamp = "\(current) (\(build))"
        let last = defaults.string(forKey: Self.lastRunKey)
        defaults.set(stamp, forKey: Self.lastRunKey)
        guard let last, last != stamp,
              let saved = defaults.dictionary(forKey: Self.notesKey),
              saved["build"] as? String == build
        else { return }
        let notes = saved["notes"] as? [String] ?? []
        defaults.removeObject(forKey: Self.notesKey)
        guard !notes.isEmpty else { return }
        Self.cardForThisLaunch = MVUpdateInfo(version: current, build: build, notes: notes, sizeBytes: 0)
        DebugLogger.shared.info("Updated from \(last) to \(stamp), What's New ready", source: "MVUpdater")
    }

    static func takePendingCard() -> MVUpdateInfo? {
        defer { Self.cardForThisLaunch = nil }
        return Self.cardForThisLaunch
    }

    /// Plain bullet lines from the appcast HTML (`<li>`, `<p>`, or plain lines).
    static func lines(fromHTML html: String) -> [String] {
        var text = html
        for tag in ["</li>", "</p>", "<br>", "<br/>", "<br />", "</h1>", "</h2>", "</h3>"] {
            text = text.replacingOccurrences(of: tag, with: "\n", options: .caseInsensitive)
        }
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " ", "&laquo;": "«", "&raquo;": "»", "&mdash;": "—"]
        for (key, value) in entities { text = text.replacingOccurrences(of: key, with: value) }
        return text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "•-–— ")) }
            .filter { !$0.isEmpty }
            .prefix(6)
            .map { String($0) }
    }

    /// Notes for the app's language: `<div lang="en">…</div>` blocks if present, else everything.
    static func localizedHTML(_ html: String) -> String {
        let lang = AppLanguage.current.code
        let pattern = "<div[^>]*lang=\"\(lang)\"[^>]*>([\\s\\S]*?)</div>"
        if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
           let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
           let range = Range(match.range(at: 1), in: html) {
            return String(html[range])
        }
        return html
    }
}

// MARK: - Sparkle glue

#if canImport(Sparkle)
extension MVUpdater: SPUUpdaterDelegate {
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        #if DEBUG
        // Local test feed: defaults write <bundle id> MVUpdaterFeedURL http://127.0.0.1:8744/appcast.xml
        return UserDefaults.standard.string(forKey: "MVUpdaterFeedURL")
        #else
        return nil
        #endif
    }

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        MainActor.assumeIsolated {
            let info = MVUpdateUserDriver.info(item)
            MVWhatsNew.remember(info)
            DebugLogger.shared.info("Found update \(info.version) (\(info.build)), \(info.notes.count) notes", source: "MVUpdater")
        }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        MainActor.assumeIsolated { DebugLogger.shared.info("No newer version in the feed", source: "MVUpdater") }
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let ns = error as NSError
        MainActor.assumeIsolated {
            DebugLogger.shared.info("Update session ended: \(ns.domain) \(ns.code) \(ns.localizedDescription)", source: "MVUpdater")
        }
    }

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        MainActor.assumeIsolated {
            self.delegateWillInstallOnQuit(MVUpdateUserDriver.info(item), install: immediateInstallHandler)
        }
        // We tell the user ourselves (dot and menu item), Sparkle installs it on quit.
        return true
    }

    nonisolated func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        guard choice == .skip else { return }
        MainActor.assumeIsolated { self.delegateUserSkipped() }
    }
}

@MainActor
final class MVUpdateUserDriver: NSObject, SPUUserDriver {
    private unowned let owner: MVUpdater

    init(owner: MVUpdater) {
        self.owner = owner
    }

    static func info(_ item: SUAppcastItem) -> MVUpdateInfo {
        let html = item.itemDescription.map { MVWhatsNew.localizedHTML($0) } ?? ""
        return MVUpdateInfo(
            version: item.displayVersionString,
            build: item.versionString,
            notes: MVWhatsNew.lines(fromHTML: html),
            sizeBytes: item.contentLength
        )
    }

    private static func choice(_ choice: MVUpdateChoice) -> SPUUserUpdateChoice {
        switch choice {
        case .install: return .install
        case .skip: return .skip
        case .dismiss: return .dismiss
        }
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // SUEnableAutomaticChecks is set in Info.plist, so this normally never runs.
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        self.owner.driverCheckStarted(cancel: cancellation)
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        self.owner.driverFound(
            Self.info(appcastItem),
            downloaded: state.stage != .notDownloaded,
            userInitiated: state.userInitiated,
            reply: { reply(Self.choice($0)) }
        )
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        let html = String(data: downloadData.data, encoding: .utf8) ?? ""
        self.owner.driverReleaseNotes(MVWhatsNew.lines(fromHTML: MVWhatsNew.localizedHTML(html)))
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        self.owner.driverNotFound(acknowledgement: acknowledgement)
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        self.owner.driverError(error as NSError, acknowledgement: acknowledgement)
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        self.owner.driverDownloadStarted(cancel: cancellation)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        self.owner.driverExpectedLength(expectedContentLength)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        self.owner.driverReceived(length)
    }

    func showDownloadDidStartExtractingUpdate() {
        self.owner.driverExtracting()
    }

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        self.owner.driverReadyToInstall(reply: { reply(Self.choice($0)) })
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        self.owner.driverInstalling()
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func showUpdateInFocus() {
        self.owner.present()
    }

    func dismissUpdateInstallation() {
        self.owner.driverDismiss()
    }
}
#endif
