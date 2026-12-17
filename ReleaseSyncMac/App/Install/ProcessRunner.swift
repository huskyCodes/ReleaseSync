import Foundation

struct ProcessResult: Sendable {
    let status: Int32
    let output: String
    let error: String
    var combined: String { output + (error.isEmpty ? "" : "\n" + error) }
    /// What went wrong in the tool's own words, as the end of a sentence. (hdiutil also warns about its own future; that isn't the problem.)
    var problem: String {
        let lines = error.split(whereSeparator: \.isNewline).filter { !$0.contains("WARNING") }.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return lines.isEmpty ? "." : ": " + lines
    }
}

/// Runs one of macOS's own tools with an exact list of arguments (never through a shell), waits for it, and gives back what it printed.
/// When the task is cancelled, the tool is stopped and `CancellationError` is thrown.
protocol ProcessRunning: Sendable {
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async throws -> ProcessResult
    /// The same, with something for the tool to read (an answer to a question it asks).
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval, input: String) async throws -> ProcessResult
}

extension ProcessRunning {
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval, input: String) async throws -> ProcessResult { try await run(executable, arguments, timeout: timeout) }
}

private final class Buffers: @unchecked Sendable {
    /// Far more than any of these tools print; a hostile archive's list of names must not fill the memory.
    static let limit = 64 << 20
    private let lock = NSLock()
    private var out = Data(), err = Data()
    private(set) var overflowed = false
    func append(out d: Data) { lock.lock(); if out.count + d.count <= Self.limit { out.append(d) } else { overflowed = true }; lock.unlock() }
    func append(err d: Data) { lock.lock(); if err.count + d.count <= Self.limit { err.append(d) } else { overflowed = true }; lock.unlock() }
    func result(status: Int32) -> ProcessResult {
        lock.lock(); defer { lock.unlock() }
        return ProcessResult(status: overflowed ? -1 : status, output: String(decoding: out, as: UTF8.self), error: String(decoding: err, as: UTF8.self))
    }
}

/// A tool that can be stopped from another thread, also just before it has started.
private final class Running: @unchecked Sendable {
    let process = Process()
    private let lock = NSLock()
    private var stopped = false

    func start() throws {
        lock.lock(); defer { lock.unlock() }
        if stopped { throw CancellationError() }
        try process.run()
    }

    /// Asks it to stop; one that doesn't listen is ended a few seconds later.
    func stop() {
        lock.lock(); defer { lock.unlock() }
        stopped = true
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [self] in if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
    }
}

struct ProcessRunner: ProcessRunning {
    struct Failed: Error, LocalizedError { let tool: String; let reason: String; var errorDescription: String? { "\(tool) \(reason)" } }

    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 600) async throws -> ProcessResult { try await launch(executable, arguments, timeout: timeout, input: nil) }
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval, input: String) async throws -> ProcessResult { try await launch(executable, arguments, timeout: timeout, input: input) }

    private func launch(_ executable: String, _ arguments: [String], timeout: TimeInterval, input: String?) async throws -> ProcessResult {
        let running = Running()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ProcessResult, Error>) in
                let process = running.process
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8", "PAGER": "/bin/cat"]
                let out = Pipe(), err = Pipe()
                process.standardOutput = out; process.standardError = err
                process.standardInput = FileHandle.nullDevice
                if let input {
                    let pipe = Pipe()      // short answers only: they fit in the pipe, so nothing waits for the tool to read them
                    try? pipe.fileHandleForWriting.write(contentsOf: Data(input.utf8)); try? pipe.fileHandleForWriting.close()
                    process.standardInput = pipe
                }
                let buffers = Buffers()
                out.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; if d.isEmpty { h.readabilityHandler = nil } else { buffers.append(out: d) } }
                err.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; if d.isEmpty { h.readabilityHandler = nil } else { buffers.append(err: d) } }
                let timer = DispatchWorkItem { running.stop() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                process.terminationHandler = { p in
                    timer.cancel()
                    out.fileHandleForReading.readabilityHandler = nil; err.fileHandleForReading.readabilityHandler = nil
                    buffers.append(out: out.fileHandleForReading.readDataToEndOfFile()); buffers.append(err: err.fileHandleForReading.readDataToEndOfFile())
                    cont.resume(returning: buffers.result(status: p.terminationStatus))
                }
                do { try running.start() } catch {
                    timer.cancel()
                    out.fileHandleForReading.readabilityHandler = nil; err.fileHandleForReading.readabilityHandler = nil
                    cont.resume(throwing: error is CancellationError ? error : Failed(tool: (executable as NSString).lastPathComponent, reason: "couldn't start: \(error.localizedDescription)"))
                }
            }
        } onCancel: { running.stop() }
        try Task.checkCancellation()
        return result
    }
}
