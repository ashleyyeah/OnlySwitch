import Dependencies
import DependenciesMacros

@DependencyClient
public struct AntigravityUsageClient: Sendable {
    public var fetch: @Sendable (_ forceRefresh: Bool) async throws -> AntigravityUsageSnapshot
}

extension AntigravityUsageClient: DependencyKey {
    public static let liveValue = Self(fetch: { try await AntigravityUsageService.shared.fetch(forceRefresh: $0) })
    public static let testValue = Self(fetch: { _ in throw AntigravityUsageError.unsupported })
}

public extension DependencyValues {
    var antigravityUsageClient: AntigravityUsageClient {
        get { self[AntigravityUsageClient.self] }
        set { self[AntigravityUsageClient.self] = newValue }
    }
}