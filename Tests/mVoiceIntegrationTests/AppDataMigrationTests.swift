import MVoiceAudio
import SQLite3
import XCTest
@testable import mVoice

/// Copies of the pre-rename `FluidVoice/` folder into `mVoice/`, in a temporary Application Support.
final class AppDataMigrationTests: XCTestCase {
    private var base: URL!
    private let fileManager = FileManager.default

    override func setUpWithError() throws {
        self.base = self.fileManager.temporaryDirectory
            .appendingPathComponent("mVoice-AppDataMigrationTests-\(UUID().uuidString)", isDirectory: true)
        try self.fileManager.createDirectory(at: self.base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? self.fileManager.removeItem(at: self.base)
    }

    private var legacy: URL { self.base.appendingPathComponent("FluidVoice", isDirectory: true) }
    private var current: URL { self.base.appendingPathComponent("mVoice", isDirectory: true) }

    private func write(_ text: String, to relativePath: String, in root: URL) throws {
        let url = root.appendingPathComponent(relativePath)
        try self.fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ relativePath: String, in root: URL) -> String? {
        (try? Data(contentsOf: root.appendingPathComponent(relativePath))).map { String(decoding: $0, as: UTF8.self) }
    }

    /// WAL database whose last rows live only in the -wal file (no checkpoint).
    private func makeWALDatabase(at url: URL, rows: Int) throws -> OpaquePointer? {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE entries(id TEXT PRIMARY KEY, text TEXT);", nil, nil, nil), SQLITE_OK)
        for index in 0..<rows {
            XCTAssertEqual(sqlite3_exec(db, "INSERT INTO entries VALUES('id-\(index)', 'text \(index)');", nil, nil, nil), SQLITE_OK)
        }
        return db
    }

    private func rowCount(at url: URL) -> Int {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return -1 }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT count(*) FROM entries", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW else { return -1 }
        return Int(sqlite3_column_int(statement, 0))
    }

    func testCopiesEverythingKeepsOldFolderAndPointsToNewFolder() throws {
        try self.write("{\"terms\":[]}", to: "parakeet_custom_vocabulary.json", in: self.legacy)
        try self.write("example", to: "Dictionary/TrainingExamples/ABC/example.json", in: self.legacy)
        try self.write("meeting", to: "Meetings/M1/session.json", in: self.legacy)
        let liveDB = try self.makeWALDatabase(at: self.legacy.appendingPathComponent("TranscriptionHistory.sqlite3"), rows: 25)
        defer { sqlite3_close(liveDB) }
        // mVoice's own files already in the new folder.
        try self.write("[\"mine\"]", to: "dictionary.json", in: self.current)

        XCTAssertEqual(AppSlot.resolvedDataDirectory(in: self.base), self.legacy)

        let outcome = AppDataMigration.migrateIfNeeded(base: self.base)
        guard case let .migrated(copied, keptExisting) = outcome else {
            return XCTFail("unexpected outcome \(outcome)")
        }
        XCTAssertEqual(Set(copied), ["Dictionary", "Meetings", "TranscriptionHistory.sqlite3", "parakeet_custom_vocabulary.json"])
        XCTAssertEqual(keptExisting, [])

        XCTAssertEqual(AppSlot.resolvedDataDirectory(in: self.base), self.current)
        XCTAssertEqual(self.read("Dictionary/TrainingExamples/ABC/example.json", in: self.current), "example")
        XCTAssertEqual(self.read("Meetings/M1/session.json", in: self.current), "meeting")
        XCTAssertEqual(self.read("dictionary.json", in: self.current), "[\"mine\"]")
        XCTAssertEqual(self.rowCount(at: self.current.appendingPathComponent("TranscriptionHistory.sqlite3")), 25)
        XCTAssertFalse(self.fileManager.fileExists(atPath: self.current.appendingPathComponent(".migration-staging").path))

        // The old folder is untouched, including the uncheckpointed WAL.
        XCTAssertEqual(self.read("Meetings/M1/session.json", in: self.legacy), "meeting")
        XCTAssertTrue(self.fileManager.fileExists(atPath: self.legacy.appendingPathComponent("TranscriptionHistory.sqlite3-wal").path))
        XCTAssertEqual(self.rowCount(at: self.legacy.appendingPathComponent("TranscriptionHistory.sqlite3")), 25)

        XCTAssertEqual(AppDataMigration.migrateIfNeeded(base: self.base), .alreadyDone)
    }

    func testKeepsItemsThatAlreadyExistInNewFolder() throws {
        try self.write("old", to: "pronunciation-dictionary-v1.json", in: self.legacy)
        try self.write("old vocab", to: "parakeet_custom_vocabulary.json", in: self.legacy)
        try self.write("new", to: "pronunciation-dictionary-v1.json", in: self.current)

        let outcome = AppDataMigration.migrateIfNeeded(base: self.base)
        XCTAssertEqual(outcome, .migrated(copied: ["parakeet_custom_vocabulary.json"], keptExisting: ["pronunciation-dictionary-v1.json"]))
        XCTAssertEqual(self.read("pronunciation-dictionary-v1.json", in: self.current), "new")
        XCTAssertEqual(self.read("parakeet_custom_vocabulary.json", in: self.current), "old vocab")
    }

    func testFreshInstallIsMarkedSoALaterOldFolderIsIgnored() throws {
        XCTAssertEqual(AppDataMigration.migrateIfNeeded(base: self.base), .nothingToMigrate)
        try self.write("late", to: "Meetings/M1/session.json", in: self.legacy)
        XCTAssertEqual(AppSlot.resolvedDataDirectory(in: self.base), self.current)
        XCTAssertEqual(AppDataMigration.migrateIfNeeded(base: self.base), .alreadyDone)
    }

    func testInterruptedRunLeavesOldFolderInUseAndRetriesCleanly() throws {
        try self.write("meeting", to: "Meetings/M1/session.json", in: self.legacy)
        // A previous run died after staging a partial copy.
        try self.write("partial", to: ".migration-staging/Meetings/M1/session.json", in: self.current)
        XCTAssertEqual(AppSlot.resolvedDataDirectory(in: self.base), self.legacy)

        XCTAssertEqual(AppDataMigration.migrateIfNeeded(base: self.base), .migrated(copied: ["Meetings"], keptExisting: []))
        XCTAssertEqual(self.read("Meetings/M1/session.json", in: self.current), "meeting")
        let aside = try self.fileManager.contentsOfDirectory(atPath: self.current.path).filter { $0.hasPrefix(".migration-superseded-") }
        XCTAssertEqual(aside.count, 1, "the leftover is moved aside, not deleted")
    }

    /// Published some copies, died before the marker, kept writing into the old folder: the next run must
    /// copy those items again from the old folder, not trust the stale published copies.
    func testPublishedButUnmarkedCopiesAreRefreshedFromOldFolder() throws {
        try self.write("v2 written after the crash", to: "parakeet_custom_vocabulary.json", in: self.legacy)
        try self.write("v1 stale copy", to: "parakeet_custom_vocabulary.json", in: self.current)
        try JSONSerialization.data(withJSONObject: ["parakeet_custom_vocabulary.json"])
            .write(to: self.current.appendingPathComponent(".migration-journal"))

        XCTAssertEqual(AppDataMigration.migrateIfNeeded(base: self.base),
                       .migrated(copied: ["parakeet_custom_vocabulary.json"], keptExisting: []))
        XCTAssertEqual(self.read("parakeet_custom_vocabulary.json", in: self.current), "v2 written after the crash")
        XCTAssertFalse(self.fileManager.fileExists(atPath: self.current.appendingPathComponent(".migration-journal").path))
    }

    func testFoldersOnBothSidesAreMergedEntryByEntry() throws {
        try self.write("A", to: "Meetings/A/session.json", in: self.legacy)
        try self.write("old B", to: "Meetings/B/session.json", in: self.legacy)
        try self.write("new B", to: "Meetings/B/session.json", in: self.current)
        try self.write("C", to: "Meetings/C/session.json", in: self.current)

        XCTAssertEqual(AppDataMigration.migrateIfNeeded(base: self.base),
                       .migrated(copied: ["Meetings/A"], keptExisting: ["Meetings/B/session.json"]))
        XCTAssertEqual(self.read("Meetings/A/session.json", in: self.current), "A")
        XCTAssertEqual(self.read("Meetings/B/session.json", in: self.current), "new B")
        XCTAssertEqual(self.read("Meetings/C/session.json", in: self.current), "C")
        XCTAssertEqual(self.read("Meetings/B/session.json", in: self.legacy), "old B")
    }

    /// Another copy of the app (Release next to Debug) still writes into the old folder and holds the
    /// shared lock: the merge waits, then gives up without copying anything.
    func testDefersWhileAnotherCopyStillUsesOldFolder() throws {
        try self.write("meeting", to: "Meetings/M1/session.json", in: self.legacy)
        let fd = open(self.base.appendingPathComponent(".mvoice-.migration.lock").path, O_CREAT | O_RDWR, 0o644)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_SH), 0)

        XCTAssertEqual(AppDataMigration.migrateIfNeeded(base: self.base, lockWaitSeconds: 0.3), .deferred)
        XCTAssertEqual(AppSlot.resolvedDataDirectory(in: self.base), self.legacy)

        flock(fd, LOCK_UN)
        XCTAssertEqual(AppDataMigration.migrateIfNeeded(base: self.base), .migrated(copied: ["Meetings"], keptExisting: []))
    }

    func testUnreadableDatabaseFailsAndKeepsOldFolder() throws {
        try self.write("not a database", to: "TranscriptionHistory.sqlite3", in: self.legacy)
        try self.write("meeting", to: "Meetings/M1/session.json", in: self.legacy)

        guard case .failed = AppDataMigration.migrateIfNeeded(base: self.base) else {
            return XCTFail("a broken database must not be marked as migrated")
        }
        XCTAssertEqual(AppSlot.resolvedDataDirectory(in: self.base), self.legacy)
        XCTAssertFalse(self.fileManager.fileExists(atPath: self.current.appendingPathComponent("Meetings").path),
                       "nothing is moved into place when one item fails")
        XCTAssertEqual(self.read("TranscriptionHistory.sqlite3", in: self.legacy), "not a database")
    }

    // MARK: - Speech models: FluidAudio/ -> mVoiceAudio/

    func testModelFolderNamesMatchTheLibrary() {
        XCTAssertEqual(AppSlot.modelFolderName, ModelCacheLocation.defaultFolderName)
    }

    func testModelsAreClonedIntoNewFolderAndOldFolderStays() throws {
        let oldModels = self.base.appendingPathComponent("FluidAudio/Models", isDirectory: true)
        try self.write("weights", to: "parakeet-tdt-0.6b-v3-coreml/Encoder.mlmodelc/weights.bin", in: oldModels)
        try self.write("vad", to: "silero-vad-coreml/model.bin", in: oldModels)
        // A model the new build already downloaded itself is kept as is.
        let newModels = self.base.appendingPathComponent("mVoiceAudio/Models", isDirectory: true)
        try self.write("new vad", to: "silero-vad-coreml/model.bin", in: newModels)

        XCTAssertEqual(AppDataMigration.resolvedFolder(in: self.base, folders: .models).lastPathComponent, "FluidAudio")
        XCTAssertEqual(AppDataMigration.migrateIfNeeded(base: self.base, folders: .models),
                       .migrated(copied: ["Models/parakeet-tdt-0.6b-v3-coreml"],
                                 keptExisting: ["Models/silero-vad-coreml/model.bin"]))
        XCTAssertEqual(AppDataMigration.resolvedFolder(in: self.base, folders: .models).lastPathComponent, "mVoiceAudio")
        XCTAssertEqual(self.read("parakeet-tdt-0.6b-v3-coreml/Encoder.mlmodelc/weights.bin", in: newModels), "weights")
        XCTAssertEqual(self.read("silero-vad-coreml/model.bin", in: newModels), "new vad")
        XCTAssertEqual(self.read("parakeet-tdt-0.6b-v3-coreml/Encoder.mlmodelc/weights.bin", in: oldModels), "weights")
        // The app data folders are not touched by the model migration.
        XCTAssertFalse(self.fileManager.fileExists(atPath: self.current.path))
        XCTAssertEqual(AppDataMigration.migrateIfNeeded(base: self.base, folders: .models), .alreadyDone)
    }

    func testNewUserGetsOnlyTheNewModelFolder() {
        XCTAssertEqual(AppDataMigration.migrateIfNeeded(base: self.base, folders: .models), .nothingToMigrate)
        XCTAssertEqual(AppDataMigration.resolvedFolder(in: self.base, folders: .models).lastPathComponent, "mVoiceAudio")
        XCTAssertFalse(self.fileManager.fileExists(atPath: self.base.appendingPathComponent("FluidAudio").path),
                       "a new install never creates the old folder")
    }

    // MARK: - Settings keys renamed from Fluid*

    func testOldSettingsAreCopiedToNewKeysAndKeptWhileNewValuesWin() throws {
        let suite = "mvoice-settings-key-migration-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "FluidMeetEnabled")
        defaults.set(false, forKey: "FluidServeMeetingAccessEnabled")
        defaults.set("mlx", forKey: "FluidIntelligenceBackendPreference")
        defaults.set(true, forKey: "FluidDebugRemoteToggleEnabled")
        defaults.set(false, forKey: "MVoiceDebugRemoteToggleEnabled") // already set on the new key
        defaults.register(defaults: ["MVoiceServeOtherAgentsShared": true]) // registered, not stored

        SettingsKeyMigration.migrate(defaults: defaults, domain: suite)

        let stored = try XCTUnwrap(defaults.persistentDomain(forName: suite))
        XCTAssertEqual(stored["MVoiceMeetEnabled"] as? Bool, true)
        XCTAssertEqual(stored["MVoiceServeMeetingAccessEnabled"] as? Bool, false, "a stored false is copied too")
        XCTAssertNil(stored["MVoiceIntelligenceBackendPreference"], "retired preferences are no longer copied")
        XCTAssertEqual(stored["MVoiceDebugRemoteToggleEnabled"] as? Bool, false, "the new key keeps its own value")
        XCTAssertNil(stored["MVoiceServeOtherAgentsShared"], "nothing to copy, nothing written")
        XCTAssertEqual(stored["FluidMeetEnabled"] as? Bool, true, "old keys stay for older builds")
        XCTAssertEqual(stored["FluidIntelligenceBackendPreference"] as? String, "mlx")
    }
}

extension AppDataMigrationTests {
    func testLegacyCompletionMarkersResolveAndPromoteWithoutCopyingAgain() throws {
        for folders in [AppDataMigration.Folders.appData, .models] {
            let destination = self.base.appendingPathComponent(folders.current, isDirectory: true)
            let source = self.base.appendingPathComponent(folders.legacy, isDirectory: true)
            let oldMarker = try XCTUnwrap(folders.legacyMarker)
            try self.write("completed", to: oldMarker, in: destination)
            try self.write("must not be recopied", to: "late-file", in: source)
            XCTAssertEqual(AppDataMigration.resolvedFolder(in: self.base, folders: folders), destination)
            if folders == .appData {
                XCTAssertEqual(AppSlot.resolvedDataDirectory(in: self.base), destination)
            }
            XCTAssertEqual(AppDataMigration.migrateIfNeeded(base: self.base, folders: folders), .alreadyDone)
            XCTAssertEqual(self.read(folders.marker, in: destination), "completed")
            XCTAssertEqual(self.read(oldMarker, in: destination), "completed")
            XCTAssertNil(self.read("late-file", in: destination))
            XCTAssertEqual(self.read("late-file", in: source), "must not be recopied")
        }
    }
}
