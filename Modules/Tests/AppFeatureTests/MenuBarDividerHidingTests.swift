//
//  MenuBarDividerHidingTests.swift
//  OnlySwitch
//

import Foundation
import Testing
@testable import AppFeature

@MainActor
private final class StubMenuBarSource: AXMenuBarSource {
    let isTrusted: Bool
    private let items: [AXMenuBarItemRecord]

    init(isTrusted: Bool, items: [AXMenuBarItemRecord]) {
        self.isTrusted = isTrusted
        self.items = items
    }

    func visibleMenuBarItems() throws -> [AXMenuBarItemRecord] {
        items
    }
}

@MainActor
struct MenuBarDividerHidingTests {
    private let own = "jacklandrin.OnlySwitch"

    @Test("main-only visibility check succeeds with only the main control present")
    func mainOnlyCheckAcceptsMainControl() {
        let resolver = AXMenuBarVisibleItemResolver(
            markerScreenX: { 500 }, mainItemScreenX: { 600 },
            ownBundleIdentifier: { own },
            source: StubMenuBarSource(isTrusted: true, items: [
                .init(midX: 600, bundleIdentifier: own, systemItemIdentifier: nil)
            ])
        )
        #expect(resolver.bothControlsVisible(requireMarker: false))
    }

    @Test("main-only visibility check fails when the main control is missing")
    func mainOnlyCheckRejectsMissingMainControl() {
        let resolver = AXMenuBarVisibleItemResolver(
            markerScreenX: { 500 }, mainItemScreenX: { 600 },
            ownBundleIdentifier: { own },
            source: StubMenuBarSource(isTrusted: true, items: [
                .init(midX: 500, bundleIdentifier: own, systemItemIdentifier: nil),
                .init(midX: 720, bundleIdentifier: "com.other.app", systemItemIdentifier: nil)
            ])
        )
        #expect(!resolver.bothControlsVisible(requireMarker: false))
    }

    @Test("hideDividerWhenCollapsed reads and writes the preference")
    func hideDividerWhenCollapsedRoundTripsPreference() {
        let preferences = Preferences.shared
        let original = preferences.hideMenuBarDividerWhenCollapsed
        defer { preferences.hideMenuBarDividerWhenCollapsed = original }
        let vm = HideMenubarIconsSettingVM(operatingSystemMajorVersion: { 27 })

        preferences.hideMenuBarDividerWhenCollapsed = true
        #expect(vm.hideDividerWhenCollapsed)

        vm.hideDividerWhenCollapsed = false
        #expect(!preferences.hideMenuBarDividerWhenCollapsed)

        vm.hideDividerWhenCollapsed = true
        #expect(preferences.hideMenuBarDividerWhenCollapsed)
    }
}