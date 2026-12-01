import Foundation

@main
struct SupportPromptScheduleTests {
    static func main() {
        let hour: Double = 3600

        // Totals: ignores junk, caps a stuck recording.
        var totals = MVUsageTotals()
        totals.add(seconds: 0)
        totals.add(seconds: -5)
        totals.add(seconds: .nan)
        precondition(totals == MVUsageTotals())
        totals.add(seconds: 12)
        totals.add(seconds: 5 * hour)
        precondition(totals.dictations == 2)
        precondition(totals.seconds == 12 + MVUsageTotals.longestCountedDictation)
        precondition(MVUsageTotals(seconds: 25 * hour - 1, dictations: 1).wholeHours == 24)

        // Once, after 25 hours.
        var schedule = MVSupportPromptSchedule()
        precondition(!schedule.isDue(totalSeconds: 10 * hour))
        precondition(!schedule.isDue(totalSeconds: 25 * hour - 1))
        precondition(schedule.isDue(totalSeconds: 25 * hour))

        // Any answer: never again, however long they keep dictating.
        schedule.finish()
        precondition(!schedule.isDue(totalSeconds: 1000 * hour))

        // Storage round trip, defaults first.
        let suite = "mvoice.support-prompt-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(MVSupportPromptStore.schedule(defaults) == MVSupportPromptSchedule())
        precondition(MVSupportPromptStore.totals(defaults) == MVUsageTotals())
        MVSupportPromptStore.save(schedule, defaults)
        MVSupportPromptStore.save(totals, defaults)
        precondition(MVSupportPromptStore.schedule(defaults) == schedule)
        precondition(MVSupportPromptStore.totals(defaults) == totals)
        MVSupportPromptStore.reset(defaults)
        precondition(MVSupportPromptStore.schedule(defaults) == MVSupportPromptSchedule())

        print("Passed support prompt schedule cases")
    }
}
