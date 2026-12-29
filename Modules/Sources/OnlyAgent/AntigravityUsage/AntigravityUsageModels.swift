import Foundation

public struct AntigravityQuotaWindow: Equatable, Sendable {
    public let remainingPercent: Int
    public let resetAt: Date?
    public init(remainingPercent: Int, resetAt: Date?) {
        self.remainingPercent = min(max(remainingPercent, 0), 100); self.resetAt = resetAt
    }
    public static func remainingPercent(fromRemainingFraction value: Double) -> Int? {
        guard value.isFinite else { return nil }
        return Int((min(max(value, 0), 1) * 100).rounded())
    }
}

public struct AntigravityUsageBucket: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let description: String?
    public let window: String
    public let quota: AntigravityQuotaWindow
    public init(id: String, name: String, description: String?, window: String, quota: AntigravityQuotaWindow) {
        self.id = id; self.name = name; self.description = description; self.window = window; self.quota = quota
    }
}

public struct AntigravityUsageGroup: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let description: String?
    public let buckets: [AntigravityUsageBucket]
    public init(id: String, name: String, description: String?, buckets: [AntigravityUsageBucket]) {
        self.id = id; self.name = name; self.description = description; self.buckets = buckets
    }
}

public struct AntigravityUsageSnapshot: Equatable, Sendable {
    public let description: String?
    public let groups: [AntigravityUsageGroup]
    public let session: AntigravityQuotaWindow?
    public let weekly: AntigravityQuotaWindow?
    public let fetchedAt: Date
    public init(description: String?, groups: [AntigravityUsageGroup], session: AntigravityQuotaWindow?, weekly: AntigravityQuotaWindow?, fetchedAt: Date) {
        self.description = description; self.groups = groups; self.session = session; self.weekly = weekly; self.fetchedAt = fetchedAt
    }
}

public enum AntigravityUsageError: Error, Equatable, Sendable {
    case cliNotFound, signedOut, invalidResponse, processFailed, timeout, unsupported
}