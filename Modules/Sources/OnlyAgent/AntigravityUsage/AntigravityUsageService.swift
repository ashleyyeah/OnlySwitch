import Foundation

actor AntigravityUsageService {
    static let shared = AntigravityUsageService(planReader: { await readPlan() }, store: .userDefaults(.standard))

    private static let timeoutNanoseconds: UInt64 = 15_000_000_000
    static let defaultCacheTTL: TimeInterval = 5 * 60
    static let defaultFailureBackoff: TimeInterval = 5 * 60
    private static let planCheckInterval: TimeInterval = 60 * 60
    private static let authKeywords = ["login", "not signed in", "unauthenticated", "auth", "credential"]

    private let runner: @Sendable () async throws -> Data
    private let planReader: @Sendable () async -> String?
    private let now: @Sendable () -> Date
    private let cacheTTL: TimeInterval
    private let failureBackoff: TimeInterval
    private let store: AntigravityUsageStore
    private var cachedSnapshot: AntigravityUsageSnapshot?
    private var didLoadStore = false
    private var lastFailureAt: Date?
    private var planCheckedAt: Date?
    private var inFlight: Task<AntigravityUsageSnapshot, any Error>?

    init(
        runner: (@Sendable () async throws -> Data)? = nil,
        planReader: @escaping @Sendable () async -> String? = { nil },
        now: (@Sendable () -> Date)? = nil,
        cacheTTL: TimeInterval = defaultCacheTTL,
        failureBackoff: TimeInterval = defaultFailureBackoff,
        store: AntigravityUsageStore = .none
    ) {
        self.runner = runner ?? { try await Self.runCLI() }
        self.planReader = planReader
        self.now = now ?? { Date() }
        self.cacheTTL = cacheTTL
        self.failureBackoff = failureBackoff
        self.store = store
    }

    func fetch(forceRefresh: Bool = false) async throws -> AntigravityUsageSnapshot {
        if !forceRefresh, let fresh = freshSnapshot() { return fresh }
        return try await sharedRun().value
    }

    /// The last known snapshot, however old. Never runs the CLI.
    func cached() -> AntigravityUsageSnapshot? {
        if !didLoadStore {
            didLoadStore = true
            cachedSnapshot = store.load()
        }
        return cachedSnapshot
    }

    /// Refreshes an out-of-date cache. Unlike `fetch`, it waits out the backoff after a failure.
    func prefetch() async {
        guard freshSnapshot() == nil else { return }
        if inFlight == nil, let lastFailureAt, isRecent(lastFailureAt, within: failureBackoff) { return }
        // The run records its own outcome; a background refresh has nobody to report an error to.
        _ = try? await sharedRun().value
    }

    private func freshSnapshot() -> AntigravityUsageSnapshot? {
        guard let snapshot = cached(), isRecent(snapshot.fetchedAt, within: cacheTTL) else { return nil }
        return snapshot
    }

    /// A date in the future means the clock was moved back, so its age is unknown.
    private func isRecent(_ date: Date, within interval: TimeInterval) -> Bool {
        let age = now().timeIntervalSince(date)
        return age >= 0 && age < interval
    }

    /// Joins the run in progress or starts one. It is unstructured, so a cancelled caller does not end it.
    /// Must stay synchronous: the run is registered before any caller can suspend.
    private func sharedRun() -> Task<AntigravityUsageSnapshot, any Error> {
        if let inFlight { return inFlight }
        let task = Task { try await self.performRun() }
        inFlight = task
        return task
    }

    private func performRun() async throws -> AntigravityUsageSnapshot {
        // Cleared here, not by a caller: every caller may be gone when the run ends.
        defer { inFlight = nil }
        do {
            let data = try await runner()
            var snapshot = try AntigravityUsageResponse.decode(data, fetchedAt: now())
            snapshot.plan = cached()?.plan
            replaceSnapshot(with: snapshot)
            lastFailureAt = nil
            // Only after a successful run, which proves the account is signed in.
            if planCheckedAt.map({ isRecent($0, within: Self.planCheckInterval) }) != true {
                let plan = await planReader()
                planCheckedAt = now()
                if let plan {
                    snapshot.plan = plan
                    replaceSnapshot(with: snapshot)
                }
            }
            return snapshot
        } catch {
            lastFailureAt = now()
            switch error as? AntigravityUsageError {
            case .signedOut, .cliNotFound:
                replaceSnapshot(with: nil)
                planCheckedAt = nil
            default: break
            }
            throw error
        }
    }

    private func replaceSnapshot(with snapshot: AntigravityUsageSnapshot?) {
        didLoadStore = true
        cachedSnapshot = snapshot
        store.save(snapshot)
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

    private static func readPlan() async -> String? {
        guard let executableURL = locateCLI() else { return nil }
        return await AntigravityPlanReader.read(executableURL: executableURL)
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
            // Callers share this run, so a CLI that ignores the request must not hold it open.
            process.stop()
        }

        // Give the readability handlers a moment to deliver trailing chunks.
        try? await Task.sleep(nanoseconds: 50_000_000)
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil
        return collector.result(status: status)
    }
}