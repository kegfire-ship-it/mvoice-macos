import Foundation

extension SettingsStore {
    /// AI providers were removed. Old installs could still hold provider API keys in plain text
    /// in UserDefaults (`ProviderAPIKeys`, `apiKey` inside `SavedProviders`), which the removed
    /// provider code used to move to the Keychain on launch. Drop that data on every launch.
    func removeRetiredAIProviderSecrets() {
        for key in ["ProviderAPIKeys", "SavedProviders"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}
