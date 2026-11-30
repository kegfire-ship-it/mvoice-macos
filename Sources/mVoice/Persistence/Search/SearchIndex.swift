import Foundation

/// In-memory full-text index for sidebar search. The coordinator rebuilds it on
/// demand from the authoritative history store and reconciles subsequent updates.
actor SearchIndex {
    static let shared = SearchIndex()

    struct ReconcileReport: Equatable, Sendable {
        var upserted = 0
        var deleted = 0
    }

    struct Hit: Equatable, Sendable {
        let id: UUID
        let score: Double
    }

    private var kinds: [SearchIndexKind: KindIndex] = [:]

    /// Applies one complete snapshot atomically. An older revision cannot replace
    /// a newer indexed document, and missing IDs are removed.
    @discardableResult
    func reconcile(_ kind: SearchIndexKind, with records: [SearchIndexRecord]) async throws -> ReconcileReport {
        try Task.checkCancellation()
        return self.kinds[kind, default: KindIndex()].reconcile(records)
    }

    func count(_ kind: SearchIndexKind) -> Int {
        self.kinds[kind]?.documents.count ?? 0
    }

    /// BM25 scores are comparable within one kind. The last searchable word can
    /// match either direction of a prefix, so results appear while the user types.
    func query(_ kind: SearchIndexKind, text: String, limit: Int) async throws -> [Hit] {
        guard limit > 0, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        try Task.checkCancellation()
        guard let index = self.kinds[kind], !index.postings.isEmpty else { return [] }
        return try index.query(text, limit: limit)
    }

    private nonisolated struct Document {
        let revision: UInt64
        let timestamp: Date
        let length: Int
        let frequencies: [String: Int]

        init(_ record: SearchIndexRecord) {
            self.revision = record.revision
            self.timestamp = record.timestamp
            var length = 0
            var frequencies: [String: Int] = [:]
            SearchTokenizer.forEachWord(in: record.text) { terms in
                // Count all tokens for length normalization, including stop words.
                length += terms.count
                for term in terms.compactMap(SearchTokenizer.searchableTerm) {
                    frequencies[term, default: 0] += 1
                }
            }
            self.length = length
            self.frequencies = frequencies
        }
    }

    private nonisolated struct KindIndex {
        private(set) var documents: [UUID: Document] = [:]
        private(set) var postings: [String: [UUID: Int]] = [:]
        private var vocabulary: [String] = []
        private var totalLength = 0

        mutating func reconcile(_ records: [SearchIndexRecord]) -> ReconcileReport {
            var wanted = Set<UUID>(minimumCapacity: records.count)
            var pending: [UUID: SearchIndexRecord] = [:]
            for record in records {
                wanted.insert(record.id)
                if let indexed = self.documents[record.id], indexed.revision >= record.revision { continue }
                if let queued = pending[record.id], queued.revision >= record.revision { continue }
                pending[record.id] = record
            }

            let stale = self.documents.keys.filter { !wanted.contains($0) }
            // Track membership changes. A term removed and reinserted by this
            // snapshot cancels out, so the sorted vocabulary can be reused.
            var changedTerms: Set<String> = []
            for id in stale {
                self.remove(id, changedTerms: &changedTerms)
            }
            for (id, record) in pending {
                self.remove(id, changedTerms: &changedTerms)
                let document = Document(record)
                self.documents[id] = document
                self.totalLength += document.length
                for (term, frequency) in document.frequencies {
                    if self.postings[term] == nil {
                        Self.toggle(term, in: &changedTerms)
                    }
                    self.postings[term, default: [:]][id] = frequency
                }
            }
            if !changedTerms.isEmpty {
                self.vocabulary = self.postings.keys.sorted()
            }
            return ReconcileReport(upserted: pending.count, deleted: stale.count)
        }

        private mutating func remove(_ id: UUID, changedTerms: inout Set<String>) {
            guard let document = self.documents.removeValue(forKey: id) else { return }
            self.totalLength -= document.length
            for term in document.frequencies.keys {
                self.postings[term]?.removeValue(forKey: id)
                if self.postings[term]?.isEmpty == true {
                    self.postings.removeValue(forKey: term)
                    Self.toggle(term, in: &changedTerms)
                }
            }
        }

        private static func toggle(_ term: String, in terms: inout Set<String>) {
            if !terms.insert(term).inserted {
                terms.remove(term)
            }
        }

        func query(_ text: String, limit: Int) throws -> [Hit] {
            let terms = try self.matchingTerms(text)
            guard !terms.isEmpty else { return [] }
            let documentCount = Double(self.documents.count)
            let averageLength = Double(self.totalLength) / documentCount
            let k1 = 1.2
            let b = 0.75
            let baseNormalization = k1 * (1 - b)
            let lengthNormalization = k1 * b / averageLength
            var scores: [UUID: Double] = [:]
            var visited = 0
            for (term, queryWeight) in terms {
                guard let posting = self.postings[term] else { continue }
                let df = Double(posting.count)
                let idf = log1p((documentCount - df + 0.5) / (df + 0.5))
                let weight = queryWeight * idf * (k1 + 1)
                for (id, frequency) in posting {
                    if visited.isMultiple(of: 256) { try Task.checkCancellation() }
                    visited += 1
                    guard let document = self.documents[id] else { continue }
                    let tf = Double(frequency)
                    let normalization = baseNormalization + lengthNormalization * Double(document.length)
                    scores[id, default: 0] += weight * tf / (tf + normalization)
                }
            }
            try Task.checkCancellation()
            var ranked = scores.map { id, score in
                (id: id, score: score, timestamp: self.documents[id]?.timestamp ?? .distantPast)
            }
            ranked.sort { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.timestamp != rhs.timestamp { return lhs.timestamp > rhs.timestamp }
                return lhs.id < rhs.id
            }
            try Task.checkCancellation()
            return ranked.prefix(limit).map { Hit(id: $0.id, score: $0.score) }
        }

        private func matchingTerms(_ text: String) throws -> [(term: String, weight: Double)] {
            var matches: [String: Double] = [:]
            var lastWord: [String] = []
            SearchTokenizer.forEachWord(in: text) { word in
                let terms = word.compactMap(SearchTokenizer.searchableTerm)
                guard !terms.isEmpty else { return }
                for term in lastWord where self.postings[term] != nil {
                    matches[term] = 1
                }
                lastWord = terms
            }
            for word in Set(lastWord) {
                try Task.checkCancellation()
                let expansion = try self.prefixMatches(for: word)
                guard !expansion.isEmpty else { continue }
                // Share a word's weight among its expansions. An earlier exact
                // match keeps full weight, and a term contributes only once.
                let weight = 1 / Double(expansion.count)
                for term in expansion {
                    matches[term] = max(matches[term] ?? 0, weight)
                }
            }
            try Task.checkCancellation()
            // Keep the same addition order regardless of the query word order.
            return matches.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        }

        private func prefixMatches(for word: String) throws -> [String] {
            // A single typed character is too broad to expand: match it exactly.
            guard word.count >= 2 else { return self.postings[word] == nil ? [] : [word] }
            var matches: [String] = []
            var index = self.lowerBound(for: word)
            while index < self.vocabulary.count, self.vocabulary[index].hasPrefix(word) {
                if index.isMultiple(of: 256) { try Task.checkCancellation() }
                matches.append(self.vocabulary[index])
                index += 1
            }

            var prefix = word[...]
            var length = prefix.count
            while length > 3 {
                if length.isMultiple(of: 256) { try Task.checkCancellation() }
                prefix.removeLast()
                length -= 1
                let term = String(prefix)
                if self.postings[term] != nil { matches.append(term) }
            }
            return matches
        }

        private func lowerBound(for word: String) -> Int {
            var lower = 0
            var upper = self.vocabulary.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if self.vocabulary[middle] < word {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            return lower
        }
    }
}

private nonisolated enum SearchTokenizer {
    private static let locale = Locale(identifier: "en_US_POSIX")
    private static let stopWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "been", "but", "by", "for", "from",
        "had", "has", "have", "he", "her", "his", "i", "in", "is", "it", "its", "of",
        "on", "or", "our", "she", "than", "that", "the", "their", "them", "then", "there",
        "these", "they", "this", "those", "to", "was", "we", "were", "will", "with", "you", "your",
    ]

    static func forEachWord(in text: String, _ emit: ([String]) -> Void) {
        let folded = text.lowercased().folding(options: .diacriticInsensitive, locale: self.locale)
        var part = String()
        var parts: [String] = []

        func finishWord() {
            if parts.isEmpty {
                if !part.isEmpty { emit(self.terms(in: part)) }
            } else {
                if !part.isEmpty { parts.append(part) }
                var terms = parts.flatMap { self.terms(in: $0) }
                if parts.count > 1 { terms.append(parts.joined()) }
                emit(terms)
                parts.removeAll(keepingCapacity: true)
            }
            part.removeAll(keepingCapacity: true)
        }

        for character in folded {
            if character.isLetter || character.unicodeScalars.first?.properties.generalCategory == .decimalNumber {
                part.append(character)
            } else if self.isJoiner(character), !part.isEmpty {
                parts.append(part)
                part.removeAll(keepingCapacity: true)
            } else {
                finishWord()
            }
        }
        finishWord()
    }

    private static func isJoiner(_ character: Character) -> Bool {
        switch character {
        case "'", "’", "-", "‐", "‑", "_", ".": true
        default: false
        }
    }

    private static func terms(in part: String) -> [String] {
        guard !part.utf8.allSatisfy({ $0 < 128 }) else { return [part] }
        var terms: [String] = []
        var plain = String()
        var previousCJK: Character?
        var isSingleCJK = false
        for character in part {
            if let scalar = character.unicodeScalars.first, self.isCJK(scalar) {
                if !plain.isEmpty {
                    terms.append(plain)
                    plain.removeAll(keepingCapacity: true)
                }
                if let previousCJK {
                    terms.append(String(previousCJK) + String(character))
                    isSingleCJK = false
                } else {
                    isSingleCJK = true
                }
                previousCJK = character
            } else {
                if isSingleCJK, let previousCJK { terms.append(String(previousCJK)) }
                previousCJK = nil
                isSingleCJK = false
                plain.append(character)
            }
        }
        if isSingleCJK, let previousCJK { terms.append(String(previousCJK)) }
        if !plain.isEmpty { terms.append(plain) }
        return terms
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F, 0xAC00...0xD7FF, // Hangul
             0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F, 0x1AFF0...0x1B16F, // Kana
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F,
             0x30000...0x323AF, 0x3005, 0x3007: // Han ideographs and iteration mark
            true
        default:
            false
        }
    }

    static func searchableTerm(_ term: String) -> String? {
        guard !self.stopWords.contains(term) else { return nil }
        guard term.utf8.allSatisfy({ (97...122).contains($0) }) else { return term }
        let length = term.utf8.count
        if length > 4, term.hasSuffix("ies") {
            return String(term.dropLast(3)) + "y"
        }
        // Remove a plural before handling -ing, so meetings and meeting agree.
        var stem = term[...]
        if length > 4, ["ches", "shes", "sses", "xes", "zes", "oes"].contains(where: { stem.hasSuffix($0) }) {
            stem.removeLast(2)
        } else if length > 3, stem.hasSuffix("s"), !stem.hasSuffix("ss"), !stem.hasSuffix("us"), !stem.hasSuffix("is") {
            stem.removeLast()
        }
        if stem.count > 5, stem.hasSuffix("ing") {
            stem.removeLast(3)
        } else if stem.count > 4, stem.hasSuffix("ed") {
            stem.removeLast(2)
        } else {
            return String(stem)
        }
        if let last = stem.last, "bdgmnprt".contains(last), stem.dropLast().last == last {
            stem.removeLast()
        }
        return String(stem)
    }
}
