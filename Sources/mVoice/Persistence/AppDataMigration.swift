import Foundation
import os
import SQLite3
#if canImport(MVoiceAudio)
import MVoiceAudio
#endif

/// mVoice keeps its own files in `Application Support/mVoice/`. Builds from before the rename kept
/// history, dictionary training, vocabulary and meetings in `Application Support/FluidVoice/`.
///
/// The first time a data path is asked for, `AppDataMigration` merges the old folder into the new one,
/// then writes a marker. Nothing in the old folder is changed, moved or deleted, so it stays the fallback:
/// when the merge fails, this process keeps using the old folder and the merge is tried again next launch.
///
/// - Folders that exist on both sides are merged entry by entry; a file that exists on both sides keeps
///   the mVoice version (the old one stays in the old folder).
/// - SQLite databases are cloned together with their `-wal`/`-shm` into staging and backed up there into
///   a single self-contained file, so the old database is never opened by SQLite at all.
/// - Everything else is cloned (`FileManager.copyItem`, APFS clone: instant, no extra space).
/// - Copies go to a staging folder first; a journal lists what is being published. If a run dies after
///   publishing some items but before the marker, the next run moves those (now possibly stale) copies
///   aside into `.migration-superseded-*` and copies them again from the old folder.
/// - Release and Debug share one Application Support. A process that ends up on the old folder holds a
///   shared lock for its lifetime; the merge needs the exclusive lock, so it never runs under a writer.
/// - The folder is chosen once per process: every store in one process uses the same folder.
extension AppSlot {
    /// This copy's own data folder (`…/mVoice`, or the old `…/FluidVoice` until it was merged).
    static var dataDirectory: URL { AppDataMigration.processDataDirectory }

    /// Data folder in the real Application Support, for downloaded models shared by all copies.
    /// Same as `dataDirectory` in the main build; in a slot it resolves the main build's folder (read-only use).
    static var sharedDataDirectory: URL {
        AppSlot.isIsolatedCopy
            ? self.resolvedDataDirectory(in: self.sharedApplicationSupport)
            : AppDataMigration.processDataDirectory
    }
}

nonisolated enum AppDataMigration {
    enum Outcome: Equatable {
        case alreadyDone
        case nothingToMigrate
        case migrated(copied: [String], keptExisting: [String])
        /// Another process is still using the old folder; nothing was copied.
        case deferred
        case failed(String)
    }

    /// Fixed for the whole process (first data access runs the merge).
    static let processDataDirectory: URL = {
        let base = AppSlot.applicationSupport
        let outcome = migrateIfNeeded(base: base, holdSharedLockOnFallback: true)
        switch outcome {
        case .alreadyDone:
            break
        case let .failed(reason):
            logger.error("Data migration failed, using the old folder: \(reason, privacy: .public)")
        default:
            logger.notice("Data migration: \(String(describing: outcome), privacy: .public)")
        }
        return AppSlot.resolvedDataDirectory(in: base)
    }()

    private static let logger = Logger(subsystem: "com.kegfire.mvoice", category: "DataMigration")
    static let stagingFolderName = ".migration-staging"
    static let journalName = ".migration-journal"
    private static let skippedNames: Set<String> = [".DS_Store"]
    private static let sqliteSidecarSuffixes = ["-wal", "-shm", "-journal"]
    private static let sqliteExtensions: Set<String> = ["sqlite3", "sqlite", "db"]
    /// Lock file descriptors kept open on purpose by processes that stay on the old folder.
    private nonisolated(unsafe) static var heldSharedLocks: [Int32] = []

    /// Which pair of folders a migration merges.
    struct Folders: Equatable {
        let current: String
        let legacy: String
        let marker: String
        let lockFile: String

        var legacyMarker: String? {
            switch marker {
            case AppSlot.dataMigrationMarker: return AppSlot.legacyDataMigrationMarker
            case AppSlot.modelMigrationMarker: return AppSlot.legacyModelMigrationMarker
            default: return nil
            }
        }

        func completed(in directory: URL, fileManager: FileManager) -> Bool {
            ([marker] + [legacyMarker].compactMap { $0 }).contains {
                fileManager.fileExists(atPath: directory.appendingPathComponent($0).path)
            }
        }

        /// `Application Support/FluidVoice` -> `Application Support/mVoice` (this copy's own data).
        static let appData = Folders(current: AppSlot.dataFolderName, legacy: AppSlot.legacyDataFolderName,
                                     marker: AppSlot.dataMigrationMarker, lockFile: ".mvoice-.migration.lock")
        /// Downloaded speech models of the MVoiceAudio library, shared by every copy of the app.
        static let models = Folders(current: AppSlot.modelFolderName, legacy: AppSlot.legacyModelFolderName,
                                    marker: AppSlot.modelMigrationMarker, lockFile: ".mvoice-models.migration.lock")
    }

    /// `<base>/<current>` once the old folder was merged there (or there was none), otherwise the old
    /// folder, which stays the fallback. Resolution only, never copies.
    static func resolvedFolder(in base: URL, folders: Folders, fileManager: FileManager = .default) -> URL {
        let current = base.appendingPathComponent(folders.current, isDirectory: true)
        if folders.completed(in: current, fileManager: fileManager) { return current }
        let legacy = base.appendingPathComponent(folders.legacy, isDirectory: true)
        return fileManager.fileExists(atPath: legacy.path) ? legacy : current
    }

    /// Merges `<base>/<legacy>` into `<base>/<current>` once. Safe to call again after an interruption.
    @discardableResult
    static func migrateIfNeeded(
        base: URL,
        folders: Folders = .appData,
        fileManager: FileManager = .default,
        lockWaitSeconds: Double = 10,
        holdSharedLockOnFallback: Bool = false
    ) -> Outcome {
        let current = base.appendingPathComponent(folders.current, isDirectory: true)
        let legacy = base.appendingPathComponent(folders.legacy, isDirectory: true)
        let marker = current.appendingPathComponent(folders.marker, isDirectory: false)

        if folders.completed(in: current, fileManager: fileManager) {
            // Keep the old marker intact and publish the current spelling without re-copying data.
            if !fileManager.fileExists(atPath: marker.path), let old = folders.legacyMarker {
                try? fileManager.copyItem(at: current.appendingPathComponent(old), to: marker)
            }
            return .alreadyDone
        }

        var legacyIsDirectory: ObjCBool = false
        let hasLegacy = fileManager.fileExists(atPath: legacy.path, isDirectory: &legacyIsDirectory)
            && legacyIsDirectory.boolValue

        do {
            try fileManager.createDirectory(at: current, withIntermediateDirectories: true)
        } catch {
            return self.fallback(.failed("cannot create \(current.lastPathComponent): \(error.localizedDescription)"),
                                 lockFD: nil, hold: holdSharedLockOnFallback && hasLegacy)
        }

        // The lock lives next to both folders, so it exists even when mVoice/ cannot be written.
        let lockFD = open(base.appendingPathComponent(folders.lockFile).path, O_CREAT | O_RDWR, 0o644)
        guard lockFD >= 0 else {
            return self.fallback(.failed("cannot open the migration lock"), lockFD: nil, hold: false)
        }

        // Exclusive lock: wait while another copy merges; give up while one keeps using the old folder.
        let deadline = Date().addingTimeInterval(lockWaitSeconds)
        while flock(lockFD, LOCK_EX | LOCK_NB) != 0 {
            if folders.completed(in: current, fileManager: fileManager) { close(lockFD); return .alreadyDone }
            if Date() >= deadline {
                return self.fallback(.deferred, lockFD: lockFD, hold: holdSharedLockOnFallback && hasLegacy)
            }
            usleep(100_000)
        }

        let outcome = self.migrateLocked(current: current, legacy: legacy, marker: marker,
                                         hasLegacy: hasLegacy, legacyName: folders.legacy, fileManager: fileManager)
        if case .failed = outcome {
            return self.fallback(outcome, lockFD: lockFD, hold: holdSharedLockOnFallback && hasLegacy)
        }
        flock(lockFD, LOCK_UN)
        close(lockFD)
        return outcome
    }

    /// Staying on the old folder: keep a shared lock for the life of the process, so no other copy
    /// merges (and switches to the new folder) while this one still writes into the old one.
    private static func fallback(_ outcome: Outcome, lockFD: Int32?, hold: Bool) -> Outcome {
        guard let lockFD else { return outcome }
        if hold, flock(lockFD, LOCK_SH | LOCK_NB) == 0 || flock(lockFD, LOCK_SH) == 0 {
            self.heldSharedLocks.append(lockFD)
        } else {
            flock(lockFD, LOCK_UN)
            close(lockFD)
        }
        return outcome
    }

    private static func migrateLocked(
        current: URL, legacy: URL, marker: URL, hasLegacy: Bool, legacyName: String, fileManager: FileManager
    ) -> Outcome {
        if fileManager.fileExists(atPath: marker.path) { return .alreadyDone }
        guard hasLegacy else {
            // Fresh install: mark it, so an old folder that appears later is never picked up.
            return self.writeMarker(marker, from: legacyName, copied: [], keptExisting: []) ?? .nothingToMigrate
        }

        let staging = current.appendingPathComponent(self.stagingFolderName, isDirectory: true)
        let journal = current.appendingPathComponent(self.journalName, isDirectory: false)
        do {
            try self.setAsideLeftovers(current: current, staging: staging, journal: journal, fileManager: fileManager)
        } catch {
            return .failed("cannot set aside an interrupted run: \(error.localizedDescription)")
        }

        var toCopy: [String] = []
        var keptExisting: [String] = []
        do {
            try self.plan(relative: "", legacy: legacy, current: current, toCopy: &toCopy,
                          keptExisting: &keptExisting, fileManager: fileManager)
        } catch {
            return .failed("cannot list the old folder: \(error.localizedDescription)")
        }

        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            for relative in toCopy {
                let source = legacy.appendingPathComponent(relative)
                let staged = staging.appendingPathComponent(relative)
                try fileManager.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
                if self.isSQLiteDatabase(source) {
                    try self.copySQLiteDatabase(from: source, to: staged, scratch: staging, fileManager: fileManager)
                } else {
                    try fileManager.copyItem(at: source, to: staged)
                }
            }
            // From here on, a crash leaves published copies that a later run must not trust.
            try JSONSerialization.data(withJSONObject: toCopy).write(to: journal, options: .atomic)
            for relative in toCopy {
                let target = current.appendingPathComponent(relative)
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.moveItem(at: staging.appendingPathComponent(relative), to: target)
            }
        } catch {
            try? self.removeOwnStaging(staging, fileManager: fileManager)
            return .failed(error.localizedDescription)
        }

        if let failed = self.writeMarker(marker, from: legacyName, copied: toCopy, keptExisting: keptExisting) { return failed }
        try? fileManager.removeItem(at: journal)
        try? self.removeOwnStaging(staging, fileManager: fileManager)
        return .migrated(copied: toCopy, keptExisting: keptExisting)
    }

    /// Lists what to copy. A folder on both sides is merged entry by entry; a file on both sides is kept.
    private static func plan(
        relative: String, legacy: URL, current: URL,
        toCopy: inout [String], keptExisting: inout [String], fileManager: FileManager
    ) throws {
        let legacyDir = relative.isEmpty ? legacy : legacy.appendingPathComponent(relative, isDirectory: true)
        for name in try fileManager.contentsOfDirectory(atPath: legacyDir.path).sorted() {
            if self.skippedNames.contains(name) { continue }
            if relative.isEmpty, name.hasPrefix(".migration") { continue }
            let child = relative.isEmpty ? name : "\(relative)/\(name)"
            let source = legacy.appendingPathComponent(child)
            // Sidecars travel with their database.
            if let suffix = self.sqliteSidecarSuffixes.first(where: { name.hasSuffix($0) }),
               self.sqliteExtensions.contains(URL(fileURLWithPath: String(name.dropLast(suffix.count))).pathExtension.lowercased())
            {
                continue
            }
            var targetIsDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: current.appendingPathComponent(child).path, isDirectory: &targetIsDirectory) else {
                toCopy.append(child)
                continue
            }
            var sourceIsDirectory: ObjCBool = false
            fileManager.fileExists(atPath: source.path, isDirectory: &sourceIsDirectory)
            if sourceIsDirectory.boolValue, targetIsDirectory.boolValue {
                try self.plan(relative: child, legacy: legacy, current: current,
                              toCopy: &toCopy, keptExisting: &keptExisting, fileManager: fileManager)
            } else {
                keptExisting.append(child)
            }
        }
    }

    /// An interrupted run may have left staging copies and, worse, published copies listed in the
    /// journal that are older than the old folder now (the app kept writing there). Both are only
    /// this code's own copies: they are moved aside, never deleted, and copied again.
    private static func setAsideLeftovers(current: URL, staging: URL, journal: URL, fileManager: FileManager) throws {
        let published: [String] = (try? Data(contentsOf: journal))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String] } ?? []
        guard !published.isEmpty || fileManager.fileExists(atPath: staging.path) else { return }

        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let aside = current.appendingPathComponent(".migration-superseded-\(stamp)", isDirectory: true)
        try fileManager.createDirectory(at: aside, withIntermediateDirectories: true)
        for relative in published {
            let item = current.appendingPathComponent(relative)
            guard fileManager.fileExists(atPath: item.path) else { continue }
            let target = aside.appendingPathComponent(relative)
            try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.moveItem(at: item, to: target)
        }
        if fileManager.fileExists(atPath: staging.path) {
            try fileManager.moveItem(at: staging, to: aside.appendingPathComponent("staging", isDirectory: true))
        }
        try? fileManager.removeItem(at: journal)
    }

    /// Staging only ever holds copies made by this run.
    private static func removeOwnStaging(_ staging: URL, fileManager: FileManager) throws {
        if fileManager.fileExists(atPath: staging.path) { try fileManager.removeItem(at: staging) }
    }

    /// Returns `.failed` when the marker cannot be written, nil on success.
    private static func writeMarker(_ marker: URL, from legacyName: String, copied: [String], keptExisting: [String]) -> Outcome? {
        let record: [String: Any] = [
            "date": ISO8601DateFormatter().string(from: Date()),
            "from": legacyName,
            "copied": copied,
            "keptExisting": keptExisting,
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: marker, options: .atomic)
            return nil
        } catch {
            return .failed("cannot write the migration marker: \(error.localizedDescription)")
        }
    }

    private static func isSQLiteDatabase(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return self.sqliteExtensions.contains(url.pathExtension.lowercased())
            && FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    struct SQLiteCopyError: LocalizedError {
        let message: String
        var errorDescription: String? { self.message }
    }

    /// Clones the database with its `-wal`/`-shm` into scratch space, opens that clone (SQLite replays the
    /// WAL there), and backs it up into one self-contained rollback-journal file at `destination`.
    /// The original files are only cloned, never opened by SQLite.
    static func copySQLiteDatabase(from source: URL, to destination: URL, scratch: URL, fileManager: FileManager = .default) throws {
        let work = scratch.appendingPathComponent(".sqlite-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }
        let clone = work.appendingPathComponent(source.lastPathComponent)
        try fileManager.copyItem(at: source, to: clone)
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: source.path + suffix)
            if fileManager.fileExists(atPath: sidecar.path) {
                try fileManager.copyItem(at: sidecar, to: URL(fileURLWithPath: clone.path + suffix))
            }
        }

        var sourceDB: OpaquePointer?
        var destinationDB: OpaquePointer?
        defer {
            sqlite3_close(sourceDB)
            sqlite3_close(destinationDB)
        }
        guard sqlite3_open_v2(clone.path, &sourceDB, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw SQLiteCopyError(message: "cannot open \(source.lastPathComponent): \(self.message(sourceDB))")
        }
        guard sqlite3_open_v2(destination.path, &destinationDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            throw SQLiteCopyError(message: "cannot create the copy of \(source.lastPathComponent)")
        }
        guard let backup = sqlite3_backup_init(destinationDB, "main", sourceDB, "main") else {
            throw SQLiteCopyError(message: "backup of \(source.lastPathComponent): \(self.message(destinationDB))")
        }
        let step = sqlite3_backup_step(backup, -1)
        sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE else {
            throw SQLiteCopyError(message: "backup of \(source.lastPathComponent) stopped with code \(step)")
        }
        // One file, no sidecars: the app switches it back to WAL when it opens the database.
        guard sqlite3_exec(destinationDB, "PRAGMA journal_mode=DELETE", nil, nil, nil) == SQLITE_OK else {
            throw SQLiteCopyError(message: "cannot finalize the copy of \(source.lastPathComponent)")
        }

        var check: OpaquePointer?
        defer { sqlite3_finalize(check) }
        guard sqlite3_prepare_v2(destinationDB, "PRAGMA quick_check", -1, &check, nil) == SQLITE_OK,
              sqlite3_step(check) == SQLITE_ROW,
              let text = sqlite3_column_text(check, 0),
              String(cString: text) == "ok"
        else {
            throw SQLiteCopyError(message: "the copy of \(source.lastPathComponent) failed its integrity check")
        }
    }

    private static func message(_ db: OpaquePointer?) -> String {
        guard let db, let text = sqlite3_errmsg(db) else { return "unknown error" }
        return String(cString: text)
    }
}

extension AppDataMigration {
    /// Runs at launch, before anything loads a model: merges the models an older build downloaded into
    /// `Application Support/FluidAudio` into `Application Support/mVoiceAudio` (APFS clones, the old folder
    /// stays), then points MVoiceAudio at the folder to use. Until the merge succeeds it keeps the old one.
    static func prepareModelFolder(fileManager: FileManager = .default) {
        let base = AppSlot.sharedApplicationSupport
        let outcome = self.migrateIfNeeded(base: base, folders: .models, fileManager: fileManager,
                                           lockWaitSeconds: 1, holdSharedLockOnFallback: true)
        switch outcome {
        case .alreadyDone:
            break
        case let .failed(reason):
            self.logger.error("Model folder migration failed, using the old folder: \(reason, privacy: .public)")
        default:
            self.logger.notice("Model folder migration: \(String(describing: outcome), privacy: .public)")
        }
        let folder = self.resolvedFolder(in: base, folders: .models, fileManager: fileManager)
        #if canImport(MVoiceAudio)
        ModelCacheLocation.folderName = folder.lastPathComponent
        #if DEBUG
        // A slot normally reads the shared models. For a real first-run walkthrough (model download
        // included) `defaults write <slot id> MVoiceSlotOwnModels -bool true` gives it an empty folder
        // of its own, so the shared models (and Max's own mVoice) are never touched.
        if let slot = AppSlot.current, UserDefaults.standard.bool(forKey: "MVoiceSlotOwnModels") {
            ModelCacheLocation.folderName = "mVoice Slots/\(slot)/\(AppSlot.modelFolderName)"
            self.logger.notice("Slot uses its own model folder: \(ModelCacheLocation.folderName, privacy: .public)")
        }
        #endif
        #endif
    }
}
