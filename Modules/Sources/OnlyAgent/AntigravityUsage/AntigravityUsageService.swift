import Foundation

actor AntigravityUsageService {
    static let shared = AntigravityUsageService()

    private static let timeoutNanoseconds: UInt64 = 15_000_000_000
    static let defaultCacheTTL: TimeInterval = 5 * 60
    private static let authKeywords = ["login", "not signed in", "unauthenticated", "auth", "credential"]

    private let runner: @Sendable () async throws -> Data
    private let now: @Sendable () -> Date
    private let cacheTTL: TimeInterval
    private var cachedSnapshot: AntigravityUsageSnapshot?

    init(
        runner: (@Sendable () async throws -> Data)? = nil,
        now: (@Sendable () -> Date)? = nil,
        cacheTTL: TimeInterval = defaultCacheTTL
    ) {
        self.runner = runner ?? { try await Self.runCLI() }
        self.now = now ?? { Date() }
        self.cacheTTL = cacheTTL
    }

    func fetch(forceRefresh: Bool = false) async throws -> AntigravityUsageSnapshot {
        let currentTime = now()
        if !forceRefresh,
           let cached = cachedSnapshot,
           currentTime.timeIntervalSince(cached.fetchedAt) < cacheTTL {
            return cached
        }
        let data = try await runner()
        let snapshot = try AntigravityUsageResponse.decode(data, fetchedAt: now())
        cachedSnapshot = snapshot
        return snapshot
    }

    // MARK: Locating the CLI

    private static func locateCLI(fileManager: FileManager = .default) -> URL? {
        if let override = ProcessInfo.processInfo.environment["ANTIGRAVITY_CLI_PATH"], !override.isEmpty {
            let url = URL(fileURLWithPath: override)
            if fileManager.isExecutableFile(atPath: url.path) { return url }
        }
        let pathEntries = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
        let home = NSHomeDirectory()
        let candidates = pathEntries.map { URL(fileURLWithPath: String($0)).appending(path: "agy") } + [
            URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
            URL(fileURLWithPath: "/usr/local/bin/agy"),
            URL(fileURLWithPath: home + "/.local/bin/agy"),
            URL(fileURLWithPath: home + "/.antigravity/bin/agy"),
        ]
        return candidates.first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    // MARK: Running the CLI

    private struct ProcessResult: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    /// Collects pipe output across thread boundaries; the readability handlers run off the main actor.
    private final class OutputCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var stdout = Data()
        private var stderr = Data()
        func appendStdout(_ data: Data) { lock.lock(); stdout.append(data); lock.unlock() }
        func appendStderr(_ data: Data) { lock.lock(); stderr.append(data); lock.unlock() }
        func result(status: Int32) -> ProcessResult {
            lock.lock(); defer { lock.unlock() }
            return ProcessResult(status: status, stdout: stdout, stderr: stderr)
        }
    }

    private static func runCLI() async throws -> Data {
        guard let executableURL = locateCLI() else { throw AntigravityUsageError.cliNotFound }
        let result: ProcessResult = try await withThrowingTaskGroup(of: ProcessResult.self) { group in
            group.addTask { try await Self.runProcess(at: executableURL) }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
                throw AntigravityUsageError.timeout
            }
            guard let first = try await group.next() else { throw AntigravityUsageError.processFailed }
            group.cancelAll()
            return first
        }
        guard result.status == 0 else {
            let combined = String(decoding: result.stdout + result.stderr, as: UTF8.self).lowercased()
            if authKeywords.contains(where: { combined.contains($0) }) { throw AntigravityUsageError.signedOut }
            throw AntigravityUsageError.processFailed
        }
        return result.stdout
    }

    private static func runProcess(at executableURL: URL) async throws -> ProcessResult {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = executableURL
        process.arguments = ["usage", "--json"]
        process.standardOutput = stdout
        process.standardError = stderr

        let collector = OutputCollector()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            collector.appendStdout(data)
        }
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            collector.appendStderr(data)
        }

        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, any Error>) in
                process.terminationHandler = { terminated in
                    stdout.fileHandleForReading.readabilityHandler = nil
                    stderr.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(returning: terminated.terminationStatus)
                }
                do { try process.run() } catch {
                    continuation.resume(throwing: AntigravityUsageError.processFailed)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }

        // Give the readability handlers a moment to deliver trailing chunks.
        try? await Task.sleep(nanoseconds: 50_000_000)
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil
        return collector.result(status: status)
    }
}