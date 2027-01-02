import Foundation

public struct AntigravityQuotaWindow: Codable, Equatable, Sendable {
    public let remainingPercent: Int
    public let resetAt: Date?
    public init(remainingPercent: Int, resetAt: Date?) {
        self.remainingPercent = min(max(remainingPercent, 0), 100); self.resetAt = resetAt
    }
    /// Goes through the memberwise initializer so a stored value is clamped like a fetched one.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            remainingPercent: try container.decode(Int.self, forKey: .remainingPercent),
            resetAt: try container.decodeIfPresent(Date.self, forKey: .resetAt)
        )
    }
    public static func remainingPercent(fromRemainingFraction value: Double) -> Int? {
        guard value.isFinite else { return nil }
        return Int((min(max(value, 0), 1) * 100).rounded())
    }
}

public struct AntigravityUsageBucket: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let description: String?
    public let window: String
    public let quota: AntigravityQuotaWindow
    public init(id: String, name: String, description: String?, window: String, quota: AntigravityQuotaWindow) {
        self.id = id; self.name = name; self.description = description; self.window = window; self.quota = quota
    }
}

public struct AntigravityUsageGroup: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let description: String?
    public let buckets: [AntigravityUsageBucket]
    public init(id: String, name: String, description: String?, buckets: [AntigravityUsageBucket]) {
        self.id = id; self.name = name; self.description = description; self.buckets = buckets
    }
}

public struct AntigravityUsageSnapshot: Codable, Equatable, Sendable {
    public let description: String?
    public let groups: [AntigravityUsageGroup]
    public let session: AntigravityQuotaWindow?
    public let weekly: AntigravityQuotaWindow?
    public let fetchedAt: Date
    /// The account's plan, such as "Google AI Pro".
    public internal(set) var plan: String?
    public init(description: String?, groups: [AntigravityUsageGroup], session: AntigravityQuotaWindow?, weekly: AntigravityQuotaWindow?, fetchedAt: Date, plan: String? = nil) {
        self.description = description; self.groups = groups; self.session = session; self.weekly = weekly; self.fetchedAt = fetchedAt; self.plan = plan
    }
}

public enum AntigravityUsageError: Error, Equatable, Sendable {
    case cliNotFound, signedOut, invalidResponse, processFailed, timeout, unsupported
}