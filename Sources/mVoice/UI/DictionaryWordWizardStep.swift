import SwiftUI

enum DictionaryWordWizardStep: Equatable {
    case spelling, review, saved
}

enum DictionaryGlowResponse {
    static func energy(for level: CGFloat) -> Double {
        guard level.isFinite else { return 0 }
        return sqrt(Double(min(1, max(0, level))))
    }
}
