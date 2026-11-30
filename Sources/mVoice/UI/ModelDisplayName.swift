import Foundation

/// Presentation only. Picker tags, history records and API requests keep their original IDs.
enum ModelDisplayName {
    static func forID(_ modelID: String) -> String {
        modelID.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
