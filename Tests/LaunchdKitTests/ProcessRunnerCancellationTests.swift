import Foundation
import Testing
import os
@testable import LaunchdKit

/// Cancellation-safety regression tests for ProcessRunner.run(). A cancelled
/// run must terminate and reap the child, drain the pipes, and throw
/// CancellationError; it must never surface truncated output as a success.
@Suite struct ProcessRunnerCancellation {

    /// True once pgrep no longer matches the marker, polling to a deadline.
    private func markerGone(_ marker: String, within seconds: Double) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if try await !markerPresent(marker) { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private func markerPresent(_ marker: String) async throws -> Bool {
        // pgrep never matches itself, so the marker argument is invisible.
        let result = try await ProcessRunner().run("/usr/bin/pgrep", arguments: ["-f", marker])
        return result.exitCode == 0
    }

    @Test func cancelMidRunThrowsQuicklyAndReapsChild() async throws {
        let marker = "launchman-cancel-midrun-\(UUID().uuidString)"
        // The child sleeps briefly, then would write ~578KB. Cancelled during
        // the sleep, the entire output (well past the 64KB pipe buffer) is
        // still unwritten; the old runner left this child blocked in write(2)
        // forever and never resolved run().
        let box = OSAllocatedUnfairLock<Result<CommandResult, any Error>?>(initialState: nil)
        let task = Task {
            let outcome: Result<CommandResult, any Error>
            do {
                outcome = .success(try await ProcessRunner().run(
                    "/bin/sh", arguments: ["-c", "sleep 0.3; seq 1 100000", marker]))
            } catch {
                outcome = .failure(error)
            }
            box.withLock { $0 = outcome }
        }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()

        // Poll instead of awaiting task.value so a hung run() fails the test
        // after 2s instead of wedging the whole test run.
        var outcome: Result<CommandResult, any Error>?
        let deadline = ContinuousClock.now + .seconds(2)
        while outcome == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            outcome = box.withLock { $0 }
        }
        let resolved = try #require(outcome, "run() did not resolve within 2s of cancellation")
        switch resolved {
        case .success(let result):
            Issue.record("cancelled run() returned exitCode \(result.exitCode) instead of throwing")
        case .failure(let error):
            #expect(error is CancellationError)
        }
        let gone = try await markerGone(marker, within: 2.0)
        #expect(gone, "child process still alive after cancellation")
    }

    @Test func cancelBeforeLaunchSpawnsNothing() async throws {
        let marker = "launchman-cancel-prelaunch-\(UUID().uuidString)"
        let task = Task { () throws -> CommandResult in
            // Enter run() only once cancellation has already been observed.
            while !Task.isCancelled { await Task.yield() }
            return try await ProcessRunner().run(
                "/bin/sh", arguments: ["-c", "sleep 3", marker])
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        // The child would linger for 3s if it had been spawned.
        for _ in 0..<5 {
            let present = try await markerPresent(marker)
            #expect(!present, "a process was spawned despite pre-launch cancellation")
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test func cancelledRunNeverYieldsTruncatedSuccess() async throws {
        let expected = (1...2000).map(String.init).joined(separator: "\n") + "\n"
        for iteration in 0..<25 {
            let task = Task {
                try await ProcessRunner().run("/bin/sh", arguments: ["-c", "seq 1 2000"])
            }
            // Sweep the cancellation point from before launch to after exit.
            try await Task.sleep(for: .milliseconds(iteration))
            task.cancel()
            switch await task.result {
            case .success(let result):
                #expect(result.exitCode == 0)
                #expect(
                    result.standardOutput == expected,
                    "iteration \(iteration): truncated output (\(result.standardOutput.count) of \(expected.count) bytes) returned as success")
            case .failure(let error):
                #expect(error is CancellationError)
            }
        }
    }

    @Test func uncancelledLargeOutputIsByteExact() async throws {
        let expected = (1...20000).map(String.init).joined(separator: "\n") + "\n"
        let result = try await ProcessRunner().run("/bin/sh", arguments: ["-c", "seq 1 20000"])
        #expect(result.exitCode == 0)
        #expect(result.standardOutput == expected)
        #expect(result.standardError.isEmpty)
    }
}
