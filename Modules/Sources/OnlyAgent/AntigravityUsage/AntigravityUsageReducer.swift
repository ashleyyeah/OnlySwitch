import ComposableArchitecture
import Foundation

@Reducer
public struct AntigravityUsageReducer {
    @ObservableState
    public struct State: Equatable {
        public var snapshot: AntigravityUsageSnapshot?
        public var isRefreshing = false
        public var isStale = false
        public var failure: AntigravityUsageError?
        public init(snapshot: AntigravityUsageSnapshot? = nil) { self.snapshot = snapshot }
    }
    public enum Action: Equatable {
        case task, refreshTapped, cancel, dismissFailure
        case cachedResponse(AntigravityUsageSnapshot)
        case usageResponse(Result<AntigravityUsageSnapshot, AntigravityUsageError>)
    }
    @Dependency(\.antigravityUsageClient) private var client
    private enum CancelID { case refresh }
    public init() {}
    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                guard !state.isRefreshing else { return .none }
                return refresh(&state, forceRefresh: false, showsCache: state.snapshot == nil)
            case .refreshTapped:
                return refresh(&state, forceRefresh: true)
            case let .cachedResponse(snapshot):
                if let shown = state.snapshot, shown.fetchedAt >= snapshot.fetchedAt { return .none }
                state.snapshot = snapshot
                return .none
            case let .usageResponse(.success(snapshot)):
                state.snapshot = snapshot; state.isRefreshing = false; state.isStale = false; state.failure = nil
                return .none
            case let .usageResponse(.failure(error)):
                state.isRefreshing = false; state.isStale = state.snapshot != nil; state.failure = error
                return .none
            case .cancel:
                state.isRefreshing = false
                return .cancel(id: CancelID.refresh)
            case .dismissFailure:
                state.failure = nil
                return .none
            }
        }
    }

    private func refresh(_ state: inout State, forceRefresh: Bool, showsCache: Bool = false) -> Effect<Action> {
        state.isRefreshing = true
        state.failure = nil
        return .run { [client] send in
            if showsCache, let cached = await client.cached() {
                await send(.cachedResponse(cached))
            }
            do {
                let snapshot = try await client.fetch(forceRefresh)
                try Task.checkCancellation()
                await send(.usageResponse(.success(snapshot)))
            } catch is CancellationError {
                if !Task.isCancelled { await send(.cancel) }
                return
            }
            catch let error as URLError where error.code == .cancelled {
                if !Task.isCancelled { await send(.cancel) }
                return
            }
            catch let error as AntigravityUsageError {
                guard !Task.isCancelled else { return }
                await send(.usageResponse(.failure(error)))
            }
            catch {
                guard !Task.isCancelled else { return }
                await send(.usageResponse(.failure(.processFailed)))
            }
        }.cancellable(id: CancelID.refresh, cancelInFlight: true)
    }
}