import Foundation

/// Runs another app's command-line tool and returns what it prints.
enum CommandLineTool {
    struct Failure: LocalizedError {
        let message: String
        /// What it printed, of which the message is only the beginning.
        var output: String?
        var errorDescription: String? { message }
    }

    /// The first of these that's there. The user can install, move or remove one at any time.
    static func find(_ paths: [String]) -> String? { paths.first { FileManager.default.isExecutableFile(atPath: $0) } }

    /// Written by one thread, read after it's done.
    private final class Output: @unchecked Sendable { var data = Data() }

    private static let queue = DispatchQueue(label: "cli", qos: .utility, attributes: .concurrent)
    /// Each running tool blocks a thread and needs others for its pipe and timeout, so only so many run at once.
    private static let runs: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 16
        q.qualityOfService = .utility
        return q
    }()

    /// Throws when the tool can't start, exits with an error or takes longer than `timeout` (it's then stopped).
    /// `isUrgent` is for what the user asked for: it doesn't wait for other tools.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 20, isUrgent: Bool = false) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let work: @Sendable () -> Void = { continuation.resume(with: Result { try runBlocking(path, arguments, timeout) }) }
            if isUrgent { queue.async(execute: work) } else { runs.addOperation(work) }
        }
    }

    private static func runBlocking(_ path: String, _ arguments: [String], _ timeout: TimeInterval) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        let out = Pipe(), err = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        try p.run()
        // One that doesn't stop when asked is killed: until then it holds a thread.
        let stop = DispatchWorkItem {
            p.terminate()
            queue.asyncAfter(deadline: .now() + 2) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        }
        queue.asyncAfter(deadline: .now() + timeout, execute: stop)
        // Read both pipes at once: a full one would block the tool.
        let printed = Output()
        let group = DispatchGroup()
        queue.async(group: group) { printed.data = err.fileHandleForReading.readDataToEndOfFile() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        stop.cancel()
        if p.terminationReason == .uncaughtSignal { throw Failure(message: "no answer") }
        let errors = printed.data
        guard p.terminationStatus == 0 else {
            let output = String(decoding: errors, as: UTF8.self), text = AgentText.clean(output, max: 160)
            throw Failure(message: text.isEmpty ? "failed (exit code \(p.terminationStatus))" : text, output: output)
        }
        return data
    }
}
