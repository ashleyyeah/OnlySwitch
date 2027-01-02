import ComposableArchitecture
import Extensions
import Foundation
import Testing
@testable import OnlyAgent

// MARK: - Fixtures

private let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

private func makeSnapshot(fetchedAt: Date = baseDate, remaining: Int = 94) -> AntigravityUsageSnapshot {
    let session = AntigravityQuotaWindow(remainingPercent: remaining, resetAt: baseDate.addingTimeInterval(3_600))
    let weekly = AntigravityQuotaWindow(remainingPercent: 98, resetAt: nil)
    return AntigravityUsageSnapshot(
        description: "Shared limits",
        groups: [.init(id: "Gemini Models", name: "Gemini Models", description: nil, buckets: [
            .init(id: "gemini-5h", name: "Five Hour", description: "Used some", window: "5h", quota: session),
            .init(id: "gemini-weekly", name: "Weekly", description: nil, window: "weekly", quota: weekly),
        ])],
        session: session,
        weekly: weekly,
        fetchedAt: fetchedAt
    )
}

private struct TestClock: Sendable {
    private let current = LockIsolated(baseDate)
    var now: Date { current.value }
    func advance(by interval: TimeInterval) { current.withValue { $0.addTimeInterval(interval) } }
}

/// Returns the given outcomes in order, without suspending. Running out of outcomes is a test failure.
private struct ScriptedRunner: Sendable {
    private let outcomes: LockIsolated<[Result<Data, AntigravityUsageError>]>
    private let count = LockIsolated(0)
    var calls: Int { count.value }

    init(_ outcomes: Result<Data, AntigravityUsageError>...) { self.outcomes = LockIsolated(outcomes) }

    func run() throws -> Data {
        count.withValue { $0 += 1 }
        let next = outcomes.withValue { $0.isEmpty ? nil : $0.removeFirst() }
        return try #require(next, "The runner was called more often than expected").get()
    }
}

private extension Result where Success == Data, Failure == AntigravityUsageError {
    static var payload: Self { .success(AntigravityUsageResponseTests.fullPayload) }
}

/// Every run stays suspended until the test finishes it. A cancelled run throws, like the real CLI run.
private actor ControlledRunner {
    private(set) var calls = 0
    private var pending: [CheckedContinuation<Data, any Error>] = []
    private var callWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func run() async throws -> Data {
        calls += 1
        for waiter in callWaiters where waiter.count <= calls { waiter.continuation.resume() }
        callWaiters.removeAll { $0.count <= calls }
        let data = try await withCheckedThrowingContinuation { pending.append($0) }
        try Task.checkCancellation()
        return data
    }

    func waitForCalls(_ count: Int) async {
        guard calls < count else { return }
        await withCheckedContinuation { callWaiters.append((count, $0)) }
    }

    /// Finishes every suspended run.
    func finish(_ result: Result<Data, AntigravityUsageError> = .payload) {
        let runs = pending
        pending = []
        for run in runs { run.resume(with: result.mapError { $0 as any Error }) }
    }
}

private struct StoreSpy: Sendable {
    let stored: LockIsolated<AntigravityUsageSnapshot?>
    /// One element per `save`, so a test can wait for a save nobody else is awaiting.
    let saves: AsyncStream<AntigravityUsageSnapshot?>
    private let savesContinuation: AsyncStream<AntigravityUsageSnapshot?>.Continuation

    init(_ snapshot: AntigravityUsageSnapshot? = nil) {
        stored = LockIsolated(snapshot)
        (saves, savesContinuation) = AsyncStream.makeStream()
    }

    var store: AntigravityUsageStore {
        AntigravityUsageStore(
            load: { stored.value },
            save: { snapshot in
                stored.setValue(snapshot)
                savesContinuation.yield(snapshot)
            }
        )
    }
}

private extension AntigravityUsageService {
    /// Starts a caller and returns once it has joined or started a run.
    ///
    /// The task and this method share the service's isolation, so this method can only resume after
    /// `fetch` reaches its first suspension. That makes joining deterministic, as long as `fetch`
    /// registers the in-flight run before it suspends.
    func startFetch(forceRefresh: Bool = false) async -> Task<AntigravityUsageSnapshot, any Error> {
        let (started, continuation) = AsyncStream<Void>.makeStream()
        let task = Task {
            continuation.finish()
            return try await self.fetch(forceRefresh: forceRefresh)
        }
        for await _ in started {}
        return task
    }

    func startPrefetch() async -> Task<Void, Never> {
        let (started, continuation) = AsyncStream<Void>.makeStream()
        let task = Task {
            continuation.finish()
            await self.prefetch()
        }
        for await _ in started {}
        return task
    }
}

// MARK: - Persistence

struct AntigravityUsageStoreTests {
    private let key = "AntigravityUsageStoreTests.snapshot"

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "AntigravityUsageStoreTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func snapshotSurvivesCoding() throws {
        let snapshot = makeSnapshot()
        let data = try JSONEncoder().encode(snapshot)
        #expect(try JSONDecoder().decode(AntigravityUsageSnapshot.self, from: data) == snapshot)
    }

    @Test(arguments: [(150, 100), (-5, 0), (42, 42)])
    func decodedQuotaWindowIsClamped(stored: Int, expected: Int) throws {
        let data = Data(#"{"remainingPercent":\#(stored)}"#.utf8)
        let window = try JSONDecoder().decode(AntigravityQuotaWindow.self, from: data)
        #expect(window == AntigravityQuotaWindow(remainingPercent: expected, resetAt: nil))
    }

    @Test func savedSnapshotIsLoadedByANewStore() throws {
        try withDefaults { defaults in
            let store = AntigravityUsageStore.userDefaults(defaults, key: key)
            #expect(store.load() == nil)
            store.save(makeSnapshot())
            #expect(AntigravityUsageStore.userDefaults(defaults, key: key).load() == makeSnapshot())
        }
    }

    @Test func savingNilRemovesTheStoredValue() throws {
        try withDefaults { defaults in
            let store = AntigravityUsageStore.userDefaults(defaults, key: key)
            store.save(makeSnapshot())
            store.save(nil)
            #expect(store.load() == nil)
            #expect(defaults.object(forKey: key) == nil)
        }
    }

    @Test func unreadableValuesLoadAsNil() throws {
        try withDefaults { defaults in
            let store = AntigravityUsageStore.userDefaults(defaults, key: key)
            defaults.set(Data("not json".utf8), forKey: key)
            #expect(store.load() == nil)
            defaults.set("wrong type", forKey: key)
            #expect(store.load() == nil)
        }
    }

    @Test func defaultKeyIsTheSharedSnapshotKey() throws {
        try withDefaults { defaults in
            AntigravityUsageStore.userDefaults(defaults).save(makeSnapshot())
            #expect(defaults.object(forKey: UserDefaults.Key.antigravityUsageSnapshot) != nil)
        }
    }

    @Test func noneStoresNothing() {
        let store = AntigravityUsageStore.none
        store.save(makeSnapshot())
        #expect(store.load() == nil)
    }
}

// MARK: - Cache

@Suite(.timeLimit(.minutes(1)))
struct AntigravityUsageCacheTests {
    private let clock = TestClock()

    @Test func cachedIsNilWithoutASnapshotAndNeverRunsTheCLI() async {
        let runner = ScriptedRunner()
        let service = AntigravityUsageService(runner: { try runner.run() }, now: { clock.now })
        #expect(await service.cached() == nil)
        #expect(runner.calls == 0)
    }

    @Test func cachedLoadsAnExpiredSnapshotFromTheStore() async {
        let runner = ScriptedRunner()
        let old = makeSnapshot(fetchedAt: baseDate.addingTimeInterval(-86_400))
        let service = AntigravityUsageService(runner: { try runner.run() }, now: { clock.now }, store: StoreSpy(old).store)
        #expect(await service.cached() == old)
        #expect(runner.calls == 0)
    }

    @Test func cachedReturnsTheLastFetchAfterItExpires() async throws {
        let runner = ScriptedRunner(.payload)
        let service = AntigravityUsageService(runner: { try runner.run() }, now: { clock.now })
        let fetched = try await service.fetch()
        clock.advance(by: 86_400)
        #expect(await service.cached() == fetched)
        #expect(runner.calls == 1)
    }

    @Test func freshPersistedSnapshotIsReturnedWithoutRunningTheCLI() async throws {
        let runner = ScriptedRunner()
        let persisted = makeSnapshot(fetchedAt: baseDate.addingTimeInterval(-299))
        let service = AntigravityUsageService(runner: { try runner.run() }, now: { clock.now }, store: StoreSpy(persisted).store)
        #expect(try await service.fetch() == persisted)
        #expect(runner.calls == 0)
    }

    @Test func expiredPersistedSnapshotIsReplacedAndSaved() async throws {
        let runner = ScriptedRunner(.payload)
        let spy = StoreSpy(makeSnapshot(fetchedAt: baseDate.addingTimeInterval(-300)))
        let service = AntigravityUsageService(runner: { try runner.run() }, now: { clock.now }, store: spy.store)
        let fetched = try await service.fetch()
        #expect(fetched.fetchedAt == baseDate)
        #expect(spy.stored.value == fetched)
        #expect(runner.calls == 1)
    }

    @Test func forceRefreshIgnoresAFreshPersistedSnapshot() async throws {
        let runner = ScriptedRunner(.payload)
        let service = AntigravityUsageService(runner: { try runner.run() }, now: { clock.now }, store: StoreSpy(makeSnapshot()).store)
        _ = try await service.fetch(forceRefresh: true)
        #expect(runner.calls == 1)
    }

    @Test(arguments: [AntigravityUsageError.signedOut, .cliNotFound])
    func losingTheAccountOrCLIClearsMemoryAndStore(error: AntigravityUsageError) async throws {
        let runner = ScriptedRunner(.payload, .failure(error))
        let spy = StoreSpy()
        let service = AntigravityUsageService(runner: { try runner.run() }, now: { clock.now }, store: spy.store)
        _ = try await service.fetch()
        try #require(spy.stored.value != nil)

        await #expect(throws: error) { try await service.fetch(forceRefresh: true) }
        #expect(spy.stored.value == nil)
        #expect(await service.cached() == nil)
    }

    @Test(arguments: [
        (Result<Data, AntigravityUsageError>.failure(.timeout), AntigravityUsageError.timeout),
        (.failure(.processFailed), .processFailed),
        (.success(Data("garbage".utf8)), .invalidResponse),
    ])
    func otherFailuresKeepTheOldSnapshot(
        outcome: Result<Data, AntigravityUsageError>, error: AntigravityUsageError
    ) async throws {
        let runner = ScriptedRunner(.payload, outcome)
        let spy = StoreSpy()
        let service = AntigravityUsageService(runner: { try runner.run() }, now: { clock.now }, store: spy.store)
        let old = try await service.fetch()

        await #expect(throws: error) { try await service.fetch(forceRefresh: true) }
        #expect(await service.cached() == old)
        #expect(spy.stored.value == old)
    }
}

// MARK: - Shared runs

@Suite(.timeLimit(.minutes(1)))
struct AntigravityUsageSharedRunTests {
    private func makeService(_ runner: ControlledRunner, store: AntigravityUsageStore = .none) -> AntigravityUsageService {
        AntigravityUsageService(runner: { try await runner.run() }, now: { baseDate }, store: store)
    }

    @Test(arguments: [false, true], [false, true])
    func concurrentFetchesShareOneRun(firstForces: Bool, secondForces: Bool) async throws {
        let runner = ControlledRunner()
        let service = makeService(runner)
        let first = await service.startFetch(forceRefresh: firstForces)
        await runner.waitForCalls(1)
        let second = await service.startFetch(forceRefresh: secondForces)
        await runner.finish()

        #expect(try await first.value == second.value)
        #expect(await runner.calls == 1)
    }

    @Test func concurrentFetchesShareAFailureAndTheNextFetchRunsAgain() async throws {
        let runner = ControlledRunner()
        let service = makeService(runner)
        let first = await service.startFetch()
        await runner.waitForCalls(1)
        let second = await service.startFetch()
        await runner.finish(.failure(.timeout))
        await #expect(throws: AntigravityUsageError.timeout) { try await first.value }
        await #expect(throws: AntigravityUsageError.timeout) { try await second.value }
        #expect(await runner.calls == 1)

        let retry = await service.startFetch()
        await runner.waitForCalls(2)
        await runner.finish()
        _ = try await retry.value
    }

    @Test func forceRefreshRunsAgainAfterASuccess() async throws {
        let runner = ControlledRunner()
        let service = makeService(runner)
        let first = await service.startFetch()
        await runner.waitForCalls(1)
        await runner.finish()
        _ = try await first.value

        let second = await service.startFetch(forceRefresh: true)
        await runner.waitForCalls(2)
        await runner.finish()
        _ = try await second.value
        #expect(await runner.calls == 2)
    }

    @Test func prefetchAndFetchShareOneRunInEitherOrder() async throws {
        let runner = ControlledRunner()
        let service = makeService(runner)
        let prefetch = await service.startPrefetch()
        await runner.waitForCalls(1)
        let fetch = await service.startFetch(forceRefresh: true)
        let secondPrefetch = await service.startPrefetch()
        await runner.finish()

        _ = try await fetch.value
        await prefetch.value
        await secondPrefetch.value
        #expect(await runner.calls == 1)
    }

    @Test func cancellingOneCallerDoesNotFailTheOther() async throws {
        let runner = ControlledRunner()
        let service = makeService(runner)
        let cancelled = await service.startFetch()
        await runner.waitForCalls(1)
        let other = await service.startFetch()
        cancelled.cancel()
        await runner.finish()

        #expect(try await other.value.fetchedAt == baseDate)
        _ = await cancelled.result
        #expect(await runner.calls == 1)
    }

    @Test func runIsCachedAndSavedAfterItsOnlyCallerIsCancelled() async throws {
        let runner = ControlledRunner()
        let spy = StoreSpy()
        let service = makeService(runner, store: spy.store)
        let caller = await service.startFetch()
        await runner.waitForCalls(1)
        caller.cancel()
        await runner.finish()

        var saves = spy.saves.makeAsyncIterator()
        let firstSave = await saves.next()
        let saved = try #require(firstSave.flatMap { $0 })
        #expect(saved.fetchedAt == baseDate)
        #expect(await service.cached() == saved)
        _ = await caller.result
    }
}

// MARK: - Prefetch

@Suite(.timeLimit(.minutes(1)))
struct AntigravityUsagePrefetchPolicyTests {
    private let clock = TestClock()

    @Test func prefetchFillsTheCacheAndThenSkipsWhileFresh() async throws {
        let runner = ScriptedRunner(.payload, .payload)
        let spy = StoreSpy()
        let service = AntigravityUsageService(runner: { try runner.run() }, now: { clock.now }, store: spy.store)
        await service.prefetch()
        #expect(await service.cached()?.fetchedAt == baseDate)
        #expect(spy.stored.value?.fetchedAt == baseDate)

        clock.advance(by: 299)
        await service.prefetch()
        #expect(runner.calls == 1)

        clock.advance(by: 1)
        await service.prefetch()
        #expect(runner.calls == 2)
    }

    @Test func prefetchSkipsWhenThePersistedSnapshotIsFresh() async {
        let runner = ScriptedRunner()
        let service = AntigravityUsageService(runner: { try runner.run() }, now: { clock.now }, store: StoreSpy(makeSnapshot()).store)
        await service.prefetch()
        #expect(runner.calls == 0)
    }

    @Test func prefetchRefreshesASnapshotDatedInTheFuture() async {
        let runner = ScriptedRunner(.payload)
        let future = makeSnapshot(fetchedAt: baseDate.addingTimeInterval(3600))
        let service = AntigravityUsageService(runner: { try runner.run() }, now: { clock.now }, store: StoreSpy(future).store)
        await service.prefetch()
        #expect(runner.calls == 1)
        #expect(await service.cached()?.fetchedAt == baseDate)
    }

    @Test(arguments: [
        Result<Data, AntigravityUsageError>.failure(.cliNotFound), .failure(.signedOut), .failure(.timeout),
        .failure(.processFailed), .success(Data("garbage".utf8)),
    ])
    func failedPrefetchWaitsFiveMinutesByDefault(outcome: Result<Data, AntigravityUsageError>) async {
        let runner = ScriptedRunner(outcome, .payload)
        let service = AntigravityUsageService(runner: { try runner.run() }, now: { clock.now })
        await service.prefetch()
        clock.advance(by: 299)
        await service.prefetch()
        #expect(runner.calls == 1)

        clock.advance(by: 1)
        await service.prefetch()
        #expect(runner.calls == 2)
        #expect(await service.cached() != nil)
    }

    @Test func failedFetchDelaysPrefetchButNotTheNextFetch() async throws {
        let runner = ScriptedRunner(.failure(.timeout), .payload)
        let service = AntigravityUsageService(runner: { try runner.run() }, now: { clock.now })
        await #expect(throws: AntigravityUsageError.timeout) { try await service.fetch() }
        await service.prefetch()
        #expect(runner.calls == 1)

        _ = try await service.fetch()
        #expect(runner.calls == 2)
    }

    @Test func successClearsTheBackoff() async throws {
        let runner = ScriptedRunner(.failure(.timeout), .payload, .payload)
        let service = AntigravityUsageService(
            runner: { try runner.run() }, now: { clock.now }, cacheTTL: 60, failureBackoff: 3_600
        )
        await service.prefetch()
        _ = try await service.fetch()

        // The snapshot has expired, but the first failure's backoff would still be running.
        clock.advance(by: 61)
        await service.prefetch()
        #expect(runner.calls == 3)
    }
}

// MARK: - Client and reducer

@MainActor
struct AntigravityUsageCachedReducerTests {
    @Test func testClientHasNoCacheAndPrefetchDoesNothing() async {
        let client = AntigravityUsageClient.testValue
        #expect(await client.cached() == nil)
        await client.prefetch()
    }

    @Test func taskShowsTheCachedSnapshotAndThenTheFetchedOne() async {
        let cached = makeSnapshot(remaining: 50)
        let fetched = makeSnapshot(fetchedAt: baseDate.addingTimeInterval(600), remaining: 40)
        let requests = LockIsolated<[String]>([])
        let store = TestStore(initialState: AntigravityUsageReducer.State()) {
            AntigravityUsageReducer()
        } withDependencies: {
            $0.antigravityUsageClient.cached = {
                requests.withValue { $0.append("cached") }
                return cached
            }
            $0.antigravityUsageClient.fetch = { forceRefresh in
                #expect(!forceRefresh)
                requests.withValue { $0.append("fetch") }
                return fetched
            }
        }
        await store.send(.task) { $0.isRefreshing = true }
        // Only the snapshot changes: the refresh is still running and nothing is stale.
        await store.receive(\.cachedResponse) { $0.snapshot = cached }
        await store.receive(\.usageResponse) {
            $0.snapshot = fetched
            $0.isRefreshing = false
        }
        #expect(requests.value == ["cached", "fetch"])
    }

    @Test func taskWithAnEmptyCacheOnlyFetches() async {
        let store = TestStore(initialState: AntigravityUsageReducer.State()) {
            AntigravityUsageReducer()
        } withDependencies: {
            $0.antigravityUsageClient.cached = { nil }
            $0.antigravityUsageClient.fetch = { _ in makeSnapshot() }
        }
        await store.send(.task) { $0.isRefreshing = true }
        await store.receive(\.usageResponse) {
            $0.snapshot = makeSnapshot()
            $0.isRefreshing = false
        }
    }

    @Test func taskDoesNotAskForTheCacheWhenASnapshotIsShown() async {
        let fetched = makeSnapshot(fetchedAt: baseDate.addingTimeInterval(600))
        let store = TestStore(initialState: AntigravityUsageReducer.State(snapshot: makeSnapshot())) {
            AntigravityUsageReducer()
        } withDependencies: {
            $0.antigravityUsageClient.cached = {
                Issue.record("The cache must not be read when a snapshot is already shown")
                return nil
            }
            $0.antigravityUsageClient.fetch = { _ in fetched }
        }
        await store.send(.task) { $0.isRefreshing = true }
        await store.receive(\.usageResponse) {
            $0.snapshot = fetched
            $0.isRefreshing = false
        }
    }

    @Test func failedFetchKeepsTheCachedSnapshotAndMarksItStale() async {
        let cached = makeSnapshot()
        let store = TestStore(initialState: AntigravityUsageReducer.State()) {
            AntigravityUsageReducer()
        } withDependencies: {
            $0.antigravityUsageClient.cached = { cached }
            $0.antigravityUsageClient.fetch = { _ in throw AntigravityUsageError.timeout }
        }
        await store.send(.task) { $0.isRefreshing = true }
        await store.receive(\.cachedResponse) { $0.snapshot = cached }
        await store.receive(\.usageResponse) {
            $0.isRefreshing = false
            $0.isStale = true
            $0.failure = .timeout
        }
    }

    @Test func cachedResponseDoesNotReplaceANewerSnapshot() async {
        let newer = makeSnapshot(fetchedAt: baseDate.addingTimeInterval(600))
        let store = TestStore(initialState: AntigravityUsageReducer.State(snapshot: newer)) {
            AntigravityUsageReducer()
        }
        await store.send(.cachedResponse(makeSnapshot()))
    }
}
