import Foundation

/// Bounded local diagnostic evidence. Never used to change production matching.
nonisolated struct DictionaryAudioInspection: Codable, Equatable, Sendable {
    struct Frames: Codable, Equatable, Sendable {
        let offset: Double
        let frameDuration: Double
        let hiddenSize: Int
        let values: [Float]
        var count: Int { self.hiddenSize > 0 ? self.values.count / self.hiddenSize : 0 }
    }

    struct Word: Codable, Equatable, Sendable {
        let text: String
        let start: Double
        let end: Double
    }

    let samples: [Float] // Exact 16 kHz model input, including any minimum-length padding.
    var recordedSampleCount: Int
    let frames: [Frames]
    let words: [Word]
    let selectedStart: Double
    let selectedEnd: Double
    var duration: Double { Double(self.recordedSampleCount) / 16_000 }
    var paddedDuration: Double { Double(self.samples.count) / 16_000 }

    var isValid: Bool {
        guard !self.samples.isEmpty, self.samples.count <= 16_000 * 120,
              self.recordedSampleCount > 0, self.recordedSampleCount <= self.samples.count,
              self.samples.allSatisfy(\.isFinite), self.frames.count <= 9, !self.frames.isEmpty,
              self.selectedStart.isFinite, self.selectedEnd.isFinite,
              self.selectedStart >= 0, self.selectedStart < self.selectedEnd,
              self.selectedEnd <= self.paddedDuration + 0.081
        else { return false }
        var previousEnd = 0.0
        for frame in self.frames {
            guard frame.offset.isFinite, frame.offset >= previousEnd - 0.081,
                  frame.frameDuration == 0.08, frame.hiddenSize > 0, frame.hiddenSize <= 2048,
                  frame.values.count % frame.hiddenSize == 0, !frame.values.isEmpty, frame.count <= 190,
                  frame.values.allSatisfy(\.isFinite),
                  frame.offset + Double(frame.count) * frame.frameDuration <= self.paddedDuration + 0.081
            else { return false }
            previousEnd = frame.offset + Double(frame.count) * frame.frameDuration
        }
        return true
    }
}

// Compact Float32 blobs avoid serializing millions of boxed floating-point values.
// Supported Macs are little-endian; the stored format is explicitly versioned.
extension DictionaryAudioInspection {
    private enum CodingKeys: String, CodingKey {
        case version, samples, recordedSampleCount, frames, words, selectedStart, selectedEnd
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Int.self, forKey: .version) == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: values, debugDescription: "Unsupported inspection format")
        }
        self.samples = try Self.floats(from: values.decode(Data.self, forKey: .samples))
        self.recordedSampleCount = try values.decode(Int.self, forKey: .recordedSampleCount)
        self.frames = try values.decode([Frames].self, forKey: .frames)
        self.words = try values.decode([Word].self, forKey: .words)
        self.selectedStart = try values.decode(Double.self, forKey: .selectedStart)
        self.selectedEnd = try values.decode(Double.self, forKey: .selectedEnd)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(1, forKey: .version)
        try values.encode(self.samples.withUnsafeBytes { Data($0) }, forKey: .samples)
        try values.encode(self.recordedSampleCount, forKey: .recordedSampleCount)
        try values.encode(self.frames, forKey: .frames)
        try values.encode(self.words, forKey: .words)
        try values.encode(self.selectedStart, forKey: .selectedStart)
        try values.encode(self.selectedEnd, forKey: .selectedEnd)
    }

    private static func floats(from data: Data) throws -> [Float] {
        guard data.count % MemoryLayout<Float>.size == 0, data.count <= 8_000_000 else {
            throw DictionaryMatchPlaygroundError.unavailable("Invalid inspection audio or encoder data.")
        }
        var values = [Float](repeating: 0, count: data.count / MemoryLayout<Float>.size)
        _ = values.withUnsafeMutableBytes { destination in data.copyBytes(to: destination) }
        return values
    }
}

extension DictionaryAudioInspection.Frames {
    private enum CodingKeys: String, CodingKey { case offset, frameDuration, hiddenSize, values }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.offset = try container.decode(Double.self, forKey: .offset)
        self.frameDuration = try container.decode(Double.self, forKey: .frameDuration)
        self.hiddenSize = try container.decode(Int.self, forKey: .hiddenSize)
        self.values = try DictionaryAudioInspection.floats(from: container.decode(Data.self, forKey: .values))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.offset, forKey: .offset)
        try container.encode(self.frameDuration, forKey: .frameDuration)
        try container.encode(self.hiddenSize, forKey: .hiddenSize)
        try container.encode(self.values.withUnsafeBytes { Data($0) }, forKey: .values)
    }
}
