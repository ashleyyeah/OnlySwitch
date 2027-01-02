import Dependencies
import DependenciesMacros

@DependencyClient
public struct AntigravityUsageClient: Sendable {
    public var fetch: @Sendable (_ forceRefresh: Bool) async throws -> AntigravityUsageSnapshot
    /// The last known snapshot, however old. Never runs the CLI.
    public var cached: @Sendable () async -> AntigravityUsageSnapshot? = { nil }
    /// Refreshes the cache in the background when it is out of date.
    public var prefetch: @Sendable () async -> Void = {}
}

extension AntigravityUsageClient: DependencyKey {
    public static let liveValue = Self(
        fetch: { try await AntigravityUsageService.shared.fetch(forceRefresh: $0) },
        cached: { await AntigravityUsageService.shared.cached() },
        prefetch: { await AntigravityUsageService.shared.prefetch() }
    )
    public static let testValue = Self(
        fetch: { _ in throw AntigravityUsageError.unsupported },
        cached: { nil },
        prefetch: {}
    )
}

public extension DependencyValues {
    var antigravityUsageClient: AntigravityUsageClient {
        get { self[AntigravityUsageClient.self] }
        set { self[AntigravityUsageClient.self] = newValue }
    }
}