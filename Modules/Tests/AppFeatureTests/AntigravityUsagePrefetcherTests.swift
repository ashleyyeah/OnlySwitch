import Extensions
import Foundation
import OnlyControl
import Testing
@testable import AppFeature

@MainActor
struct AntigravityUsagePrefetcherTests {
    private let calls = TestMutex(0)

    private func withDefaults(_ body: (UserDefaults) async throws -> Void) async throws {
        let suite = "AntigravityUsagePrefetcherTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await body(defaults)
    }

    private func makePrefetcher(_ defaults: UserDefaults) -> AntigravityUsagePrefetcher {
        AntigravityUsagePrefetcher(defaults: defaults, prefetch: { [calls] in calls.withLock { $0 += 1 } })
    }

    private func saveLayout(_ kinds: [OnlyControlModuleKind], in defaults: UserDefaults) {
        let entries = kinds.map { OnlyControlLayout.Entry(id: $0.persistentID, size: $0.defaultSize) }
        OnlyControlLayoutClient.userDefaults(defaults).save(OnlyControlLayout(entries: entries))
    }

    private func setAppearance(_ appearance: SwitchListAppearance, in defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(appearance.rawValue), forKey: UserDefaults.Key.appearanceColumnCount)
    }

    @Test(arguments: [nil, true])
    func prefetchesWhenTheTabIsShown(storedVisibility: Bool?) async throws {
        try await withDefaults { defaults in
            if let storedVisibility { defaults.set(storedVisibility, forKey: UserDefaults.Key.showAntigravityUsageTab) }
            let task = try #require(makePrefetcher(defaults).prefetchIfVisible())
            await task.value
            #expect(calls.withLock { $0 } == 1)
        }
    }

    @Test func skipsWhenTheTabIsHiddenAndNoLayoutIsStored() async throws {
        try await withDefaults { defaults in
            defaults.set(false, forKey: UserDefaults.Key.showAntigravityUsageTab)
            #expect(makePrefetcher(defaults).prefetchIfVisible() == nil)
            setAppearance(.onlyControl, in: defaults)
            #expect(makePrefetcher(defaults).prefetchIfVisible() == nil)
            #expect(calls.withLock { $0 } == 0)
        }
    }

    @Test func prefetchesForAnOnlyControlModuleWhenTheTabIsHidden() async throws {
        try await withDefaults { defaults in
            defaults.set(false, forKey: UserDefaults.Key.showAntigravityUsageTab)
            setAppearance(.onlyControl, in: defaults)
            saveLayout([.brightness, .agentUsage(.antigravity)], in: defaults)
            let task = try #require(makePrefetcher(defaults).prefetchIfVisible())
            await task.value
            #expect(calls.withLock { $0 } == 1)
        }
    }

    @Test(arguments: [SwitchListAppearance.single, .dual])
    func ignoresTheModuleInOtherAppearances(appearance: SwitchListAppearance) async throws {
        try await withDefaults { defaults in
            defaults.set(false, forKey: UserDefaults.Key.showAntigravityUsageTab)
            setAppearance(appearance, in: defaults)
            saveLayout([.agentUsage(.antigravity)], in: defaults)
            #expect(makePrefetcher(defaults).prefetchIfVisible() == nil)
            #expect(calls.withLock { $0 } == 0)
        }
    }

    @Test func skipsWhenTheLayoutHasOnlyOtherUsageModules() async throws {
        try await withDefaults { defaults in
            defaults.set(false, forKey: UserDefaults.Key.showAntigravityUsageTab)
            setAppearance(.onlyControl, in: defaults)
            saveLayout([.agentUsage(.claude), .agentUsage(.codex)], in: defaults)
            #expect(makePrefetcher(defaults).prefetchIfVisible() == nil)
            #expect(calls.withLock { $0 } == 0)
        }
    }

    @Test func skipsWhenTheLayoutIsUnreadable() async throws {
        try await withDefaults { defaults in
            defaults.set(false, forKey: UserDefaults.Key.showAntigravityUsageTab)
            setAppearance(.onlyControl, in: defaults)
            defaults.set(Data("not json".utf8), forKey: UserDefaults.Key.onlyControlLayout)
            #expect(makePrefetcher(defaults).prefetchIfVisible() == nil)
            #expect(calls.withLock { $0 } == 0)
        }
    }

    @Test func visibilityIsReadOnEveryCall() async throws {
        try await withDefaults { defaults in
            let prefetcher = makePrefetcher(defaults)
            defaults.set(false, forKey: UserDefaults.Key.showAntigravityUsageTab)
            #expect(prefetcher.prefetchIfVisible() == nil)
            defaults.set(true, forKey: UserDefaults.Key.showAntigravityUsageTab)
            let task = try #require(prefetcher.prefetchIfVisible())
            await task.value
            #expect(calls.withLock { $0 } == 1)
        }
    }

    @Test func storedSnapshotStaysOutOfBackups() {
        let key = UserDefaults.Key.antigravityUsageSnapshot
        #expect(!SettingsBackup.isExportablePreference(key))
        #expect(!UserDefaults.Key.exportableKeys.contains(key))
        #expect(!UserDefaults.Key.sharedExportableKeys.contains(key))
    }
}
