import Foundation
import OSLog

// MARK: - Re-exports

// Re-export all types and classes from the separate module files
// Since they're in the same module, they're already available when importing MVoiceAudio

// MARK: - Backward Compatibility

/// Backward compatibility alias for the old config name
public typealias SpeakerDiarizationConfig = DiarizerConfig

/// Backward compatibility alias for the old error type
public typealias SpeakerDiarizationError = DiarizerError

// The Swift Programming Language
// https://docs.swift.org/swift-book

/// MVoiceAudio: on-device speech recognition, diarization and VAD for mVoice (based on FluidAudio).
///
/// This package provides speaker diarization and embedding extraction capabilities
/// optimized for macOS and iOS using Apple's machine learning framework.

