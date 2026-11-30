import Foundation

/// Folder names of the on-disk model caches.
///
/// The app sets `folderName` once at launch, before any model is loaded: normally the default, or the
/// folder of an older build while its models have not been copied over yet (so nothing is downloaded twice).
public enum ModelCacheLocation {
    public static let defaultFolderName = "mVoiceAudio"
    /// `~/Library/Application Support/<folderName>/Models`, and the compiled-model caches in Caches.
    nonisolated(unsafe) public static var folderName = defaultFolderName
    /// `<folderName>/Models`, relative to Application Support.
    public static var modelsRelativePath: String { folderName + "/Models" }
    /// Text-to-speech cache folder under `~/.cache` and `~/Library/Caches`.
    public static let ttsCacheFolderName = "mvoiceaudio"
}
