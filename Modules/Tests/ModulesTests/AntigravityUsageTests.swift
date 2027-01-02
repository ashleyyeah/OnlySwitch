import ComposableArchitecture
import Foundation
import Testing
@testable import OnlyAgent

struct AntigravityUsageResponseTests {
    static let fullPayload = Data("""
    {
      "conversation_id": "",
      "status": "SUCCESS",
      "response": "...",
      "command": {
        "name": "usage",
        "data": {
          "description": "Within each group, models share a weekly limit and a 5-hour limit.",
          "groups": [
            {
              "name": "Gemini Models",
              "description": "Models within this group: Gemini Neon, Gemini Carbon",
              "buckets": [
                {
                  "id": "gemini-weekly",
                  "name": "Weekly Limit Remaining",
                  "description": "You have used some of your weekly limit.",
                  "window": "weekly",
                  "remaining_fraction": 0.9832667112350464,
                  "reset_time": "2026-12-31T05:51:59Z"
                },
                {
                  "id": "gemini-5h",
                  "name": "Five Hour Limit Remaining",
                  "window": "5h",
                  "remaining_fraction": 0.9415930509567261,
                  "reset_time": "2026-12-29T07:44:55Z"
                }
              ]
            },
            {
              "name": "Claude and GPT models",
              "description": "Models within this group: Claude Opus 5.5, Claude Sonnet 5.5",
              "buckets": [
                { "id": "3p-weekly", "name": "Weekly Limit Remaining", "window": "weekly", "remaining_fraction": 1 },
                { "id": "3p-5h", "name": "Five Hour Limit Remaining", "window": "5h", "remaining_fraction": 1 }
              ]
            }
          ]
        }
      }
    }
    """.utf8)

    @Test func decodesFullPayload() throws {
        let fetchedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = try AntigravityUsageResponse.decode(Self.fullPayload, fetchedAt: fetchedAt)
        #expect(snapshot.description == "Within each group, models share a weekly limit and a 5-hour limit.")
        #expect(snapshot.fetchedAt == fetchedAt)
        #expect(snapshot.groups.count == 2)
        #expect(snapshot.groups[0].name == "Gemini Models")
        #expect(snapshot.groups[0].buckets.count == 2)
        let weekly = try #require(snapshot.groups[0].buckets.first(where: { $0.window == "weekly" }))
        let fiveHour = try #require(snapshot.groups[0].buckets.first(where: { $0.window == "5h" }))
        #expect(weekly.quota.remainingPercent == 98)
        #expect(fiveHour.quota.remainingPercent == 94)
        #expect(weekly.quota.resetAt != nil)
        #expect(fiveHour.quota.resetAt != nil)
        let secondWeekly = try #require(snapshot.groups[1].buckets.first(where: { $0.window == "weekly" }))
        let secondFiveHour = try #require(snapshot.groups[1].buckets.first(where: { $0.window == "5h" }))
        #expect(secondWeekly.quota.remainingPercent == 100)
        #expect(secondFiveHour.quota.remainingPercent == 100)
        #expect(secondWeekly.quota.resetAt == nil)
    }

    @Test func primaryWindowsComeFromGeminiGroup() throws {
        let snapshot = try AntigravityUsageResponse.decode(Self.fullPayload, fetchedAt: .now)
        let geminiWeekly = try #require(snapshot.groups[0].buckets.first(where: { $0.window == "weekly" })).quota
        let geminiFiveHour = try #require(snapshot.groups[0].buckets.first(where: { $0.window == "5h" })).quota
        #expect(snapshot.weekly == geminiWeekly)
        #expect(snapshot.session == geminiFiveHour)
    }

    @Test func clampsOutOfRangeFractions() throws {
        let payload = Data("""
        {"status":"SUCCESS","command":{"data":{"groups":[{"name":"G","buckets":[
          {"id":"a","name":"a","window":"5h","remaining_fraction":-0.2},
          {"id":"b","name":"b","window":"weekly","remaining_fraction":1.5}]}]}}}
        """.utf8)
        let snapshot = try AntigravityUsageResponse.decode(payload, fetchedAt: .now)
        #expect(snapshot.groups[0].buckets[0].quota.remainingPercent == 0)
        #expect(snapshot.groups[0].buckets[1].quota.remainingPercent == 100)
    }

    @Test func nonSuccessStatusThrowsInvalidResponse() {
        let payload = Data("""
        {"status":"ERROR","command":{"data":{"groups":[]}}}
        """.utf8)
        #expect(throws: AntigravityUsageError.invalidResponse) {
            try AntigravityUsageResponse.decode(payload, fetchedAt: .now)
        }
    }

    @Test func invalidJSONThrowsInvalidResponse() {
        #expect(throws: AntigravityUsageError.invalidResponse) {
            try AntigravityUsageResponse.decode(Data("not json".utf8), fetchedAt: .now)
        }
    }

    @Test func quotaWindowClampsAndRejectsNonFinite() {
        #expect(AntigravityQuotaWindow.remainingPercent(fromRemainingFraction: -.infinity) == nil)
        #expect(AntigravityQuotaWindow.remainingPercent(fromRemainingFraction: .nan) == nil)
        #expect(AntigravityQuotaWindow(remainingPercent: 150, resetAt: nil).remainingPercent == 100)
        #expect(AntigravityQuotaWindow(remainingPercent: -5, resetAt: nil).remainingPercent == 0)
    }
}

struct AntigravityUsageServiceTests {
    @Test func decodesRunnerOutput() async throws {
        let fetchedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let service = AntigravityUsageService(
            runner: { AntigravityUsageResponseTests.fullPayload },
            now: { fetchedAt }
        )
        let snapshot = try await service.fetch()
        #expect(snapshot.fetchedAt == fetchedAt)
        #expect(snapshot.groups.count == 2)
    }

    @Test func propagatesRunnerErrors() async {
        let cliMissing = AntigravityUsageService(runner: { throw AntigravityUsageError.cliNotFound })
        await #expect(throws: AntigravityUsageError.cliNotFound) { try await cliMissing.fetch() }
        let signedOut = AntigravityUsageService(runner: { throw AntigravityUsageError.signedOut })
        await #expect(throws: AntigravityUsageError.signedOut) { try await signedOut.fetch() }
    }

    @Test func invalidRunnerDataThrowsInvalidResponse() async {
        let service = AntigravityUsageService(runner: { Data("garbage".utf8) })
        await #expect(throws: AntigravityUsageError.invalidResponse) { try await service.fetch() }
    }

    @Test func cachesSnapshotForFiveMinutesAndRespectsForceRefresh() async throws {
        let calls = LockIsolated(0)
        let currentDate = LockIsolated(Date(timeIntervalSince1970: 1_700_000_000))
        let service = AntigravityUsageService(
            runner: {
                calls.withValue { $0 += 1 }
                return AntigravityUsageResponseTests.fullPayload
            },
            now: { currentDate.value }
        )

        _ = try await service.fetch()
        #expect(calls.value == 1)

        // Within 5 minutes, returns cached result without re-running CLI.
        currentDate.withValue { $0.addTimeInterval(4 * 60) }
        _ = try await service.fetch()
        #expect(calls.value == 1)

        // Explicit forceRefresh bypasses cache.
        _ = try await service.fetch(forceRefresh: true)
        #expect(calls.value == 2)

        // After 5 minutes, cache expires and fetches again.
        currentDate.withValue { $0.addTimeInterval(5 * 60 + 1) }
        _ = try await service.fetch()
        #expect(calls.value == 3)
    }
}

@MainActor
struct AntigravityUsageReducerTests {
    private nonisolated static func snapshot(fetchedAt: Date = .init(timeIntervalSince1970: 1_700_000_000)) -> AntigravityUsageSnapshot {
        .init(
            description: nil,
            groups: [.init(id: "Gemini Models", name: "Gemini Models", description: nil, buckets: [
                .init(id: "gemini-5h", name: "Five Hour Limit Remaining", description: nil, window: "5h", quota: .init(remainingPercent: 94, resetAt: nil)),
                .init(id: "gemini-weekly", name: "Weekly Limit Remaining", description: nil, window: "weekly", quota: .init(remainingPercent: 98, resetAt: nil)),
            ])],
            session: .init(remainingPercent: 94, resetAt: nil),
            weekly: .init(remainingPercent: 98, resetAt: nil),
            fetchedAt: fetchedAt
        )
    }

    @Test func taskLoadsSnapshot() async {
        let store = TestStore(initialState: AntigravityUsageReducer.State()) {
            AntigravityUsageReducer()
        } withDependencies: {
            $0.antigravityUsageClient.fetch = { forceRefresh in
                #expect(!forceRefresh)
                return Self.snapshot()
            }
        }
        await store.send(.task) { $0.isRefreshing = true }
        await store.receive(\.usageResponse) {
            $0.isRefreshing = false
            $0.snapshot = Self.snapshot()
        }
    }

    @Test func refreshFailureKeepsSnapshotAndMarksItStale() async {
        let existing = Self.snapshot()
        let store = TestStore(initialState: AntigravityUsageReducer.State(snapshot: existing)) {
            AntigravityUsageReducer()
        } withDependencies: {
            $0.antigravityUsageClient.fetch = { forceRefresh in
                #expect(forceRefresh)
                throw AntigravityUsageError.signedOut
            }
        }
        await store.send(.refreshTapped) {
            $0.isRefreshing = true
            $0.failure = nil
        }
        await store.receive(\.usageResponse) {
            $0.isRefreshing = false
            $0.isStale = true
            $0.failure = .signedOut
        }
        #expect(store.state.snapshot == existing)
    }

    @Test func dismissFailureClearsFailure() async {
        let store = TestStore(initialState: AntigravityUsageReducer.State()) {
            AntigravityUsageReducer()
        } withDependencies: {
            $0.antigravityUsageClient.fetch = { _ in throw AntigravityUsageError.timeout }
        }
        await store.send(.task) { $0.isRefreshing = true }
        await store.receive(\.usageResponse) {
            $0.isRefreshing = false
            $0.failure = .timeout
        }
        await store.send(.dismissFailure) { $0.failure = nil }
    }

    @Test func cancelStopsRefreshing() async {
        let store = TestStore(initialState: AntigravityUsageReducer.State()) {
            AntigravityUsageReducer()
        } withDependencies: {
            $0.antigravityUsageClient.fetch = { _ in try await Task.sleep(for: .seconds(30)); return Self.snapshot() }
        }
        await store.send(.task) { $0.isRefreshing = true }
        await store.send(.cancel) { $0.isRefreshing = false }
    }
}