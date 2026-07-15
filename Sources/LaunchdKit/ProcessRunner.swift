import Foundation
import os

/// Runs external commands with Foundation's Process. stdout and stderr are
/// drained concurrently while waiting for exit: a full `launchctl print
/// system` is ~100KB, well past the 64KB pipe buffer, so sequential
/// draining can deadlock against a blocked writer.
///
/// run() is cancellation-safe: cancelling the awaiting task SIGTERMs the
/// child, both pipes are still drained to EOF, the child is reaped, and
/// run() throws CancellationError. It never reports truncated output as a
/// success. Draining happens in the pipes' readability handlers, never in
/// cancellation-aware iteration on the awaiting task.
public struct ProcessRunner: CommandRunning {

    public init() {}

    /// A non-zero exit is not an error at this layer; the result is
    /// returned faithfully. A failure to launch throws that error, and
    /// cancellation of the awaiting task throws CancellationError.
    public func run(_ executable: String, arguments: [String]) async throws -> CommandResult {
        try Task.checkCancellation()

        // uncheckedState because RunState holds the non-Sendable Process;
        // every access goes through this lock.
        let state = OSAllocatedUnfairLock(uncheckedState: RunState())

        let result: CommandResult = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CommandResult, any Error>) in
                Self.launch(executable, arguments: arguments, state: state, continuation: continuation)
            }
        } onCancel: {
            state.withLockUnchecked { s in
                s.cancelRequested = true
                // .notStarted: launch() will refuse to spawn. The window
                // between spawn and phase publication is covered by the
                // cancelRequested re-check at the end of launch().
                if case .running(let process) = s.phase, !s.terminationSignalSent {
                    s.terminationSignalSent = true
                    kill(process.processIdentifier, SIGTERM)
                }
            }
        }

        // The child has exited and both pipes hit EOF by this point. A
        // cancelled call must never pass its (possibly signal-truncated)
        // output off as a success.
        try Task.checkCancellation()
        return result
    }

    /// Shared state guarded by the lock in run(). The continuation resolves
    /// only when both pipes reached EOF and the termination handler has
    /// reported an exit status, so a resolved result is always complete.
    private struct RunState {
        enum Phase {
            case notStarted
            case running(Process)
            case finished
        }
        var phase: Phase = .notStarted
        var cancelRequested = false
        var terminationSignalSent = false
        var stdoutData = Data()
        var stderrData = Data()
        var stdoutEOF = false
        var stderrEOF = false
        var exitCode: Int32?
        var continuation: CheckedContinuation<CommandResult, any Error>?
    }

    private typealias Completion = (continuation: CheckedContinuation<CommandResult, any Error>, result: CommandResult)

    private enum StreamID {
        case stdout
        case stderr
    }

    private static func launch(
        _ executable: String,
        arguments: [String],
        state: OSAllocatedUnfairLock<RunState>,
        continuation: CheckedContinuation<CommandResult, any Error>
    ) {
        let cancelledBeforeLaunch = state.withLockUnchecked { s -> Bool in
            if s.cancelRequested {
                s.phase = .finished
                return true
            }
            s.continuation = continuation
            return false
        }
        if cancelledBeforeLaunch {
            continuation.resume(throwing: CancellationError())
            return
        }

        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        drain(stdoutPipe.fileHandleForReading, into: .stdout, state: state)
        drain(stderrPipe.fileHandleForReading, into: .stderr, state: state)

        // Installed before run() so a fast exit cannot race it.
        process.terminationHandler = { proc in
            let done = state.withLockUnchecked { s -> Completion? in
                s.exitCode = proc.terminationStatus
                return finishIfComplete(&s)
            }
            if let done { done.continuation.resume(returning: done.result) }
        }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
            let cont = state.withLockUnchecked { s -> CheckedContinuation<CommandResult, any Error>? in
                s.phase = .finished
                defer { s.continuation = nil }
                return s.continuation
            }
            cont?.resume(throwing: error)
            return
        }

        // Publish the running child (also keeps the Process alive until it
        // finishes); if cancellation raced the spawn, signal it ourselves.
        state.withLockUnchecked { s in
            s.phase = .running(process)
            if s.cancelRequested, !s.terminationSignalSent {
                s.terminationSignalSent = true
                kill(process.processIdentifier, SIGTERM)
            }
        }
    }

    /// Read a pipe to EOF via the readability handler. FileHandle.bytes does
    /// not reliably drain a pipe mid-stream (stalling writers past the 64KB
    /// buffer), and handler-side accumulation keeps draining even when the
    /// awaiting task is cancelled, so a killed child can always flush and
    /// exit instead of blocking in write(2).
    private static func drain(_ handle: FileHandle, into stream: StreamID, state: OSAllocatedUnfairLock<RunState>) {
        handle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                let done = state.withLockUnchecked { s -> Completion? in
                    switch stream {
                    case .stdout: s.stdoutEOF = true
                    case .stderr: s.stderrEOF = true
                    }
                    return finishIfComplete(&s)
                }
                if let done { done.continuation.resume(returning: done.result) }
            } else {
                state.withLockUnchecked { s in
                    switch stream {
                    case .stdout: s.stdoutData.append(chunk)
                    case .stderr: s.stderrData.append(chunk)
                    }
                }
            }
        }
    }

    /// Caller must hold the lock. Hands out the continuation exactly once,
    /// after both EOFs and the exit status have arrived.
    private static func finishIfComplete(_ s: inout RunState) -> Completion? {
        guard s.stdoutEOF, s.stderrEOF, let exitCode = s.exitCode,
              let continuation = s.continuation else { return nil }
        s.continuation = nil
        s.phase = .finished
        let result = CommandResult(
            standardOutput: String(decoding: s.stdoutData, as: UTF8.self),
            standardError: String(decoding: s.stderrData, as: UTF8.self),
            exitCode: exitCode)
        return (continuation, result)
    }
}
