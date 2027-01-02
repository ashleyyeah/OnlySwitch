import CoreGraphics
import Testing
@testable import AppFeature

/// A full-screen Space slides the whole menu bar away, which says nothing about OnlySwitch's own controls.
@MainActor
struct MenuBarAutoHideTests {
    private let native = VisibilitySpy()

    private func coordinator() -> MenuBarIconHidingCoordinator {
        MenuBarIconHidingCoordinator(
            operatingSystemMajorVersion: { 27 },
            nativeApplier: native,
            legacyApplier: VisibilitySpy(),
            visibleItemResolver: native
        )
    }

    @Test("Controls missing because the whole menu bar is hidden leave the icons hidden")
    func hiddenBarIsNotAControlLoss() async throws {
        let controller = coordinator()
        controller.onControlLoss = { Issue.record("Unexpected loss while the menu bar is hidden") }
        controller.controlsPresent = { false }
        controller.menuBarShowsItems = { false }
        try await controller.setCollapsed(true)
        for _ in 0..<3 { await controller.verifyControlVisibility() }

        #expect(controller.appliedCollapse == true)
        #expect(native.requests == [.collapse(native.visibleItems)])
    }

    @Test("Controls missing from a visible menu bar still release the icons")
    func visibleBarIsAControlLoss() async throws {
        let controller = coordinator()
        controller.controlsPresent = { false }
        controller.menuBarShowsItems = { true }
        try await controller.setCollapsed(true)
        await controller.verifyControlVisibility()
        #expect(controller.appliedCollapse == true)
        await controller.verifyControlVisibility()

        #expect(controller.appliedCollapse == false)
        #expect(native.requests == [.collapse(native.visibleItems), .expand])
    }

    @Test("Misses on either side of a hidden menu bar do not add up")
    func hiddenBarResetsMisses() async throws {
        let controller = coordinator()
        var barVisible = true
        controller.controlsPresent = { false }
        controller.menuBarShowsItems = { barVisible }
        try await controller.setCollapsed(true)
        await controller.verifyControlVisibility()
        barVisible = false
        await controller.verifyControlVisibility()
        barVisible = true
        await controller.verifyControlVisibility()
        #expect(controller.appliedCollapse == true)
        await controller.verifyControlVisibility()
        #expect(controller.appliedCollapse == false)
    }

    @Test("Hiding succeeds when the menu bar slides away during verification", arguments: [false, true])
    func collapseVerification(barVisible: Bool) async {
        let controller = coordinator()
        controller.controlsVisible = { false }
        controller.menuBarShowsItems = { barVisible }
        try? await controller.setCollapsed(true)
        #expect(controller.appliedCollapse == !barVisible)
    }

    private static let display = CGRect(x: 0, y: 0, width: 1800, height: 1169)
    private static let bar = CGRect(x: 0, y: 0, width: 1800, height: 39)
    private static let clock = CGRect(x: 1700, y: 0, width: 90, height: 39)

    @Test("Another item in place proves the menu bar is showing")
    func itemInPlace() {
        #expect(MenuBarRowAX.showsItems(window: Self.bar, items: [Self.clock], bounds: Self.display))
    }

    @Test("A missing, empty, retracted or swiping menu bar proves nothing", arguments: [
        (nil, [clock]),
        (bar, []),
        (bar, [clock.offsetBy(dx: 0, dy: -39)]),
        (bar.offsetBy(dx: -516, dy: 0), [clock.offsetBy(dx: -516, dy: 0)]),
        (bar.offsetBy(dx: 0, dy: -39), [clock.offsetBy(dx: 0, dy: -39)]),
    ] as [(CGRect?, [CGRect])])
    func barNotInPlace(window: CGRect?, items: [CGRect]) {
        #expect(!MenuBarRowAX.showsItems(window: window, items: items, bounds: Self.display))
    }
}
