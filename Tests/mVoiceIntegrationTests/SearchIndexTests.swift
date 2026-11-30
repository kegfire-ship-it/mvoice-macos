@testable import mVoice
import Foundation
import SQLite3
import XCTest

/// Reconciliation and ranked queries for the in-memory sidebar index.
final class SearchIndexTests: XCTestCase {
    private var index: SearchIndex!

    override func setUpWithError() throws {
        self.index = SearchIndex()
    }

    override func tearDownWithError() throws {
        self.index = nil
    }

    private static func record(_ text: String, revision: UInt64 = 1) -> SearchIndexRecord {
        SearchIndexRecord(id: UUID(), revision: revision, timestamp: Date(), text: text)
    }

    private func ids(_ kind: SearchIndexKind, query: String) async throws -> Set<UUID> {
        try Set(await self.index.query(kind, text: query, limit: 50).map(\.id))
    }

    // MARK: - Reconcile

    func testFirstReconcileIndexesEveryRowAndTheSecondWritesNothing() async throws {
        let records = (1...3).map { Self.record("meeting number \($0)") }

        let first = try await self.index.reconcile(.history, with: records)
        XCTAssertEqual(first, .init(upserted: 3, deleted: 0))
        let count = await self.index.count(.history)
        XCTAssertEqual(count, 3)

        let second = try await self.index.reconcile(.history, with: records)
        XCTAssertEqual(second, .init(upserted: 0, deleted: 0))
    }

    func testLowerAndEqualRevisionsCannotReplaceNewerIndexedText() async throws {
        let latest = Self.record("latest harbour manuscript", revision: 9)
        try await self.index.reconcile(.history, with: [latest])
        for revision: UInt64 in [1, 9] {
            let stale = SearchIndexRecord(id: latest.id, revision: revision, timestamp: latest.timestamp, text: "obsolete lighthouse manuscript")
            let report = try await self.index.reconcile(.history, with: [stale])
            XCTAssertEqual(report, .init(upserted: 0, deleted: 0))
            let current = try await self.ids(.history, query: "harb")
            let replaced = try await self.ids(.history, query: "lighth")
            XCTAssertEqual(current, [latest.id])
            XCTAssertTrue(replaced.isEmpty)
        }
    }

    func testReconcileAppliesInsertDeleteAndRestoredRevisionWithoutRevivingOldText() async throws {
        let kept = Self.record("original harbour text", revision: 6)
        let removed = Self.record("removed lighthouse text", revision: 4)
        try await self.index.reconcile(.history, with: [kept, removed])

        let restored = SearchIndexRecord(id: kept.id, revision: 7, timestamp: kept.timestamp, text: "restored mountain text")
        let inserted = Self.record("new river text")
        let report = try await self.index.reconcile(.history, with: [restored, inserted])
        XCTAssertEqual(report, .init(upserted: 2, deleted: 1))
        let restoredHits = try await self.ids(.history, query: "mount")
        let insertedHits = try await self.ids(.history, query: "riv")
        let oldHits = try await self.ids(.history, query: "harbour")
        let deletedHits = try await self.ids(.history, query: "lighthouse")
        XCTAssertEqual(restoredHits, [kept.id])
        XCTAssertEqual(insertedHits, [inserted.id])
        XCTAssertTrue(oldHits.isEmpty)
        XCTAssertTrue(deletedHits.isEmpty)
        let count = await self.index.count(.history)
        XCTAssertEqual(count, 2)
    }

    // MARK: - Query

    func testTheLastWordMatchesAsAPrefixWhileTyping() async throws {
        let meeting = Self.record("meeting notes from monday")
        let other = Self.record("the harbour lights at dusk")
        try await self.index.reconcile(.history, with: [meeting, other])

        for typed in ["mee", "meet", "meeti", "meetin", "meeting", "notes mo"] {
            let found = try await self.ids(.history, query: typed)
            XCTAssertEqual(found, [meeting.id], "\"\(typed)\" should find the meeting entry")
        }
        let blank = try await self.index.query(.history, text: "   ", limit: 10)
        XCTAssertTrue(blank.isEmpty)
    }

    func testHistoryQueriesPreserveExpectedMatchesAndRanking() async throws {
        let samples = [
            ("en1", "meeting notes from monday"),
            ("en2", "Meetings were long"),
            ("en3", "the harbour lights at dusk"),
            ("ru1", "Встреча с клиентом в пятницу"),
            ("ru2", "встречи по понедельникам"),
            ("ru3", "Ёлка и ежик"),
            ("ru4", "елка зеленая"),
            ("fr1", "Café crème brûlée"),
            ("num", "order 12345 shipped v2.0"),
            ("mix", "клиент meeting"),
            ("apos", "don't stop e-mail foo_bar"),
            ("cjk", "東京で会議"),
        ]
        let records = Dictionary(uniqueKeysWithValues: samples.map { ($0.0, Self.record($0.1)) })
        try await self.index.reconcile(.history, with: Array(records.values))

        let meetings = ["mix", "en2", "en1"]
        let cases: [(String, [String])] = [
            ("meeting", meetings), ("meetings", meetings), ("meet", meetings), ("MEETING", meetings),
            ("meeting monday", ["en1", "mix", "en2"]), ("monday meeting", ["en1", "mix", "en2"]),
            ("meeting zzz", meetings), ("zzz meeting", meetings), ("notes mo", ["en1"]), ("mo notes", ["en1"]),
            ("встреча", ["ru1"]), ("встреч", ["ru2", "ru1"]), ("встречи", ["ru2"]), ("встречу", []),
            ("клиент", ["mix", "ru1"]), ("клиенты", ["mix"]), ("клиентом", ["mix", "ru1"]), ("пятн", ["ru1"]),
            ("елка", ["ru4", "ru3"]), ("ёлка", ["ru4", "ru3"]), ("ежик", ["ru3"]), ("ёжик", ["ru3"]),
            ("cafe", ["fr1"]), ("café", ["fr1"]), ("creme", ["fr1"]), ("brulee", ["fr1"]),
            ("12345", ["num"]), ("123", ["num"]), ("v2", ["num"]), ("2.0", ["num"]),
            ("dont", ["apos"]), ("don't", ["apos"]), ("don", ["apos"]),
            ("email", ["apos"]), ("e-mail", ["apos"]), ("mail", ["apos"]),
            ("foo", ["apos"]), ("foo_bar", ["apos"]), ("bar", ["apos"]),
            ("東京", ["cjk"]), ("会議", ["cjk"]),
            ("the", []), ("at", []), ("a", []), ("and were", []), ("и", ["ru3"]), ("в", ["ru1"]),
            ("lights dusk", ["en3"]), ("light", ["en3"]), ("dusk harbour", ["en3"]), ("harbour zzz", ["en3"]),
            ("клиент meeting", meetings), ("meeting клиент", ["mix", "en2", "en1", "ru1"]),
        ]
        for (query, expected) in cases {
            let hits = try await self.index.query(.history, text: query, limit: 50)
            let expectedIDs = try expected.map { try XCTUnwrap(records[$0]).id }
            XCTAssertEqual(hits.map(\.id), expectedIDs, "Query: \(query)")
        }
    }

    func testRankingUsesFrequencyThenTimestampThenIDAndAppliesLimit() async throws {
        let old = Date(timeIntervalSince1970: 100)
        let recent = Date(timeIntervalSince1970: 200)
        let firstID = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let lastID = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        let first = SearchIndexRecord(id: firstID, timestamp: recent, text: "beacon river")
        let last = SearchIndexRecord(id: lastID, timestamp: recent, text: "beacon forest")
        let older = SearchIndexRecord(id: UUID(), timestamp: old, text: "beacon mountain")
        let repeated = SearchIndexRecord(id: UUID(), timestamp: old, text: "beacon beacon")
        try await self.index.reconcile(.history, with: [last, repeated, older, first])

        let hits = try await self.index.query(.history, text: "beacon", limit: 10)
        XCTAssertEqual(hits.map(\.id), [repeated.id, first.id, last.id, older.id])
        let limited = try await self.index.query(.history, text: "beacon", limit: 2)
        XCTAssertEqual(limited.map(\.id), [repeated.id, first.id])
        for limit in [0, -1] {
            let invalid = try await self.index.query(.history, text: "beacon", limit: limit)
            XCTAssertTrue(invalid.isEmpty)
        }
    }

    // MARK: - Records

    func testHistoryRecordHoldsThePastedTextNotTheRawTranscript() {
        let entry = TranscriptionHistoryEntry(
            rawText: "um the raw words",
            processedText: "The clean words.",
            appName: "Notes",
            windowTitle: "Ideas",
            wasAIProcessed: true
        )
        XCTAssertEqual(entry.searchRecord.text, "The clean words.\nNotes\nIdeas")
        XCTAssertEqual(entry.searchRecord.id, entry.id)
    }

}

/// Exercises startup through the real history writer, coordinator and search queries.
@MainActor
final class SearchIndexCoordinatorTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let defaults: UserDefaults
        let writer: TranscriptionHistoryWriter
        let index: SearchIndex

        var historyURL: URL {
            self.root.appendingPathComponent("history.sqlite3")
        }
    }

    private func withFixture(_ body: (Fixture) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchIndexCoordinatorTests-\(UUID().uuidString)", isDirectory: true)
        let suite = "SearchIndexCoordinatorTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let writer = TranscriptionHistoryWriter(defaults: defaults, url: root.appendingPathComponent("history.sqlite3"))
        let fixture = Fixture(
            root: root,
            defaults: defaults,
            writer: writer,
            index: SearchIndex()
        )
        do {
            try await body(fixture)
        } catch {
            _ = await writer.drain()
            throw error
        }
        _ = await writer.drain()
    }

    private func entry(_ text: String) -> TranscriptionHistoryEntry {
        TranscriptionHistoryEntry(
            rawText: text, processedText: text, appName: "Test", windowTitle: "Test", wasAIProcessed: false
        )
    }

    private func indexedIDs(_ index: SearchIndex) async throws -> Set<UUID> {
        // Every fixture entry includes "Test" in its searchable app and window names.
        try Set(await index.query(.history, text: "test", limit: .max).map(\.id))
    }

    private func waitForIndexedIDs(_ expected: Set<UUID>, in index: SearchIndex) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        var actual = try await self.indexedIDs(index)
        while actual != expected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
            actual = try await self.indexedIDs(index)
        }
        XCTAssertEqual(actual, expected)
    }

    func testSlowStartupKeepsExistingIndexUntilHistoryLoads() async throws {
        try await self.withFixture { fixture in
            let saved = self.entry("startup saved dictation")
            let stale = self.entry("startup stale index record")
            try fixture.defaults.set(JSONEncoder().encode([saved]), forKey: "TranscriptionHistoryEntries")
            try await fixture.index.reconcile(.history, with: [saved.searchRecord, stale.searchRecord])

            // Hold the initial migration's write lock while flushing the coordinator.
            _ = try TranscriptionHistoryDatabase(url: fixture.historyURL)
            var connection: OpaquePointer?
            XCTAssertEqual(sqlite3_open(fixture.historyURL.path, &connection), SQLITE_OK)
            let database = try XCTUnwrap(connection)
            defer { sqlite3_close(database) }
            XCTAssertEqual(sqlite3_exec(database, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
            defer { sqlite3_exec(database, "ROLLBACK", nil, nil, nil) }

            let history = TranscriptionHistoryStore(writer: fixture.writer)
            let coordinator = SearchIndexCoordinator(index: fixture.index)
            defer { withExtendedLifetime(coordinator) {} }
            coordinator.start(historyStore: history)

            try await coordinator.waitUntilCurrent()
            XCTAssertTrue(history.isLoading, "The fixture must keep loading while the migration is locked")
            let duringLoad = try await self.indexedIDs(fixture.index)
            XCTAssertEqual(duringLoad, [saved.id, stale.id], "An incomplete startup snapshot must not delete indexed history")

            XCTAssertEqual(sqlite3_exec(database, "COMMIT", nil, nil, nil), SQLITE_OK)
            try await history.waitUntilLoaded()
            try await self.waitForIndexedIDs([saved.id], in: fixture.index)
        }
    }

    func testFailedLoadAndEditsPreserveIndexUntilRetryMergesCompleteHistory() async throws {
        try await self.withFixture { fixture in
            let saved = self.entry("startup saved dictation")
            let deleted = self.entry("startup deleted while unavailable")
            let stale = self.entry("startup stale index record")
            let pending = self.entry("startup new dictation")
            // An unreadable saved row makes the load fail.
            _ = try TranscriptionHistoryDatabase(url: fixture.historyURL)
            var connection: OpaquePointer?
            XCTAssertEqual(sqlite3_open(fixture.historyURL.path, &connection), SQLITE_OK)
            let database = try XCTUnwrap(connection)
            defer { sqlite3_close(database) }
            XCTAssertEqual(sqlite3_exec(database, "INSERT INTO history VALUES ('\(UUID().uuidString)', x'00')", nil, nil, nil), SQLITE_OK)
            try await fixture.index.reconcile(.history, with: [saved, deleted, stale].map(\.searchRecord))

            let history = TranscriptionHistoryStore(writer: fixture.writer)
            let coordinator = SearchIndexCoordinator(index: fixture.index)
            defer { withExtendedLifetime(coordinator) {} }
            coordinator.start(historyStore: history)
            do {
                try await history.waitUntilLoaded()
                XCTFail("The corrupt history fixture must fail to load")
            } catch {}
            XCTAssertFalse(history.isLoading)
            XCTAssertNotNil(history.persistenceError)

            try await coordinator.waitUntilCurrent()
            let afterFailure = try await self.indexedIDs(fixture.index)
            XCTAssertEqual(afterFailure, [saved.id, deleted.id, stale.id])

            history.addEntry(
                id: pending.id,
                timestamp: pending.timestamp,
                rawText: pending.rawText,
                processedText: pending.processedText,
                appName: pending.appName,
                windowTitle: pending.windowTitle
            )
            history.deleteEntry(id: deleted.id)
            try await coordinator.waitUntilCurrent()
            let afterEdits = try await self.indexedIDs(fixture.index)
            XCTAssertEqual(afterEdits, [saved.id, deleted.id, stale.id], "Edits after a failed load are still an incomplete snapshot")

            XCTAssertEqual(sqlite3_exec(database, "DELETE FROM history", nil, nil, nil), SQLITE_OK)
            try fixture.defaults.set(JSONEncoder().encode([saved, deleted]), forKey: "TranscriptionHistoryEntries")
            history.retryLoadingIfNeeded()
            try await history.waitUntilLoaded()
            XCTAssertNil(history.persistenceError)
            XCTAssertEqual(Set(history.entries.map(\.id)), [saved.id, pending.id])
            try await self.waitForIndexedIDs([saved.id, pending.id], in: fixture.index)
            await history.finishPendingWrites()
        }
    }

    func testSuccessfulEmptyLoadDeletesStaleIndexRecords() async throws {
        try await self.withFixture { fixture in
            let stale = self.entry("startup stale index record")
            try await fixture.index.reconcile(.history, with: [stale.searchRecord])
            let history = TranscriptionHistoryStore(writer: fixture.writer)
            let coordinator = SearchIndexCoordinator(index: fixture.index)
            defer { withExtendedLifetime(coordinator) {} }
            coordinator.start(historyStore: history)

            try await history.waitUntilLoaded()
            XCTAssertTrue(history.entries.isEmpty)
            try await self.waitForIndexedIDs([], in: fixture.index)
        }
    }

    func testSearchRetryNeverRewritesSuccessfullyLoadedHistory() async throws {
        try await self.withFixture { fixture in
            let saved = self.entry("saved history must remain untouched")
            try fixture.defaults.set(JSONEncoder().encode([saved]), forKey: "TranscriptionHistoryEntries")
            let history = TranscriptionHistoryStore(writer: fixture.writer)
            try await history.waitUntilLoaded()
            var connection: OpaquePointer?
            XCTAssertEqual(sqlite3_open(fixture.historyURL.path, &connection), SQLITE_OK)
            let database = try XCTUnwrap(connection)
            defer { sqlite3_close(database) }
            // retryPersistence's loaded branch deletes every row before rewriting.
            // Make that unintended operation fail instead of merely comparing IDs.
            XCTAssertEqual(sqlite3_exec(database, "CREATE TRIGGER reject_history_rewrite BEFORE DELETE ON history BEGIN SELECT RAISE(ABORT, 'unexpected history rewrite'); END", nil, nil, nil), SQLITE_OK)
            history.retryLoadingIfNeeded()
            await history.finishPendingWrites()
            XCTAssertNil(history.persistenceError)
            let writeError = await fixture.writer.drain()
            XCTAssertNil(writeError)
            let rows = try await fixture.writer.load()
            XCTAssertEqual(rows.map(\.id), [saved.id])
            XCTAssertEqual(history.entries.map(\.id), [saved.id])
        }
    }

    func testClearingLoadedHistoryDeletesIndexedRecords() async throws {
        try await self.withFixture { fixture in
            let saved = self.entry("startup saved dictation")
            try fixture.defaults.set(JSONEncoder().encode([saved]), forKey: "TranscriptionHistoryEntries")
            try await fixture.index.reconcile(.history, with: [saved.searchRecord])
            // The isolated history has no audio; never clear the user's shared audio directory.
            let history = TranscriptionHistoryStore(writer: fixture.writer, deleteAllAudioFiles: {})
            let coordinator = SearchIndexCoordinator(index: fixture.index)
            defer { withExtendedLifetime(coordinator) {} }
            coordinator.start(historyStore: history)

            try await history.waitUntilLoaded()
            try await coordinator.waitUntilCurrent()
            let beforeClear = try await self.indexedIDs(fixture.index)
            XCTAssertEqual(beforeClear, [saved.id])
            history.clearAllHistory()
            try await self.waitForIndexedIDs([], in: fixture.index)
            await history.finishPendingWrites()
        }
    }

    /// A restore can put different text under an id the index already holds. The
    /// restored entry therefore has to carry a higher revision than the indexed one,
    /// or reconcile keeps serving the text from before the restore.
    func testRestoringDifferentTextUnderAnIndexedEntryReplacesIt() async throws {
        try await self.withFixture { fixture in
            let saved = self.entry("startup saved dictation")
            try fixture.defaults.set(JSONEncoder().encode([saved]), forKey: "TranscriptionHistoryEntries")
            try await fixture.index.reconcile(.history, with: [saved.searchRecord])
            let history = TranscriptionHistoryStore(writer: fixture.writer, deleteAllAudioFiles: {})
            let coordinator = SearchIndexCoordinator(index: fixture.index)
            defer { withExtendedLifetime(coordinator) {} }
            coordinator.start(historyStore: history)
            try await history.waitUntilLoaded()

            history.restore(from: [TranscriptionHistoryEntry(
                id: saved.id,
                timestamp: saved.timestamp,
                rawText: "startup restored dictation",
                processedText: "startup restored dictation",
                appName: "Test",
                windowTitle: "Test",
                wasAIProcessed: false
            )])

            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            var restored = try await fixture.index.query(.history, text: "restored", limit: 50).map(\.id)
            while restored.isEmpty, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
                restored = try await fixture.index.query(.history, text: "restored", limit: 50).map(\.id)
            }
            XCTAssertEqual(restored, [saved.id])
            let stale = try await fixture.index.query(.history, text: "saved", limit: 50)
            XCTAssertTrue(stale.isEmpty, "The text from before the restore must not survive in the index")
            await history.finishPendingWrites()
        }
    }

    func testSubscribingAfterLoadingIndexesCurrentSnapshot() async throws {
        try await self.withFixture { fixture in
            let saved = self.entry("startup saved dictation")
            let stale = self.entry("startup stale index record")
            try fixture.defaults.set(JSONEncoder().encode([saved]), forKey: "TranscriptionHistoryEntries")
            try await fixture.index.reconcile(.history, with: [stale.searchRecord])
            let history = TranscriptionHistoryStore(writer: fixture.writer)
            try await history.waitUntilLoaded()

            let coordinator = SearchIndexCoordinator(index: fixture.index)
            defer { withExtendedLifetime(coordinator) {} }
            coordinator.start(historyStore: history)
            try await self.waitForIndexedIDs([saved.id], in: fixture.index)
        }
    }

    func testFirstSearchPreparationWaitsForLoadedHistoryAndSuppressesSelfRefresh() async throws {
        try await self.withFixture { fixture in
            let saved = self.entry("first query authoritative history")
            try fixture.defaults.set(JSONEncoder().encode([saved]), forKey: "TranscriptionHistoryEntries")
            let history = TranscriptionHistoryStore(writer: fixture.writer)
            try await history.waitUntilLoaded()
            let probe = SearchReconcileProbe(gatedCallCount: 1)
            var refreshCount = 0
            let coordinator = SearchIndexCoordinator(
                index: fixture.index,
                reconcile: { kind, records in try await probe.reconcile(kind, records: records) },
                refresh: { refreshCount += 1 }
            )
            var prepared = false
            let preparation = Task { try await coordinator.prepareForSearch(historyStore: history); prepared = true }
            do {
                let deadline = ContinuousClock.now.advanced(by: .seconds(5))
                while await probe.calls().isEmpty, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                let calls = await probe.calls()
                XCTAssertEqual(calls.map(\.kind), [.history])
                let indexedHistory = try XCTUnwrap(calls.first)
                XCTAssertEqual(indexedHistory.records.map(\.id), [saved.id])
                XCTAssertEqual(indexedHistory.records.first?.text, saved.searchRecord.text)
                XCTAssertFalse(prepared, "The first query cannot run against an unfinished history snapshot")
                XCTAssertEqual(refreshCount, 0)
                await probe.releaseAll()
                let completionDeadline = ContinuousClock.now.advanced(by: .seconds(5))
                while !prepared, ContinuousClock.now < completionDeadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertTrue(prepared)
                guard prepared else { throw SearchReconcileProbe.Failure.unavailable }
                try await preparation.value
                let finishedCalls = await probe.calls()
                XCTAssertEqual(finishedCalls.map(\.kind), [.history])
                XCTAssertEqual(refreshCount, 0, "Seeding the first search must not cancel and restart its own query")
            } catch {
                await probe.releaseAll()
                await coordinator.stop()
                _ = await preparation.result
                throw error
            }
            await coordinator.stop()
        }
    }
}

private actor SearchReconcileProbe {
    struct Call: Sendable {
        let kind: SearchIndexKind
        let records: [SearchIndexRecord]
    }

    enum Failure: Error { case unavailable }

    private var recorded: [Call] = []
    private var gates: [Int: CheckedContinuation<Void, Never>] = [:]
    private var released = false
    private var active: [SearchIndexKind: Int] = [:]
    private var peak: [SearchIndexKind: Int] = [:]
    private let gatedCallCount: Int
    private let failingCalls: Set<Int>

    init(gatedCallCount: Int = 2, failingCalls: Set<Int> = []) {
        self.gatedCallCount = gatedCallCount
        self.failingCalls = failingCalls
    }

    func reconcile(_ kind: SearchIndexKind, records: [SearchIndexRecord]) async throws -> SearchIndex.ReconcileReport {
        let number = self.recorded.count
        self.recorded.append(Call(kind: kind, records: records))
        self.active[kind, default: 0] += 1
        self.peak[kind] = max(self.peak[kind, default: 0], self.active[kind, default: 0])
        defer { self.active[kind, default: 0] -= 1 }
        if !self.released, number < self.gatedCallCount {
            await withCheckedContinuation { self.gates[number] = $0 }
        }
        if self.failingCalls.contains(number) { throw Failure.unavailable }
        return .init(upserted: records.count, deleted: 0)
    }

    func calls() -> [Call] { self.recorded }
    func maximumConcurrentCalls(_ kind: SearchIndexKind) -> Int { self.peak[kind, default: 0] }
    func release(_ number: Int) { self.gates.removeValue(forKey: number)?.resume() }

    func releaseAll() {
        self.released = true
        let gates = self.gates.values
        self.gates.removeAll()
        for gate in gates {
            gate.resume()
        }
    }
}

@MainActor
final class SearchIndexCoordinatorSchedulingTests: XCTestCase {
    private func entry(_ text: String) -> TranscriptionHistoryEntry {
        TranscriptionHistoryEntry(rawText: text, processedText: text, appName: "Fixture", windowTitle: "Fixture", wasAIProcessed: false)
    }

    private func withProbe(failingCalls: Set<Int> = [], preparationTimeout: Duration = .seconds(20), _ body: (SearchIndexCoordinator, SearchReconcileProbe, () -> Int) async throws -> Void) async throws {
        let probe = SearchReconcileProbe(failingCalls: failingCalls)
        var refreshCount = 0
        let coordinator = SearchIndexCoordinator(
            reconcile: { kind, records in
                try await probe.reconcile(kind, records: records)
            },
            refresh: { refreshCount += 1 },
            preparationTimeout: preparationTimeout
        )
        do {
            try await body(coordinator, probe) { refreshCount }
        } catch {
            await probe.releaseAll()
            await coordinator.stop()
            throw error
        }
        await probe.releaseAll()
        await coordinator.stop()
    }

    private func waitForCalls(_ count: Int, in probe: SearchReconcileProbe) async throws {
        try await self.waitUntil { await probe.calls().count >= count }
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !(await condition()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard await condition() else {
            XCTFail("A bounded search scheduling condition did not complete")
            throw SearchReconcileProbe.Failure.unavailable
        }
    }

    func testRapidSnapshotsKeepOneWorkerAndOnlyTheLatestSuccessor() async throws {
        try await self.withProbe { coordinator, probe, refreshCount in
            let first = self.entry("first snapshot")
            coordinator.submit(.history([first]))
            coordinator.flush()
            try await self.waitForCalls(1, in: probe)
            var latest = first
            for number in 0..<100 {
                latest = self.entry("latest snapshot \(number)")
                coordinator.submit(.history([latest]))
                coordinator.flush()
            }
            let before = await probe.calls()
            XCTAssertEqual(before.count, 1, "A blocked reconcile must not spawn a task chain")
            var completed = false
            var captureStarted = false
            let barrier = Task { captureStarted = true; try await coordinator.waitUntilCurrent(); completed = true }
            try await self.waitUntil { captureStarted }
            await probe.release(0)
            try await self.waitForCalls(2, in: probe)
            XCTAssertFalse(completed, "The current snapshot barrier must include the captured latest snapshot")
            XCTAssertEqual(refreshCount(), 0, "Do not refresh results from an intermediate snapshot")
            let calls = await probe.calls()
            XCTAssertEqual(calls.map { $0.records.map(\.id) }, [[first.id], [latest.id]])
            XCTAssertEqual(calls[1].records.first?.text, latest.searchRecord.text)
            await probe.release(1)
            try await self.waitUntil { completed }
            try await barrier.value
            try await self.waitUntil { refreshCount() == 1 }
            let peak = await probe.maximumConcurrentCalls(.history)
            XCTAssertEqual(peak, 1)
        }
    }

    func testCapturedBarrierIsNotExtendedByLaterSnapshots() async throws {
        try await self.withProbe { coordinator, probe, _ in
            coordinator.submit(.history([self.entry("captured snapshot")]))
            coordinator.flush()
            try await self.waitForCalls(1, in: probe)
            var completed = false
            var captureStarted = false
            let barrier = Task { captureStarted = true; try await coordinator.waitUntilCurrent(); completed = true }
            // Let the barrier capture generation one before sending generation two.
            try await self.waitUntil { captureStarted }
            coordinator.submit(.history([self.entry("later snapshot")]))
            await probe.release(0)
            try await self.waitForCalls(2, in: probe)
            try await self.waitUntil { completed }
            try await barrier.value
            await probe.release(1)
            try await coordinator.waitUntilCurrent()
        }
    }

    func testStopDropsQueuedSnapshotsCancelsWaitersAndDrainsCurrentWork() async throws {
        try await self.withProbe { coordinator, probe, refreshCount in
            coordinator.submit(.history([self.entry("running snapshot")]))
            coordinator.flush()
            try await self.waitForCalls(1, in: probe)
            coordinator.submit(.history([self.entry("queued snapshot")]))
            var barrierCancelled = false
            let barrier = Task {
                do {
                    try await coordinator.waitUntilCurrent()
                    XCTFail("Stop must cancel the barrier")
                } catch is CancellationError {
                    barrierCancelled = true
                } catch {
                    XCTFail("Unexpected barrier failure: \(error)")
                }
            }
            await Task.yield()
            var stopped = false
            let stop = Task { await coordinator.stop(); stopped = true }
            try await self.waitUntil { barrierCancelled }
            XCTAssertFalse(stopped, "Stop must await the actual in-flight write before closeAll")
            await probe.release(0)
            try await self.waitUntil { stopped }
            await stop.value
            await barrier.value
            coordinator.submit(.history([self.entry("after stop")]))
            coordinator.flush()
            do {
                try await coordinator.waitUntilCurrent()
                XCTFail("A stopped coordinator cannot reopen")
            } catch is CancellationError {}
            let calls = await probe.calls()
            XCTAssertEqual(calls.count, 1)
            XCTAssertEqual(refreshCount(), 0, "Late work must not refresh search during termination")
        }
    }

    func testFailedReconcileFinishesBarrierAndExplicitRetryUsesLatestSnapshot() async throws {
        try await self.withProbe(failingCalls: [0]) { coordinator, probe, refreshCount in
            coordinator.submit(.history([self.entry("failed first snapshot")]))
            coordinator.flush()
            try await self.waitForCalls(1, in: probe)
            let latest = self.entry("latest retry snapshot")
            coordinator.submit(.history([latest]))
            var failed = false
            let barrier = Task {
                do {
                    try await coordinator.waitUntilCurrent()
                    XCTFail("The first reconcile is intentionally unavailable")
                } catch SearchReconcileProbe.Failure.unavailable {
                    failed = true
                }
            }
            await Task.yield()
            await probe.release(0)
            try await self.waitUntil { failed }
            try await barrier.value
            XCTAssertEqual(refreshCount(), 0)
            var retried = false
            let retry = Task { try await coordinator.waitUntilCurrent(); retried = true }
            try await self.waitForCalls(2, in: probe)
            let calls = await probe.calls()
            XCTAssertEqual(calls[1].records.map(\.id), [latest.id], "Retry cannot replay an older snapshot over newer input")
            await probe.release(1)
            try await self.waitUntil { retried }
            try await retry.value
            try await self.waitUntil { refreshCount() == 1 }
        }
    }

    func testPreparationTimeoutFinishesPromptlyWithoutStartingAnotherWorker() async throws {
        try await self.withProbe(preparationTimeout: .milliseconds(50)) { coordinator, probe, _ in
            coordinator.submit(.history([self.entry("temporarily slow snapshot")]))
            coordinator.flush()
            try await self.waitForCalls(1, in: probe)
            let start = ContinuousClock.now
            do {
                try await coordinator.waitUntilCurrent()
                XCTFail("The blocked writer must exceed the injected preparation deadline")
            } catch SearchIndexCoordinator.PreparationError.timedOut {}
            XCTAssertLessThan(start.duration(to: .now), .seconds(2))
            let before = await probe.calls()
            XCTAssertEqual(before.count, 1, "Timeout must not create another index worker")
            await probe.release(0)
            try await coordinator.waitUntilCurrent()
            let peak = await probe.maximumConcurrentCalls(.history)
            XCTAssertEqual(peak, 1)
        }
    }

    func testCancellingOneBarrierDoesNotCancelTheSharedIndexWorkerOrOtherWaiter() async throws {
        try await self.withProbe { coordinator, probe, _ in
            coordinator.submit(.history([self.entry("shared pending snapshot")]))
            coordinator.flush()
            try await self.waitForCalls(1, in: probe)
            var cancelled = false
            var survivorCompleted = false
            let first = Task {
                do {
                    try await coordinator.waitUntilCurrent()
                    XCTFail("This waiter was cancelled")
                } catch is CancellationError {
                    cancelled = true
                }
            }
            let survivor = Task { try await coordinator.waitUntilCurrent(); survivorCompleted = true }
            first.cancel()
            try await self.waitUntil { cancelled }
            try await first.value
            XCTAssertFalse(survivorCompleted)
            await probe.release(0)
            try await self.waitUntil { survivorCompleted }
            try await survivor.value
            let calls = await probe.calls()
            XCTAssertEqual(calls.count, 1)
        }
    }
}
