import CoreFoundation
import Foundation

public enum AntigravityUsageResponse {
    public static func decode(_ data: Data, fetchedAt: Date) throws -> AntigravityUsageSnapshot {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = root["status"] as? String, status.uppercased() == "SUCCESS",
              let command = root["command"] as? [String: Any],
              let commandData = command["data"] as? [String: Any],
              let rawGroups = commandData["groups"] as? [[String: Any]] else { throw AntigravityUsageError.invalidResponse }
        var groups: [AntigravityUsageGroup] = []
        for rawGroup in rawGroups {
            let name = rawGroup["name"] as? String ?? ""
            let buckets = (rawGroup["buckets"] as? [[String: Any]] ?? []).compactMap { bucket -> AntigravityUsageBucket? in
                guard let id = bucket["id"] as? String else { return nil }
                guard let fraction = number(bucket["remaining_fraction"]),
                      let percent = AntigravityQuotaWindow.remainingPercent(fromRemainingFraction: fraction) else { return nil }
                return .init(
                    id: id,
                    name: bucket["name"] as? String ?? id,
                    description: bucket["description"] as? String,
                    window: bucket["window"] as? String ?? "",
                    quota: .init(remainingPercent: percent, resetAt: date(bucket["reset_time"] as? String))
                )
            }
            groups.append(.init(id: name, name: name, description: rawGroup["description"] as? String, buckets: buckets))
        }
        guard !groups.isEmpty else { throw AntigravityUsageError.invalidResponse }
        let primary = groups.first(where: { $0.name.range(of: "gemini", options: .caseInsensitive) != nil }) ?? groups[0]
        return .init(
            description: commandData["description"] as? String,
            groups: groups,
            session: primary.buckets.first(where: { $0.window == "5h" })?.quota,
            weekly: primary.buckets.first(where: { $0.window == "weekly" })?.quota,
            fetchedAt: fetchedAt
        )
    }

    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }
}