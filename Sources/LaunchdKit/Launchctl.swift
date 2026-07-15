import Foundation

/// Typed facade over /bin/launchctl. Runs the tool through a CommandRunning
/// so everything here is testable with canned output.
public struct Launchctl: Sendable {
    private static let executable = "/bin/launchctl"

    private let runner: any CommandRunning

    public init(runner: any CommandRunning = ProcessRunner()) {
        self.runner = runner
    }

    /// `launchctl print <domain>`: the domain envelope, its services table,
    /// and its disabled-overrides block.
    public func domainSnapshot(_ domain: ServiceDomain) async throws -> DomainSnapshot {
        let output = try await output(["print", domain.description], domain: domain, label: nil)
        return LaunchctlParser.parseDomainSnapshot(output, domain: domain)
    }

    /// `launchctl print-disabled <domain>`. true means disabled.
    public func disabledOverrides(_ domain: ServiceDomain) async throws -> [String: Bool] {
        let output = try await output(["print-disabled", domain.description], domain: domain, label: nil)
        return LaunchctlParser.parseDisabledOverrides(output)
    }

    /// `launchctl print <domain>/<label>`: one service's detail block.
    public func jobDetail(domain: ServiceDomain, label: String) async throws -> JobDetail {
        let output = try await output(["print", "\(domain)/\(label)"], domain: domain, label: label)
        return LaunchctlParser.parseJobDetail(output)
    }

    /// Legacy `launchctl list` for the caller's own session.
    public func legacyList() async throws -> [RuntimeJobInfo] {
        let output = try await output(["list"], domain: .gui(getuid()), label: nil)
        return LaunchctlParser.parseLegacyList(output)
    }

    /// Run launchctl and return stdout, mapping any non-zero exit to a
    /// classified LaunchctlError.
    private func output(_ arguments: [String], domain: ServiceDomain, label: String?) async throws -> String {
        let result = try await runner.run(Self.executable, arguments: arguments)
        guard result.exitCode == 0 else {
            // launchctl reports errors on either stream depending on the
            // subcommand; classify against both.
            let message = [result.standardError, result.standardOutput]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            throw LaunchctlParser.classifyFailure(
                exitCode: result.exitCode, output: message, domain: domain, label: label)
        }
        return result.standardOutput
    }
}
