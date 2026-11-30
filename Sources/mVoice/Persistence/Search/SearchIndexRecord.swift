import Foundation

/// The kinds of content the sidebar search indexes in Zeppelin. Each is one
/// record-only namespace, so results are grouped by kind rather than ranked across
/// kinds: BM25 scores from different namespaces are not comparable.
nonisolated enum SearchIndexKind: String, CaseIterable, Sendable {
    case history = "search-history"
}

/// One row as the index sees it: identity, a revision that rises when the text
/// changes, and the text itself. The stores build these; the index never reads a
/// store directly.
nonisolated struct SearchIndexRecord: Sendable, Equatable {
    let id: UUID
    /// Compared with what the namespace holds. A higher value re-indexes the row.
    /// Rows whose text never changes use 1; chats use their update time, and history
    /// entries the revision a restore bumped.
    let revision: UInt64
    let timestamp: Date
    let text: String

    init(id: UUID, revision: UInt64 = 1, timestamp: Date, text: String) {
        self.id = id
        self.revision = revision
        self.timestamp = timestamp
        self.text = text
    }

    /// Joins the searchable fields of a row. Empty fields are dropped so they do not
    /// add blank lines to the text.
    static func joined(_ parts: [String]) -> String {
        parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

extension TranscriptionHistoryEntry {
    /// What was pasted, plus where. Raw text is left out: the user remembers what
    /// landed in the document, and `processedText` is that text whether or not AI
    /// cleanup ran.
    ///
    /// An entry is immutable, so its revision only moves when a restore replaces the
    /// id with different text; everything else stays at the revision it was indexed at.
    nonisolated var searchRecord: SearchIndexRecord {
        SearchIndexRecord(
            id: self.id,
            revision: self.searchRevision ?? 1,
            timestamp: self.timestamp,
            text: SearchIndexRecord.joined([self.processedText, self.appName, self.windowTitle])
        )
    }
}
