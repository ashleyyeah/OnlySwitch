//
//  AntigravityUsagePrefetcher.swift
//  OnlySwitch
//

import Dependencies
import Extensions
import Foundation
import OnlyAgent
import OnlyControl

/// Refreshes Antigravity usage in the background, so it is already there when a panel opens.
@MainActor
struct AntigravityUsagePrefetcher {
    static let live = AntigravityUsagePrefetcher()

    private let defaults: UserDefaults
    private let prefetch: @Sendable () async -> Void

    init(
        defaults: UserDefaults = .standard,
        prefetch: @escaping @Sendable () async -> Void = {
            // The test value does nothing, so a test host never runs the CLI.
            @Dependency(\.antigravityUsageClient) var client
            await client.prefetch()
        }
    ) {
        self.defaults = defaults
        self.prefetch = prefetch
    }

    /// Returns `nil` without doing anything when no part of OnlySwitch shows Antigravity usage.
    @discardableResult
    func prefetchIfVisible() -> Task<Void, Never>? {
        guard isTabShown || isModuleShown else { return nil }
        return Task { [prefetch] in await prefetch() }
    }

    private var isTabShown: Bool {
        defaults.object(forKey: UserDefaults.Key.showAntigravityUsageTab) as? Bool ?? true
    }

    /// Only Control can show the usage as a module even when the tab is hidden.
    private var isModuleShown: Bool {
        // Stored as JSON by `UserDefaultValue`, which only reads the standard defaults.
        guard let data = defaults.data(forKey: UserDefaults.Key.appearanceColumnCount),
              (try? JSONDecoder().decode(String.self, from: data)) == SwitchListAppearance.onlyControl.rawValue,
              case let .loaded(layout) = OnlyControlLayoutClient.userDefaults(defaults).load()
        else { return false }
        let moduleID = OnlyControlModuleKind.agentUsage(.antigravity).persistentID
        return layout.entries.contains { $0.id == moduleID }
    }
}
