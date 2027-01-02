import ConcurrencyExtras
import Foundation
import Testing
@testable import OnlyAgent

private let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

struct AntigravityPlanReaderTests {
    private func plan(_ line: String) -> String?? { AntigravityPlanReader.plan(fromReply: line) }

    @Test func readsTheTierNameFromTheSignInReply() {
        let line = #"{"jsonrpc":"2.0","result":{"_meta":{"antigravity":{"tier":{"name":"Google AI Pro","id":"g1-pro-tier"}}}},"id":2}"#
        #expect(plan(line) == .some("Google AI Pro"))
    }

    @Test(arguments: [
        #"{"jsonrpc":"2.0","result":{"agentCapabilities":{"_meta":{"antigravity":{"tier":true}}}},"id":1}"#,
        #"{"jsonrpc":"2.0","method":"session/update","params":{}}"#,
        "not json", "",
    ])
    func keepsWaitingOnOtherLines(line: String) {
        #expect(plan(line) == nil)
    }

    @Test(arguments: [
        #"{"jsonrpc":"2.0","error":{"code":-32800,"message":"Sign-in was cancelled."},"id":2}"#,
        #"{"jsonrpc":"2.0","result":{},"id":2}"#,
        #"{"jsonrpc":"2.0","result":{"_meta":{"antigravity":{"tier":{"name":" "}}}},"id":2}"#,
    ])
    func aReplyWithoutATierEndsTheWaitWithNoPlan(line: String) {
        #expect(plan(line) == .some(nil))
    }
}

struct AntigravityPlanServiceTests {
    private let payload = AntigravityUsageResponseTests.fullPayload
    private let now = LockIsolated(baseDate)
    private let planCalls = LockIsolated(0)

    private func service(
        usage: @escaping @Sendable () throws -> Data, plan: @escaping @Sendable () -> String?
    ) -> AntigravityUsageService {
        AntigravityUsageService(
            runner: { try usage() },
            planReader: { [planCalls] in planCalls.withValue { $0 += 1 }; return plan() },
            now: { [now] in now.value }
        )
    }

    @Test func addsThePlanAndChecksItAgainOnlyAfterAnHour() async throws {
        let service = service(usage: { [payload] in payload }, plan: { "Google AI Pro" })
        #expect(try await service.fetch(forceRefresh: true).plan == "Google AI Pro")
        now.setValue(baseDate.addingTimeInterval(3_599))
        #expect(try await service.fetch(forceRefresh: true).plan == "Google AI Pro")
        #expect(planCalls.value == 1)
        now.setValue(baseDate.addingTimeInterval(3_600))
        _ = try await service.fetch(forceRefresh: true)
        #expect(planCalls.value == 2)
    }

    @Test func aMissingPlanKeepsTheUsageAndTheLastKnownPlan() async throws {
        let plan = LockIsolated<String?>("Google AI Pro")
        let service = service(usage: { [payload] in payload }, plan: { plan.value })
        _ = try await service.fetch()
        plan.setValue(nil)
        now.setValue(baseDate.addingTimeInterval(7_200))
        let snapshot = try await service.fetch()
        #expect(snapshot.plan == "Google AI Pro")
        #expect(snapshot.fetchedAt == now.value)
        #expect(planCalls.value == 2)
    }

    /// Asking for the plan while signed out could open a browser.
    @Test func aFailedUsageRunNeverAsksForThePlan() async {
        let service = service(usage: { throw AntigravityUsageError.signedOut }, plan: { "Google AI Pro" })
        await #expect(throws: AntigravityUsageError.signedOut) { try await service.fetch() }
        #expect(planCalls.value == 0)
    }

    @Test func signingOutForgetsThePlanAndChecksAgain() async throws {
        let signedOut = LockIsolated(false)
        let service = service(usage: { [payload] in
            if signedOut.value { throw AntigravityUsageError.signedOut }
            return payload
        }, plan: { "Google AI Pro" })
        _ = try await service.fetch()
        signedOut.setValue(true)
        _ = try? await service.fetch(forceRefresh: true)
        #expect(await service.cached() == nil)
        signedOut.setValue(false)
        _ = try await service.fetch()
        #expect(planCalls.value == 2)
    }

    @Test func snapshotsSavedBeforePlansExistedStillLoad() throws {
        let old = Data(#"{"groups":[],"fetchedAt":800000000}"#.utf8)
        #expect(try JSONDecoder().decode(AntigravityUsageSnapshot.self, from: old).plan == nil)
    }
}
