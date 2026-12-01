import Foundation

// mVoice: when the one «Поддержать автора» card may appear. Pure rules, no UI, so the
// Tests/SupportPromptScheduleTests.swift runner can check them with plain swiftc.
//
// Everything here stays on this Mac (UserDefaults). Nothing is sent anywhere: this is not
// the anonymous analytics in Sources/mVoice/Analytics.

/// Total dictation time and count on this Mac.
struct MVUsageTotals: Equatable {
    var seconds: Double = 0
    var dictations: Int = 0

    /// One dictation longer than this is a stuck recording, not speech: it counts as this much.
    static let longestCountedDictation: Double = 30 * 60

    mutating func add(seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        self.seconds += min(seconds, Self.longestCountedDictation)
        self.dictations += 1
    }

    var wholeHours: Int { Int(self.seconds / 3600) }
}

/// The card appears once in a lifetime, after 25 hours of dictation. Any answer ends it for good:
/// «Поддержать», «Не сейчас» or closing it. There are no reminders.
struct MVSupportPromptSchedule: Equatable {
    static let showAfterSeconds: Double = 25 * 3600

    var finished = false

    func isDue(totalSeconds: Double) -> Bool {
        !self.finished && totalSeconds >= Self.showAfterSeconds
    }

    mutating func finish() {
        self.finished = true
    }
}

/// UserDefaults storage for both. Keys are plain so a slot can be set up with `defaults write`.
enum MVSupportPromptStore {
    static let secondsKey = "MVUsageDictationSeconds"
    static let dictationsKey = "MVUsageDictationCount"
    static let finishedKey = "MVSupportPromptFinished"

    static func totals(_ defaults: UserDefaults = .standard) -> MVUsageTotals {
        MVUsageTotals(seconds: defaults.double(forKey: self.secondsKey), dictations: defaults.integer(forKey: self.dictationsKey))
    }

    static func save(_ totals: MVUsageTotals, _ defaults: UserDefaults = .standard) {
        defaults.set(totals.seconds, forKey: self.secondsKey)
        defaults.set(totals.dictations, forKey: self.dictationsKey)
    }

    static func schedule(_ defaults: UserDefaults = .standard) -> MVSupportPromptSchedule {
        MVSupportPromptSchedule(finished: defaults.bool(forKey: self.finishedKey))
    }

    static func save(_ schedule: MVSupportPromptSchedule, _ defaults: UserDefaults = .standard) {
        defaults.set(schedule.finished, forKey: self.finishedKey)
    }

    static func reset(_ defaults: UserDefaults = .standard) {
        for key in [self.secondsKey, self.dictationsKey, self.finishedKey] {
            defaults.removeObject(forKey: key)
        }
    }
}
