import AppKit
@testable import mVoice
import Foundation
import SwiftUI
import XCTest
#if arch(arm64)
import MVoiceAudio
#endif

@MainActor
final class CustomDictionaryManualEntryTests: XCTestCase {
    // Keep these tests independent of a saved pronunciation preference.
    private var priorSharedFeaturesFlag: Any?

    override func setUp() {
        super.setUp()
        self.priorSharedFeaturesFlag = UserDefaults.standard.object(forKey: "DictionarySharedFeatureMatcherEnabled")
        UserDefaults.standard.set(true, forKey: "DictionarySharedFeatureMatcherEnabled")
    }

    override func tearDown() {
        UserDefaults.standard.set(self.priorSharedFeaturesFlag, forKey: "DictionarySharedFeatureMatcherEnabled")
        super.tearDown()
    }

    func testPronunciationDefaultsOnWithoutEnablingDiagnosticsAndPreservesOff() {
        let defaults = UserDefaults.standard
        let keys = [
            "DictionarySharedFeatureMatcherEnabled", "DictionaryPronunciationGeneration",
            "DictionaryNegativeLearningEnabled", "DictionaryNegativeComparisonEnabled",
        ]
        let savedPreferences = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, savedPreferences) {
                defaults.set(value, forKey: key)
            }
        }
        for key in keys {
            defaults.removeObject(forKey: key)
        }

        XCTAssertTrue(DictionaryMatcherExperiment.sharedFeaturesEnabled)
        XCTAssertTrue(DictionaryMatcherExperiment.positiveEnabled)
        XCTAssertTrue(DictionaryMatcherExperiment.needsFrames)
        XCTAssertFalse(DictionaryMatcherExperiment.collectNegatives)
        XCTAssertFalse(DictionaryMatcherExperiment.compareNegatives)

        let defaultGeneration = DictionaryMatcherExperiment.generation
        DictionaryMatcherExperiment.setEnabled(true)
        XCTAssertEqual(DictionaryMatcherExperiment.generation, defaultGeneration)

        DictionaryMatcherExperiment.setEnabled(false)
        XCTAssertEqual(defaults.object(forKey: keys[0]) as? Bool, false)
        XCTAssertFalse(DictionaryMatcherExperiment.sharedFeaturesEnabled)
        XCTAssertFalse(DictionaryMatcherExperiment.needsFrames)
        let disabledGeneration = DictionaryMatcherExperiment.generation
        XCTAssertNotEqual(disabledGeneration, defaultGeneration)
        DictionaryMatcherExperiment.setEnabled(false)
        XCTAssertEqual(DictionaryMatcherExperiment.generation, disabledGeneration)

        DictionaryMatcherExperiment.setEnabled(true)
        XCTAssertEqual(defaults.object(forKey: keys[0]) as? Bool, true)
        XCTAssertTrue(DictionaryMatcherExperiment.sharedFeaturesEnabled)
        XCTAssertNotEqual(DictionaryMatcherExperiment.generation, disabledGeneration)
        XCTAssertFalse(DictionaryMatcherExperiment.collectNegatives)
        XCTAssertFalse(DictionaryMatcherExperiment.compareNegatives)
    }

    func testTrainingRestartWaitsBeforeStartingAndClearsWaitingState() async {
        let restart = DictionaryTrainingRestart()
        let started = expectation(description: "Next example starts after the break")
        var calls = 0
        let notBefore = ContinuousClock.now.advanced(by: .milliseconds(80))
        restart.schedule(delay: .milliseconds(80), canContinue: { true }) {
            XCTAssertGreaterThanOrEqual(ContinuousClock.now, notBefore)
            calls += 1
            started.fulfill()
        }
        XCTAssertTrue(restart.isWaiting)
        XCTAssertEqual(calls, 0)
        await fulfillment(of: [started], timeout: 1)
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(restart.isWaiting)
    }

    func testCancelledAndSupersededTrainingRestartsCannotStartCapture() async {
        let restart = DictionaryTrainingRestart()
        let stale = expectation(description: "Cancelled examples cannot restart")
        stale.isInverted = true
        for _ in 0..<10 {
            restart.schedule(delay: .milliseconds(30), canContinue: { true }) { stale.fulfill() }
        }
        restart.cancel()
        XCTAssertFalse(restart.isWaiting)
        let current = expectation(description: "Only the current example starts")
        restart.schedule(delay: .milliseconds(20), canContinue: { true }) { current.fulfill() }
        await fulfillment(of: [current, stale], timeout: 0.15)
        XCTAssertFalse(restart.isWaiting)
    }

    func testTrainingRestartRechecksWhetherThePageStillWantsCapture() async {
        let restart = DictionaryTrainingRestart()
        var canContinue = true
        let stopped = expectation(description: "Changed word cannot restart the old capture")
        stopped.isInverted = true
        restart.schedule(delay: .milliseconds(20), canContinue: { canContinue }) { stopped.fulfill() }
        canContinue = false
        await fulfillment(of: [stopped], timeout: 0.1)
        XCTAssertFalse(restart.isWaiting)
    }

    func testSplitWordsRemainValidVoiceTrainingCorrections() async {
        let result = await VoiceTrainingAliasFilter.filter(["cedar creek", "john turner", "there", "the"])
        XCTAssertEqual(result.accepted, ["cedar creek", "john turner"])
        XCTAssertEqual(result.rejected, ["there", "the"])
    }

    func testOnlyExplicitManualSpellingsBypassTheBasicWordGuard() async {
        let result = await VoiceTrainingAliasFilter.filter(["the", "and", "cedar creek"], manuallyConfirmed: ["the", "absent"])
        XCTAssertEqual(result.accepted, ["the", "cedar creek"])
        XCTAssertEqual(result.rejected, ["and"])
        let invalid = await VoiceTrainingAliasFilter.filter(["", String(repeating: "x", count: 161)], manuallyConfirmed: ["", String(repeating: "x", count: 161)])
        XCTAssertTrue(invalid.accepted.isEmpty)
    }

    func testSpellingAndPronunciationReadinessAreIndependent() {
        for spellingCount in 0...4 {
            for pronunciationCount in 0...3 {
                for enabled in [false, true] {
                    let progress = DictionaryTrainingProgress(
                        spellingCount: spellingCount, pronunciationCount: pronunciationCount, pronunciationEnabled: enabled
                    )
                    XCTAssertEqual(progress.spellingReady, spellingCount >= 3)
                    XCTAssertEqual(progress.pronunciationReady, enabled && pronunciationCount >= 3)
                    XCTAssertEqual(progress.pronunciationNotice == nil, !enabled)
                    if enabled, spellingCount >= 3, pronunciationCount < 3 {
                        XCTAssertTrue(progress.pronunciationNotice?.contains("только исправления написания") == true)
                    }
                }
            }
        }
    }

    func testAlreadyCorrectSpellingsCanFinishAfterAnEmptyAttempt() {
        // Empty attempts reset the consecutive streak, but do not erase successful examples.
        let progress = DictionaryTrainingProgress(spellingCount: 3, pronunciationCount: 1, pronunciationEnabled: true)
        XCTAssertTrue(progress.spellingAlreadyCorrect(variants: [], lastOutput: "palermo", target: "Palermo"))
        XCTAssertFalse(progress.pronunciationReady)
        XCTAssertFalse(progress.spellingAlreadyCorrect(variants: ["pal ermo"], lastOutput: "palermo", target: "Palermo"))
        XCTAssertFalse(progress.spellingAlreadyCorrect(variants: [], lastOutput: "", target: "Palermo"))
        XCTAssertFalse(progress.spellingAlreadyCorrect(variants: [], lastOutput: "different", target: "Palermo"))
        let incomplete = DictionaryTrainingProgress(spellingCount: 2, pronunciationCount: 0, pronunciationEnabled: false)
        XCTAssertFalse(incomplete.spellingAlreadyCorrect(variants: [], lastOutput: "palermo", target: "Palermo"))
    }

    func testIncompletePronunciationAtLimitOffersABoundedRecovery() {
        let progress = DictionaryTrainingProgress(spellingCount: 20, pronunciationCount: 2, pronunciationEnabled: true)
        XCTAssertTrue(progress.spellingReady)
        XCTAssertFalse(progress.pronunciationReady)
        XCTAssertTrue(progress.pronunciationNotice?.contains("перезапишите голос") == true)
    }

    func testSpeechMonitorDeadlineStopsSilenceOnceAndCancelsOldDeadline() async {
        let monitor = DictionaryTrainingEndpointMonitor()
        let stale = expectation(description: "Old deadline cannot stop new capture")
        stale.isInverted = true
        let stopped = expectation(description: "Silence reaches bounded stop")
        monitor.start(isCurrent: { true }, audioGeneration: { 0 }, readChunk: { _ in [] }, maximumDuration: .milliseconds(20)) {
            stale.fulfill()
        }
        monitor.start(isCurrent: { true }, audioGeneration: { 0 }, readChunk: { _ in [] }, maximumDuration: .milliseconds(80)) {
            stopped.fulfill()
        }
        await fulfillment(of: [stopped, stale], timeout: 0.3)
        monitor.stop()
    }

    #if arch(arm64)
    func testAutomaticSpeechEndWorksWithPronunciationOffAndAcrossToggles() async throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Resources/dictation_fixture.wav")
        let samples = try AudioConverter().resampleAudioFile(path: fixture.path) + [Float](repeating: 0, count: 32_000)
        for toggleDuringCapture in [false, true] {
            DictionaryMatcherExperiment.setEnabled(toggleDuringCapture)
            let monitor = DictionaryTrainingEndpointMonitor()
            // Measure speech-end handling after the model is ready, as the word wizard does.
            await monitor.prepare()
            let stopped = expectation(description: "Speech ends independently of pronunciation")
            var callbacks = 0
            monitor.start(
                isCurrent: { true },
                audioGeneration: { 0 },
                readChunk: { offset in
                    if toggleDuringCapture, offset > 0 {
                        DictionaryMatcherExperiment.setEnabled(false)
                    }
                    let end = offset + DictionaryTrainingEndpointDetector.chunkSize
                    return end <= samples.count ? Array(samples[offset..<end]) : []
                },
                onSpeechEnded: { callbacks += 1; stopped.fulfill() }
            )
            await fulfillment(of: [stopped], timeout: 10)
            monitor.stop()
            XCTAssertEqual(callbacks, 1)
            XCTAssertFalse(DictionaryMatcherExperiment.sharedFeaturesEnabled)
        }
    }

    func testCancelledSpeechMonitorCannotStopReplacementCapture() async throws {
        let monitor = DictionaryTrainingEndpointMonitor()
        var current = true
        let read = expectation(description: "Old capture read")
        let staleCallback = expectation(description: "No callback for stale capture")
        staleCallback.isInverted = true
        monitor.start(
            isCurrent: { current },
            audioGeneration: { 0 },
            readChunk: { _ in
                current = false
                read.fulfill()
                return [Float](repeating: 0, count: DictionaryTrainingEndpointDetector.chunkSize)
            },
            onSpeechEnded: { staleCallback.fulfill() }
        )
        await fulfillment(of: [read], timeout: 10)
        monitor.stop()
        await fulfillment(of: [staleCallback], timeout: 0.2)
    }
    #endif

    #if arch(arm64)
    func testPronunciationRoutingRequiresEligibleProfiles() async throws {
        UserDefaults.standard.removeObject(forKey: "DictionarySharedFeatureMatcherEnabled")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PronunciationDictionaryStore(fileURL: directory.appendingPathComponent("profiles.json"))
        let entry = SettingsStore.CustomDictionaryEntry(triggers: ["cedar"], replacement: "CedarCreek")
        let provider = MVoiceAudioProvider(
            enhancementOptions: .init(experimentalUnifiedFinalEnabled: false, pronunciationMatchingEnabled: true, customDictionaryEntries: [entry]),
            pronunciationStore: store
        )
        let empty = try await provider.refreshPronunciationRoutingForTesting(modelKey: "parakeet-v2")
        XCTAssertFalse(empty, "Default-on must preserve ordinary dictation for text-only dictionaries")

        let capture = PronunciationEnrollmentCapture(values: [1, 0], sourceFrameCount: 6, modelKey: "parakeet-v2")
        try await store.upsert(dictionaryEntryID: entry.id, label: entry.replacement, modelKey: capture.modelKey, enrollments: [capture, capture])
        provider.resetStreamingPreviewCache()
        let incomplete = try await provider.refreshPronunciationRoutingForTesting(modelKey: capture.modelKey)
        XCTAssertFalse(incomplete, "Two recordings are not an eligible pronunciation profile")

        try await store.upsert(dictionaryEntryID: entry.id, label: entry.replacement, modelKey: capture.modelKey, enrollments: [capture])
        provider.resetStreamingPreviewCache()
        let enrolled = try await provider.refreshPronunciationRoutingForTesting(modelKey: capture.modelKey)
        XCTAssertTrue(enrolled, "A trained word still enables long-dictation matching")

        UserDefaults.standard.set(false, forKey: "DictionarySharedFeatureMatcherEnabled")
        let disabled = try await provider.refreshPronunciationRoutingForTesting(modelKey: capture.modelKey)
        XCTAssertFalse(disabled, "Saved Off must override loaded profiles")
        UserDefaults.standard.removeObject(forKey: "DictionarySharedFeatureMatcherEnabled")
        let reenabled = try await provider.refreshPronunciationRoutingForTesting(modelKey: capture.modelKey)
        XCTAssertTrue(reenabled, "Re-enabling must reload profiles even before the next recording")

        provider.resetStreamingPreviewCache()
        let incompatible = try await provider.refreshPronunciationRoutingForTesting(modelKey: "unrelated-model")
        XCTAssertFalse(incompatible, "Another model's profile must not change dictation routing")

        try await store.delete(dictionaryEntryID: entry.id)
        provider.resetStreamingPreviewCache()
        let deleted = try await provider.refreshPronunciationRoutingForTesting(modelKey: capture.modelKey)
        XCTAssertFalse(deleted, "Deleting the last voice word restores ordinary dictation")
    }

    func testProfileFreeRoutingPreservesExplicitUnifiedFinal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PronunciationDictionaryStore(fileURL: directory.appendingPathComponent("profiles.json"))
        for unified in [false, true] {
            let provider = MVoiceAudioProvider(
                enhancementOptions: .init(experimentalUnifiedFinalEnabled: unified, pronunciationMatchingEnabled: true, customDictionaryEntries: []),
                pronunciationStore: store
            )
            let incremental = try await provider.refreshPronunciationRoutingForTesting(modelKey: "parakeet-v2")
            XCTAssertEqual(incremental, unified, "The separate unified-final opt-in must keep its existing behavior")
        }
    }

    func testProfileFreeLongDictationPreservesTextAndWordTimings() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = MVoiceAudioProvider(
            modelOverride: .parakeetTDTv2,
            configureWordBoosting: false,
            enhancementOptions: .init(experimentalUnifiedFinalEnabled: false, pronunciationMatchingEnabled: true, customDictionaryEntries: []),
            pronunciationStore: PronunciationDictionaryStore(fileURL: directory.appendingPathComponent("profiles.json"))
        )
        try await provider.prepare()
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Resources/dictation_fixture.wav")
        let clip = try AudioConverter().resampleAudioFile(path: fixture.path)
        XCTAssertFalse(clip.isEmpty)
        let samples = Array(repeating: clip, count: 240_000 / max(1, clip.count) + 1).flatMap { $0 }
        XCTAssertGreaterThan(samples.count, 240_000)

        UserDefaults.standard.set(false, forKey: "DictionarySharedFeatureMatcherEnabled")
        provider.resetStreamingPreviewCache()
        let baseline = try await provider.transcribeWithWordTimings(samples)
        UserDefaults.standard.removeObject(forKey: "DictionarySharedFeatureMatcherEnabled")
        provider.resetStreamingPreviewCache()
        let preview = try await provider.transcribeStreaming(samples)
        XCTAssertFalse(preview.text.isEmpty)
        XCTAssertNil(provider.incrementalPreviewDeltaStart(totalSampleCount: samples.count + 16_000), "No unnecessary incremental session may start")
        let defaultOn = try await provider.transcribeWithWordTimings(samples)
        XCTAssertFalse(baseline.result.text.isEmpty)
        XCTAssertFalse(baseline.words.isEmpty)
        XCTAssertEqual(defaultOn.result.text, baseline.result.text)
        XCTAssertEqual(defaultOn.words.map(\.text), baseline.words.map(\.text))
        let final = try await provider.transcribeFinal(samples)
        XCTAssertEqual(final.text, baseline.result.text)
    }

    func testTrainingTranscribesSpellingsAcrossPronunciationToggle() async throws {
        let provider = MVoiceAudioProvider(modelOverride: .parakeetTDTv2, configureWordBoosting: false)
        try await provider.prepare()
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Resources/dictation_fixture.wav")
        let samples = try AudioConverter().resampleAudioFile(path: fixture.path)
        for enabled in [false, true, false] {
            DictionaryMatcherExperiment.setEnabled(enabled)
            let result = try await provider.transcribeDictionaryTraining(samples, capturePronunciation: enabled)
            XCTAssertFalse(result.text.isEmpty, "Spelling transcription must work with either toggle value")
            if enabled {
                XCTAssertNotNil(result.pronunciationEnrollment, "On must capture pronunciation alongside spellings")
            } else {
                XCTAssertNil(result.pronunciationEnrollment)
            }
            let entries = CustomDictionaryTrainingMerge.mergedEntries(
                current: [], replacement: "Correct spelling", triggers: [result.text], savePronunciation: false
            )
            XCTAssertEqual(entries.first?.replacement, "Correct spelling")
            XCTAssertEqual(entries.first?.triggers, try [XCTUnwrap(CustomDictionaryTrainingMerge.normalizedTrigger(result.text))])
        }
    }

    func testLegacyEdgePreparationOnlyUsesReadyCachedReferences() {
        let ids = (0..<3).map { _ in UUID() }
        let enrollments = ids.map { id in
            PronunciationEnrollmentCapture(values: [1, 0], sourceFrameCount: 2, modelKey: "parakeet-v2", inspectionID: id)
        }
        let profile = PronunciationDictionaryProfile(dictionaryEntryID: UUID(), label: "Word", modelKey: "parakeet-v2", hiddenSize: 2, enrollments: enrollments)
        XCTAssertTrue(MVoiceAudioProvider.preparedEdgeProfiles([profile], cache: [:]).isEmpty)
        let embedding = PronunciationEmbedding(values: [1, 0], sourceFrameCount: 2)
        let incomplete = Dictionary(uniqueKeysWithValues: ids.prefix(2).map { ($0, embedding) })
        XCTAssertTrue(MVoiceAudioProvider.preparedEdgeProfiles([profile], cache: incomplete).isEmpty)
        let cache = Dictionary(uniqueKeysWithValues: ids.map { ($0, embedding) })
        let ready = MVoiceAudioProvider.preparedEdgeProfiles([profile], cache: cache)
        XCTAssertEqual(ready.count, 1)
        XCTAssertTrue(ready[0].enrollments.allSatisfy { $0.edgeEmbedding == [1, 0] })
        XCTAssertEqual(MVoiceAudioProvider.preparedEdgeProfiles(ready, cache: [:]), ready, "New persisted edges need no cache or migration")
        DictionaryMatcherExperiment.setEnabled(false)
        XCTAssertTrue(MVoiceAudioProvider.preparedEdgeProfiles(ready, cache: cache).isEmpty)
    }

    func testTemporalCacheKeepsNinthWordAndRejectsOverflowWithoutEviction() {
        let frames = [DictionaryMatchFrames(hiddenSize: 2, values: [1, 0])]
        let entryBytes = 2 * MemoryLayout<Float>.size
        var cache = MVoiceAudioProvider.TemporalReferenceCache(byteLimit: 9 * entryBytes)
        for index in 0..<9 {
            XCTAssertTrue(cache.insert(frames, for: String(index)))
        }
        XCTAssertEqual(cache.byteCount, 9 * entryBytes)
        XCTAssertEqual(cache["0"], frames, "Adding a ninth word must preserve earlier references")
        XCTAssertFalse(cache.insert(frames, for: "overflow"))
        XCTAssertNil(cache["missing"], "An unprepared reference is a pure lookup miss")
        XCTAssertEqual(cache["0"], frames, "A miss or full cache must not evict existing words")
        XCTAssertTrue(cache.insert(frames, for: "0"))
        XCTAssertEqual(cache.byteCount, 9 * entryBytes, "Duplicate warming must not count memory twice")
        cache.retain(keys: ["0", "8"])
        XCTAssertEqual(cache.byteCount, 2 * entryBytes)
        XCTAssertNil(cache["1"])
        XCTAssertTrue(cache.insert(frames, for: "new"), "Deleting old profiles releases their memory")
        cache.removeAll()
        XCTAssertEqual(cache.byteCount, 0)
        XCTAssertNil(cache["0"])
    }
    #endif

    func testOriginalLearningPreservesThreeManualReferences() {
        let manual = (0..<3).map { index in
            PronunciationEnrollmentCapture(values: [Float(index)], sourceFrameCount: 1, modelKey: "parakeet-v2", inspectionID: UUID())
        }
        let original = (0..<12).map { index in
            PronunciationEnrollmentCapture(values: [Float(index)], sourceFrameCount: 1, modelKey: "parakeet-v2", originalAudioID: UUID())
        }
        let kept = PronunciationDictionaryStore.retainedEnrollments(manual + original)
        XCTAssertEqual(kept.count, 10)
        XCTAssertEqual(Array(kept.prefix(3)), manual)
        XCTAssertEqual(Array(kept.suffix(7)), Array(original.suffix(7)))
        XCTAssertEqual(PronunciationDictionaryStore.retainedEnrollments(original), Array(original.suffix(10)))
        XCTAssertEqual(PronunciationDictionaryStore.retainedEnrollments(Array(repeating: manual[0], count: 12)).count, 10)
    }

    func testOriginalReferenceReadsOnlyFocalPCMAndChecksEntry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PronunciationDictionaryStore(fileURL: directory.appendingPathComponent("profiles.json"))
        let entryID = UUID()
        let evidence = DictionaryLearningAudioEvidence(
            recordingID: UUID(),
            modelKey: "parakeet-v2",
            observedText: "word",
            sourceWordRange: 0..<1,
            sourceSampleRange: 0..<4,
            focalSampleRange: 1..<3,
            samples: [0.1, 0.2, 0.3, 0.4]
        )
        let capture = PronunciationEnrollmentCapture(values: [1, 0], sourceFrameCount: 1, modelKey: evidence.modelKey)
        let revision = await store.revision(for: entryID)
        _ = try await store.learnOriginalAudio(entryID: entryID, label: "Word", evidenceID: UUID(), evidence: evidence, capture: capture, expectedRevision: revision)
        let profiles = await store.allProfiles()
        let saved = try XCTUnwrap(profiles.first?.enrollments.first)
        let samples = try await store.originalAudioSamples(for: saved, entryID: entryID)
        XCTAssertEqual(samples, [0.2, 0.3])
        do {
            _ = try await store.originalAudioSamples(for: saved, entryID: UUID())
            XCTFail("A different entry must not reuse another word's recording")
        } catch {}
    }

    func testVoiceTrainingKeepsPronunciationWithoutBasicTextAliases() async {
        let filtered = await VoiceTrainingAliasFilter.filter(["a", "the", "and"])
        let entries = CustomDictionaryTrainingMerge.mergedEntries(
            current: [], replacement: "Lyft", triggers: filtered.accepted, savePronunciation: true
        )
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.replacement, "Lyft")
        XCTAssertEqual(entries.first?.triggers, ["lyft"], "Only the canonical spelling anchors the voice profile")
    }

    func testVoiceTrainingFilterPreservesExistingManualRules() async {
        let manual = SettingsStore.CustomDictionaryEntry(triggers: ["now"], replacement: "Lyft")
        let unrelated = SettingsStore.CustomDictionaryEntry(triggers: ["but"], replacement: "ManualChoice")
        let filtered = await VoiceTrainingAliasFilter.filter(["an", "the"])
        let entries = CustomDictionaryTrainingMerge.mergedEntries(
            current: [manual, unrelated], replacement: "Lyft", triggers: filtered.accepted, savePronunciation: true
        )
        XCTAssertEqual(entries, [manual, unrelated])
        XCTAssertEqual(CustomDictionaryManualEntry.normalizedTriggers(["but", "now", "right now"]), ["but", "now", "right now"])
    }

    func testBasicWordsCannotCreateTextOnlyTrainingRules() async {
        let filtered = await VoiceTrainingAliasFilter.filter(["the"])
        let entries = CustomDictionaryTrainingMerge.mergedEntries(
            current: [], replacement: "Lyft", triggers: filtered.accepted
        )
        XCTAssertTrue(entries.isEmpty)
    }

    func testVoiceTrainingCanSaveCorrectlySpelledWordsAndPhrasesWithoutPronunciation() async {
        let filtered = await VoiceTrainingAliasFilter.filter(["hello", "right now", "cedar creek"])
        let entries = CustomDictionaryTrainingMerge.mergedEntries(
            current: [], replacement: "CedarCreek", triggers: filtered.accepted
        )
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(Set(entries.first?.triggers ?? []), Set(["hello", "right now", "cedar creek"]))
    }

    func testRepeatedCorrectionKeepsTheReviewOpenWithoutReportingSuccess() {
        let entry = SettingsStore.CustomDictionaryEntry(triggers: ["super base"], replacement: "Supabase")
        let unrelated = SettingsStore.CustomDictionaryEntry(triggers: ["other"], replacement: "Other")
        self.withRestoredDictionary([entry, unrelated]) {
            let session = AutomaticDictionaryTrainingSession(
                candidate: .init(heardText: "Super base", correctedText: "Supabase"),
                asr: AppServices.shared.asr
            )
            var successes = 0
            session.onSuccess = { successes += 1 }

            session.addOnlyCorrection()

            XCTAssertEqual(SettingsStore.shared.customDictionaryEntries, [entry, unrelated])
            XCTAssertEqual(session.screen, .choice)
            XCTAssertEqual(successes, 0)
            XCTAssertTrue(session.hasError)
            XCTAssertTrue(session.statusMessage.contains("No new spelling corrections were saved"))
        }
    }

    func testANewCorrectionStillSavesAndReportsSuccess() {
        let unrelated = SettingsStore.CustomDictionaryEntry(triggers: ["other"], replacement: "Other")
        self.withRestoredDictionary([unrelated]) {
            let session = AutomaticDictionaryTrainingSession(
                candidate: .init(heardText: "Super base", correctedText: "Supabase"),
                asr: AppServices.shared.asr
            )
            var successes = 0
            session.onSuccess = { successes += 1 }

            session.addOnlyCorrection()

            let entries = SettingsStore.shared.customDictionaryEntries
            XCTAssertTrue(entries.contains(unrelated))
            XCTAssertEqual(entries.first(where: { $0.replacement == "Supabase" })?.triggers, ["super base"])
            XCTAssertEqual(session.screen, .success)
            XCTAssertEqual(successes, 1)
            XCTAssertFalse(session.hasError)
        }
    }

    private func correctionArchiveCandidate() throws -> AutomaticDictionaryCorrectionCandidate {
        let recording = try XCTUnwrap(DictionaryCorrectionRecording(model: "fixture", rawTranscript: "Nora", samples: [0.1]))
        var candidate = AutomaticDictionaryCorrectionCandidate(heardText: "Nora", correctedText: "Norah")
        candidate.trainingExample = DictionaryCorrectionExample.make(
            id: candidate.id,
            recording: recording,
            before: "Nora",
            after: "Norah",
            insertedRange: NSRange(location: 0, length: 4),
            heardWord: "Nora",
            correctedWord: "Norah"
        )
        return candidate
    }

    func testArchiveFailureKeepsDictionaryCorrectionAndExplainsMissingAudio() async throws {
        for error in [DictionaryCorrectionArchive.ArchiveError.capacityReached as Error, CocoaError(.fileWriteOutOfSpace)] {
            let finished = expectation(description: "Archive failure is shown")
            let session = try AutomaticDictionaryTrainingSession(
                candidate: self.correctionArchiveCandidate(),
                asr: AppServices.shared.asr,
                archiveExample: { _ in throw error }
            )
            session.onSuccess = { finished.fulfill() }
            self.withRestoredDictionary([]) {
                session.addOnlyCorrection()
                XCTAssertEqual(SettingsStore.shared.customDictionaryEntries.first?.replacement, "Norah")
                XCTAssertEqual(session.capturePhase, .processing)
                XCTAssertEqual(session.screen, .choice)
            }
            await fulfillment(of: [finished], timeout: 2)
            XCTAssertEqual(session.screen, .success)
            XCTAssertEqual(session.capturePhase, .idle)
            XCTAssertNotNil(session.archiveWarning)
            XCTAssertFalse(session.hasError, "The dictionary correction itself succeeded")
            if case DictionaryCorrectionArchive.ArchiveError.capacityReached = error {
                XCTAssertTrue(session.archiveWarning?.contains("archive is full") == true)
            }
        }
    }

    func testArchiveSuccessCompletesWithoutAWarning() async throws {
        let finished = expectation(description: "Archive succeeded")
        let session = try AutomaticDictionaryTrainingSession(
            candidate: self.correctionArchiveCandidate(),
                asr: AppServices.shared.asr,
            archiveExample: { $0.id }
        )
        session.onSuccess = { finished.fulfill() }
        self.withRestoredDictionary([]) {
            session.addOnlyCorrection()
            let savedEntries = SettingsStore.shared.customDictionaryEntries
            session.beginTraining()
            session.addOnlyCorrection()
            XCTAssertEqual(session.screen, .choice, "Training cannot interrupt an accepted audio save")
            XCTAssertEqual(session.capturePhase, .processing)
            XCTAssertEqual(session.statusMessage, "Сохраняю аудио на Mac…")
            XCTAssertEqual(SettingsStore.shared.customDictionaryEntries, savedEntries)
        }
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(session.screen, .success)
        XCTAssertEqual(session.capturePhase, .idle)
        XCTAssertNil(session.archiveWarning)
        XCTAssertEqual(session.archivedExampleID, session.candidate.id)
    }

    func testClosingAcceptedCorrectionDoesNotCancelArchiveOrReopenPrompt() async throws {
        let archived = expectation(description: "Accepted audio still saved")
        let noPrompt = expectation(description: "Closed prompt stays closed")
        noPrompt.isInverted = true
        let session = try AutomaticDictionaryTrainingSession(
            candidate: self.correctionArchiveCandidate(),
                asr: AppServices.shared.asr,
            archiveExample: {
                archived.fulfill()
                return $0.id
            }
        )
        session.onSuccess = { noPrompt.fulfill() }
        self.withRestoredDictionary([]) {
            session.addOnlyCorrection()
            session.cancel()
        }
        await fulfillment(of: [archived, noPrompt], timeout: 2)
        XCTAssertNotEqual(session.screen, .success)
    }

    func testKeepsWhitespaceOnlyReplacements() {
        XCTAssertEqual(CustomDictionaryManualEntry.sanitizedReplacement("\n"), "\n")
        XCTAssertEqual(CustomDictionaryManualEntry.sanitizedReplacement(" "), " ")
        XCTAssertEqual(CustomDictionaryManualEntry.sanitizedReplacement("\t"), "\t")
        XCTAssertEqual(CustomDictionaryManualEntry.sanitizedReplacement(""), "")
        XCTAssertEqual(CustomDictionaryManualEntry.sanitizedReplacement("  CedarCreek \n"), "CedarCreek")
    }

    func testRendersWhitespaceReplacementsVisibly() {
        XCTAssertEqual(CustomDictionaryManualEntry.replacementDisplayText("\n"), "⏎")
        XCTAssertEqual(CustomDictionaryManualEntry.replacementDisplayText(" "), "␣")
        XCTAssertEqual(CustomDictionaryManualEntry.replacementDisplayText("\t"), "⇥")
        XCTAssertEqual(CustomDictionaryManualEntry.replacementDisplayText(" \n"), "␣⏎")
        XCTAssertEqual(CustomDictionaryManualEntry.replacementDisplayText("CedarCreek"), "CedarCreek")
        XCTAssertEqual(CustomDictionaryManualEntry.replacementDisplayText(""), "")
    }

    func testInstantReplacementDoesNotEnterParakeetBoostVocabulary() {
        let replacement = SettingsStore.CustomDictionaryEntry(
            triggers: ["sean"],
            replacement: "Shaun"
        )
        let explicitBoost = ParakeetVocabularyStore.VocabularyConfig.Term(
            text: "CedarCreek",
            weight: 10,
            aliases: ["cedar creek"]
        )

        self.withRestoredDictionary([replacement]) {
            let terms = ParakeetVocabularyStore.normalizedBoostTerms([explicitBoost])

            XCTAssertEqual(terms.map(\.text), ["CedarCreek"])
            XCTAssertEqual(terms.first?.aliases, ["cedar creek"])
            XCTAssertFalse(terms.contains { $0.text.caseInsensitiveCompare("Shaun") == .orderedSame })
            XCTAssertFalse(terms.contains { $0.aliases.contains("sean") })
        }
    }

    func testInstantReplacementStillRequiresExactWholeWordTrigger() {
        let replacement = SettingsStore.CustomDictionaryEntry(
            triggers: ["sean"],
            replacement: "Shaun"
        )

        self.withRestoredDictionary([replacement]) {
            XCTAssertEqual(ASRService.applyCustomDictionary("Did you mean Monday?"), "Did you mean Monday?")
            XCTAssertEqual(ASRService.applyCustomDictionary("Ask sean Monday."), "Ask Shaun Monday.")
        }
    }

    func testWhitespaceReplacementSurvivesTransferAndReplacement() throws {
        let document = DictionaryTransferDocument(
            replacements: [DictionaryTransferReplacement(from: ["new line"], to: "\n")],
            customWords: []
        )

        let data = try DictionaryTransferService.shared.encode(document)
        let decoded = try DictionaryTransferService.shared.decode(data)
        let state = try DictionaryTransferService.importState(
            document: decoded,
            mode: .replace,
            currentReplacements: [],
            currentCustomWords: []
        )

        XCTAssertEqual(state.replacements.first?.replacement, "\n")
        self.withRestoredDictionary(state.replacements) {
            XCTAssertEqual(ASRService.applyCustomDictionary("first new line second"), "first\nsecond")
        }
    }

    func testWhitespaceReplacementsOwnAdjacentHorizontalSeparators() {
        let entries = [
            SettingsStore.CustomDictionaryEntry(triggers: ["new line"], replacement: "\n"),
            SettingsStore.CustomDictionaryEntry(triggers: ["new paragraph"], replacement: "\n\n"),
            SettingsStore.CustomDictionaryEntry(triggers: ["tab over"], replacement: "\t"),
            SettingsStore.CustomDictionaryEntry(triggers: ["little space"], replacement: " "),
        ]

        self.withRestoredDictionary(entries) {
            XCTAssertEqual(ASRService.applyCustomDictionary("first new line second"), "first\nsecond")
            XCTAssertEqual(ASRService.applyCustomDictionary("first  new paragraph  second"), "first\n\nsecond")
            XCTAssertEqual(ASRService.applyCustomDictionary("first tab over second"), "first\tsecond")
            XCTAssertEqual(ASRService.applyCustomDictionary("first   little space   second"), "first second")
            XCTAssertEqual(ASRService.applyCustomDictionary("first\n  new line  second"), "first\n\nsecond")
        }
    }

    func testTransferStillRejectsEmptyAndTrimsVisibleReplacement() throws {
        let document = DictionaryTransferDocument(
            replacements: [
                DictionaryTransferReplacement(from: ["empty"], to: ""),
                DictionaryTransferReplacement(from: ["cedar creek"], to: " CedarCreek \n"),
            ],
            customWords: []
        )

        let decoded = try DictionaryTransferService.shared.decode(DictionaryTransferService.shared.encode(document))

        XCTAssertEqual(decoded.replacements.count, 1)
        XCTAssertEqual(decoded.replacements.first?.to, "CedarCreek")
    }

    private func withRestoredDictionary(_ entries: [SettingsStore.CustomDictionaryEntry], run: () -> Void) {
        let original = SettingsStore.shared.customDictionaryEntries
        defer {
            SettingsStore.shared.customDictionaryEntries = original
            ASRService.invalidateDictionaryCache()
        }
        SettingsStore.shared.customDictionaryEntries = entries
        ASRService.invalidateDictionaryCache()
        run()
    }

    private func withRestoredDictionaryAsync(run: () async throws -> Void) async throws {
        let original = SettingsStore.shared.customDictionaryEntries
        defer {
            SettingsStore.shared.customDictionaryEntries = original
            ASRService.invalidateDictionaryCache()
        }
        try await run()
    }
}

extension CustomDictionaryManualEntryTests {
    private func inspectionFixture() -> DictionaryAudioInspection {
        DictionaryAudioInspection(
            samples: Array(repeating: 0, count: 320) + Array(repeating: 0.2, count: 1280) + Array(repeating: 0, count: 960),
            recordedSampleCount: 2400,
            frames: [.init(offset: 0, frameDuration: 0.08, hiddenSize: 2, values: [1, 0, 0, 1])],
            words: [.init(text: "word", start: 0, end: 0.16)],
            selectedStart: 0,
            selectedEnd: 0.16
        )
    }

    func testTrainingInspectionPersistsSeparatelyAndFollowsEnrollmentLifetime() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("profiles.json")
        let store = PronunciationDictionaryStore(fileURL: url)
        let entryID = UUID()
        var capture = PronunciationEnrollmentCapture(values: [1, 0], sourceFrameCount: 1, modelKey: "parakeet-v2")
        capture.pendingInspection = self.inspectionFixture()
        try await store.upsert(dictionaryEntryID: entryID, label: "word", modelKey: capture.modelKey, enrollments: [capture])
        let initial = await store.allProfiles()
        let id = try XCTUnwrap(initial.first?.enrollments.first?.inspectionID)
        XCTAssertNil(initial.first?.enrollments.first?.pendingInspection)
        XCTAssertNil(initial.first?.enrollments.first?.originalAudioID, "Diagnostics must not change original-audio matching eligibility")
        XCTAssertFalse(try XCTUnwrap(initial.first).isEligibleForMatching)
        XCTAssertNil(initial.first?.matchThreshold)
        let reloaded = PronunciationDictionaryStore(fileURL: url)
        let evidence = try await reloaded.inspection(for: id)
        XCTAssertEqual(evidence, capture.pendingInspection)
        let metadata = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(metadata.contains("samples"), "Do not inflate production profile reads with PCM or encoder matrices")
        for _ in 0..<10 {
            try await store.upsert(dictionaryEntryID: entryID, label: "word", modelKey: capture.modelKey, enrollments: [capture])
        }
        let kept = await store.allProfiles()
        XCTAssertEqual(kept.first?.enrollments.count, 10)
        do { _ = try await store.inspection(for: id); XCTFail("Evicted enrollment evidence must be removed") } catch {}
        let latestID = try XCTUnwrap(kept.first?.enrollments.last?.inspectionID)
        try await store.delete(dictionaryEntryID: entryID)
        do { _ = try await store.inspection(for: latestID); XCTFail("Deleting a word must remove diagnostic audio") } catch {}
    }

    func testInvalidInspectionDoesNotWriteOrChangeProfiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PronunciationDictionaryStore(fileURL: directory.appendingPathComponent("profiles.json"))
        let entryID = UUID()
        let legacy = PronunciationEnrollmentCapture(values: [1, 0], sourceFrameCount: 1, modelKey: "parakeet-v2")
        try await store.upsert(dictionaryEntryID: entryID, label: "word", modelKey: legacy.modelKey, enrollments: [legacy])
        let before = await store.allProfiles()
        var invalid = legacy
        var evidence = self.inspectionFixture()
        evidence.recordedSampleCount = Int.max
        invalid.pendingInspection = evidence
        do {
            try await store.upsert(dictionaryEntryID: entryID, label: "word", modelKey: legacy.modelKey, enrollments: [invalid])
            XCTFail("Invalid evidence should fail before activation")
        } catch {}
        let after = await store.allProfiles()
        XCTAssertEqual(after, before)
        XCTAssertNil(after.first?.enrollments.first?.inspectionID)
    }
}

extension CustomDictionaryManualEntryTests {
    func testEdgeTrimmingPreservesQuietInsideAndOriginalSamples() throws {
        let samples = [Float](repeating: 0, count: 16_000) + [Float](repeating: 0.1, count: 3200)
            + [Float](repeating: 0, count: 3200) + [Float](repeating: 0.1, count: 3200)
            + [Float](repeating: 0, count: 16_000)
        let range = try XCTUnwrap(DictionaryPronunciationExperiment.trimmedRange(samples))
        XCTAssertEqual(range, 14_080..<27_520)
        XCTAssertEqual(Array(samples[19_200..<22_400]), [Float](repeating: 0, count: 3200))
        XCTAssertNil(DictionaryPronunciationExperiment.trimmedRange([Float](repeating: 0, count: 3200)))
        XCTAssertNil(DictionaryPronunciationExperiment.trimmedRange(samples, within: -1..<10))
        XCTAssertEqual(samples.count, 41_600)
    }

    func testRelativeCalibrationUsesPairwiseAverageAndOneNormalizedCenter() throws {
        let vectors: [[Float]] = [[1, 0], [0.8, 0.6], [0.8, -0.6]]
        let result = try XCTUnwrap(DictionaryPronunciationExperiment.calibration(vectors))
        XCTAssertEqual(result.baseline, (0.8 + 0.8 + 0.28) / 3, accuracy: 0.00_001)
        XCTAssertEqual(result.center[0], 1, accuracy: 0.00_001)
        XCTAssertEqual(result.center[1], 0, accuracy: 0.00_001)
        XCTAssertEqual(Float(0.63) / Float(0.9), 0.7, accuracy: 0.00_001)
        XCTAssertNil(DictionaryPronunciationExperiment.calibration([[0, 0], [1, 0], [1, 0]]))
        XCTAssertNil(DictionaryPronunciationExperiment.calibration([[1], [1, 0], [1, 0]]))
        XCTAssertNil(DictionaryPronunciationExperiment.calibration([[1, 0], [1, 0]]))
    }

    func testEdgeCaptureFieldsPersistWithoutDiagnosticAudio() throws {
        var capture = PronunciationEnrollmentCapture(values: [1, 0], sourceFrameCount: 20, modelKey: "test")
        capture.edgeEmbedding = [0.8, 0.6]
        capture.edgeFrameCount = 10
        let decoded = try JSONDecoder().decode(PronunciationEnrollmentCapture.self, from: JSONEncoder().encode(capture))
        XCTAssertEqual(decoded.edgeEmbedding, capture.edgeEmbedding)
        XCTAssertEqual(decoded.edgeFrameCount, 10)
        XCTAssertNil(decoded.pendingInspection)
        XCTAssertEqual(decoded.values, [1, 0])
    }
}

extension CustomDictionaryManualEntryTests {
    func testEdgeMatchingRealAudioReplay() async throws {
        #if arch(arm64)
        guard let directory = ProcessInfo.processInfo.environment["FV_EDGE_REPLAY_DIR"] else {
            throw XCTSkip("Local-only audio replay requires FV_EDGE_REPLAY_DIR")
        }
        struct Clip: Decodable { let id: String; let path: String; let kind: String }
        let clips = try JSONDecoder().decode([Clip].self, from: Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent("clips.json")))
        let keys = ["DictionaryEdgeMatchingEnabled"]
        let previous = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        } }
        UserDefaults.standard.set(true, forKey: keys[0])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PronunciationDictionaryStore(fileURL: folder.appendingPathComponent("profiles.json"))
        let entry = SettingsStore.CustomDictionaryEntry(triggers: ["manimekalai"], replacement: "Manimekalai")
        let provider = MVoiceAudioProvider(
            modelOverride: .parakeetTDTv2,
            configureWordBoosting: false,
            enhancementOptions: MVoiceAudioProviderEnhancementOptions(experimentalUnifiedFinalEnabled: false, pronunciationMatchingEnabled: true, customDictionaryEntries: [entry]),
            pronunciationStore: store
        )
        try await provider.prepare()
        var captures: [PronunciationEnrollmentCapture] = []
        for clip in clips where clip.kind == "reference" {
            let samples = try AudioConverter().resampleAudioFile(path: clip.path)
            let result = try await provider.transcribeDictionaryTraining(samples, capturePronunciation: true)
            let capture = try XCTUnwrap(result.pronunciationEnrollment)
            XCTAssertEqual(capture.edgeEmbedding?.count, 1024)
            XCTAssertNil(capture.pendingInspection)
            captures.append(capture)
        }
        try await store.upsert(dictionaryEntryID: entry.id, label: entry.replacement, modelKey: "parakeet-v2", enrollments: captures)
        let profiles = await store.profiles(modelKey: "parakeet-v2")
        XCTAssertEqual(DictionaryPronunciationReferences.make(profiles: profiles).count, 1)
        for clip in clips where clip.kind != "reference" {
            let result = try await provider.transcribeFinal(AudioConverter().resampleAudioFile(path: clip.path))
            print("EDGE_REPLAY \(clip.id) \(clip.kind): \(result.text)")
            if clip.kind == "negative" { XCTAssertFalse(result.text.lowercased().contains("manimekalai"), clip.id) } else {
                XCTAssertTrue(result.text.lowercased().contains("manimekalai"), clip.id)
                XCTAssertFalse(result.text.lowercased().contains("megala"), "Must replace the complete misheard name")
            }
        }
        UserDefaults.standard.set(false, forKey: keys[0])
        XCTAssertEqual(DictionaryPronunciationReferences.make(profiles: profiles).count, 3)
        #endif
    }
}

#if arch(arm64)
extension CustomDictionaryManualEntryTests {
    /// Opt-in local replay uses saved audio read-only; never changes the user's dictionary.
    func testParakeetFamilySavedAudioReplay() async throws {
        guard ProcessInfo.processInfo.environment["FV_DICTIONARY_FAMILY_REPLAY"] == "1" else {
            throw XCTSkip("Set FV_DICTIONARY_FAMILY_REPLAY=1 to replay local dictionary audio")
        }
        let profiles = await PronunciationDictionaryStore.shared.allProfiles()
        let source = try XCTUnwrap(profiles.first {
            $0.modelKey == "parakeet-v2" && $0.hasTemporalRecordings && $0.enrollments.count >= 3
        })
        let audioID = try XCTUnwrap(source.enrollments.last?.inspectionID)
        let audio = try await PronunciationDictionaryStore.shared.inspection(for: audioID)
        let samples = Array(audio.samples.prefix(audio.recordedSampleCount))
        var entryIDs = Set<UUID>()
        let entries = profiles.filter { entryIDs.insert($0.dictionaryEntryID).inserted }.map {
            SettingsStore.CustomDictionaryEntry(id: $0.dictionaryEntryID, triggers: [], replacement: $0.label)
        }
        let provider = MVoiceAudioProvider(
            modelOverride: .parakeetTDT,
            configureWordBoosting: false,
            enhancementOptions: MVoiceAudioProviderEnhancementOptions(experimentalUnifiedFinalEnabled: false, pronunciationMatchingEnabled: true, customDictionaryEntries: entries)
        )
        try await provider.prepare()
        await provider.pronunciationReferencePreparationTask?.value
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Resources/dictation_fixture.wav")
        let negativeSamples = try AudioConverter().resampleAudioFile(path: fixture.path)
        DictionaryMatcherExperiment.setEnabled(false)
        let baselinePositive = try await provider.transcribeFinal(samples)
        let baselineNegative = try await provider.transcribeFinal(negativeSamples)
        DictionaryMatcherExperiment.setEnabled(true)
        provider.resetStreamingPreviewCache()
        let positive = try await provider.transcribeFinal(samples)
        print("FAMILY_REPLAY source=\(source.modelKey) target=\(provider.pronunciationModelKeyForTesting) expected=\(source.label) baseline=\(baselinePositive.text) output=\(positive.text)")
        XCTAssertTrue(positive.text.localizedCaseInsensitiveContains(source.label))
        let negative = try await provider.transcribeFinal(negativeSamples)
        print("FAMILY_REPLAY negative=\(negative.text)")
        XCTAssertEqual(negative.text, baselineNegative.text, "The complete saved dictionary must leave unrelated speech unchanged")
    }
}
#endif
