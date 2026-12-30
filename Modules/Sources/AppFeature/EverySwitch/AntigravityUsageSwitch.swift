//
//  AntigravityUsageSwitch.swift
//  OnlySwitch
//

import Defines
import Extensions
import Foundation
import Switches

/// Controls whether the Antigravity Usage section is shown in OnlySwitch and OnlyControl.
final class AntigravityUsageSwitch: SwitchProvider, @unchecked Sendable {
    weak var delegate: SwitchDelegate?
    let type: SwitchType = .antigravityUsage

    private let visibility: @MainActor @Sendable () -> Bool
    private let setVisibility: @MainActor @Sendable (Bool) -> Void

    init(
        visibility: @escaping @MainActor @Sendable () -> Bool = {
            let defaults = UserDefaults.standard
            return defaults.object(forKey: UserDefaults.Key.showAntigravityUsageTab) as? Bool ?? true
        },
        setVisibility: @escaping @MainActor @Sendable (Bool) -> Void = { isVisible in
            UserDefaults.standard.set(isVisible, forKey: UserDefaults.Key.showAntigravityUsageTab)
        }
    ) {
        self.visibility = visibility
        self.setVisibility = setVisibility
    }

    @MainActor
    func currentStatus() async -> Bool {
        visibility()
    }

    @MainActor
    func currentInfo() async -> String {
        ""
    }

    @MainActor
    func operateSwitch(isOn: Bool) async throws {
        setVisibility(isOn)
        NotificationCenter.default.post(name: .changeSettings, object: nil)
    }

    func isVisible() -> Bool {
        true
    }
}
