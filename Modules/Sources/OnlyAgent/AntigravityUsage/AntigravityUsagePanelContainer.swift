import ComposableArchitecture
import SwiftUI

@available(macOS 14.0, *)
public struct AntigravityUsagePanelContainer: View {
    @State private var store: StoreOf<AntigravityUsageReducer>
    private let managesScrolling: Bool
    public init(managesScrolling: Bool = true) {
        self.managesScrolling = managesScrolling
        _store = State(initialValue: Store(initialState: AntigravityUsageReducer.State()) { AntigravityUsageReducer() })
    }
    public var body: some View { AntigravityUsageView(store: store, managesScrolling: managesScrolling) }
}