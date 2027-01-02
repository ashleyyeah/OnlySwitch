import Extensions
import Foundation
import OSLog

/// Keeps the last usage snapshot across launches.
struct AntigravityUsageStore: Sendable {
    var load: @Sendable () -> AntigravityUsageSnapshot?
    /// `nil` removes the stored snapshot.
    var save: @Sendable (AntigravityUsageSnapshot?) -> Void

    static let none = Self(load: { nil }, save: { _ in })

    static func userDefaults(_ defaults: UserDefaults, key: String = UserDefaults.Key.antigravityUsageSnapshot) -> Self {
        // `UserDefaults` is documented as thread-safe but not declared `Sendable`.
        nonisolated(unsafe) let defaults = defaults
        return Self(
            load: {
                guard let data = defaults.object(forKey: key) as? Data else { return nil }
                do {
                    return try JSONDecoder().decode(AntigravityUsageSnapshot.self, from: data)
                } catch {
                    Logger.settings.warning("The stored Antigravity usage is unreadable")
                    return nil
                }
            },
            save: { snapshot in
                guard let snapshot else { return defaults.removeObject(forKey: key) }
                do {
                    defaults.set(try JSONEncoder().encode(snapshot), forKey: key)
                } catch {
                    Logger.settings.error("Failed to encode the Antigravity usage")
                }
            }
        )
    }
}
