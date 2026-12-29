import Dependencies
import DependenciesMacros

@DependencyClient
public struct AntigravityUsageClient: Sendable {
    public var fetch: @Sendable () async throws -> AntigravityUsageSnapshot
}

extension AntigravityUsageClient: DependencyKey {
    public static let liveValue = Self(fetch: { try await AntigravityUsageService.shared.fetch() })
    public static let testValue = Self(fetch: { throw AntigravityUsageError.unsupported })
}

public extension DependencyValues {
    var antigravityUsageClient: AntigravityUsageClient {
        get { self[AntigravityUsageClient.self] }
        set { self[AntigravityUsageClient.self] = newValue }
    }
}