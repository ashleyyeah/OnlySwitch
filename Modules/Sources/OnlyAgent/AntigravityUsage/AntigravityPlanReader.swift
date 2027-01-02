import Foundation

/// Asks the agy CLI which plan the signed-in account has. `agy usage` does not report it, but the CLI's
/// Agent Client Protocol server does when signing in, without creating a conversation or using any quota.
///
/// Only call this while signed in: otherwise the CLI may open a browser.
enum AntigravityPlanReader {
    private static let timeout = Duration.seconds(10)
    private static let replyID = 2
    private static let requests = """
    {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{}}}
    {"jsonrpc":"2.0","id":\(replyID),"method":"authenticate","params":{"methodId":"oauth-personal"}}

    """

    /// Nil when the plan is unknown, for example because the CLI is too old to report it.
    static func read(executableURL: URL) async -> String? {
        let process = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        process.executableURL = executableURL
        process.arguments = ["acp"]
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        // A CLI without this server exits at once, and writing to it must not raise SIGPIPE.
        guard fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { return nil }

        do {
            try process.run()
        } catch {
            return nil
        }
        // Ending the process also ends the output, which releases the loop below.
        let expiry = Task.detached {
            try await Task.sleep(for: timeout)
            process.stop()
        }
        defer {
            expiry.cancel()
            process.stop()
        }
        do {
            // The input stays open: closing it cancels the sign-in request.
            try stdin.fileHandleForWriting.write(contentsOf: Data(requests.utf8))
            for try await line in stdout.fileHandleForReading.bytes.lines {
                if let plan = plan(fromReply: line) { return plan }
            }
        } catch {
            return nil
        }
        return nil
    }

    /// The outer nil means `line` is not the reply being waited for.
    static func plan(fromReply line: String) -> String?? {
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(line.utf8)), reply.id == replyID else {
            return nil
        }
        let name = reply.result?.meta?.antigravity?.tier?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .some(name?.isEmpty == false ? name : nil)
    }

    private struct Reply: Decodable {
        struct Result: Decodable {
            let meta: Meta?
            enum CodingKeys: String, CodingKey { case meta = "_meta" }
        }
        struct Meta: Decodable { let antigravity: Antigravity? }
        struct Antigravity: Decodable { let tier: Tier? }
        struct Tier: Decodable { let name: String? }
        let id: Int?
        let result: Result?

        enum CodingKeys: CodingKey { case id, result }
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decodeIfPresent(Int.self, forKey: .id)
            // An unexpected shape still ends the wait, without a plan.
            result = try? container.decodeIfPresent(Result.self, forKey: .result)
        }
    }
}

extension Process {
    /// Asks the process to end, then forces it if it is still running a second later.
    func stop() {
        guard isRunning else { return }
        terminate()
        Task.detached {
            try? await Task.sleep(for: .seconds(1))
            if self.isRunning { kill(self.processIdentifier, SIGKILL) }
        }
    }
}
