import Foundation
import Testing
@testable import LaunchdKit

private func plist(_ label: String, source: PlistSource) -> ServicePlist {
    ServicePlist(url: URL(filePath: "/fixtures/\(source)/\(label).plist"), source: source, label: label)
}

private func record(_ label: String, _ domain: ServiceDomain, in records: [ServiceRecord]) -> ServiceRecord? {
    records.first { $0.label == label && $0.domain == domain }
}

@Suite struct ServiceCatalogMerging {

    @Test func plistAndRuntimeJoin() throws {
        let records = ServiceCatalog.merge(
            plists: [plist("com.example.daemon", source: .globalDaemons)],
            snapshots: [DomainSnapshot(domain: .system, services: [
                RuntimeJobInfo(label: "com.example.daemon", pid: 42, lastExitStatus: nil),
            ])],
            uid: 501)

        #expect(records.count == 1)
        let merged = try #require(record("com.example.daemon", .system, in: records))
        #expect(merged.kind == .daemon)
        #expect(merged.plist?.source == .globalDaemons)
        #expect(merged.runtime?.pid == 42)
        #expect(merged.status == .running)
        #expect(merged.disabledOverride == nil)
    }

    @Test func runtimeOnlyRecord() throws {
        let records = ServiceCatalog.merge(
            plists: [],
            snapshots: [
                DomainSnapshot(domain: .system, services: [
                    RuntimeJobInfo(label: "com.example.embedded", pid: 7),
                ]),
                DomainSnapshot(domain: .gui(501), services: [
                    RuntimeJobInfo(label: "com.example.xpc", pid: nil, lastExitStatus: 0),
                ]),
            ],
            uid: 501)

        #expect(records.count == 2)

        let daemon = try #require(record("com.example.embedded", .system, in: records))
        #expect(daemon.kind == .daemon)
        #expect(daemon.plist == nil)
        #expect(daemon.status == .running)

        let agent = try #require(record("com.example.xpc", .gui(501), in: records))
        #expect(agent.kind == .agent)
        #expect(agent.plist == nil)
        #expect(agent.status == .loaded)
    }

    @Test func plistOnlyRecord() throws {
        let records = ServiceCatalog.merge(
            plists: [plist("com.example.dormant", source: .userAgents)],
            snapshots: [DomainSnapshot(domain: .gui(501))],
            uid: 501)

        #expect(records.count == 1)
        let dormant = try #require(record("com.example.dormant", .gui(501), in: records))
        #expect(dormant.kind == .agent)
        #expect(dormant.runtime == nil)
        #expect(dormant.status == .notLoaded)
        #expect(dormant.disabledOverride == nil)
    }

    @Test func disabledOverridePropagation() throws {
        let records = ServiceCatalog.merge(
            plists: [
                plist("com.example.off", source: .globalDaemons),
                plist("com.example.on", source: .globalDaemons),
                plist("com.example.untouched", source: .globalDaemons),
            ],
            snapshots: [DomainSnapshot(
                domain: .system,
                services: [RuntimeJobInfo(label: "com.example.ghost", pid: nil)],
                disabledOverrides: [
                    "com.example.off": true,
                    "com.example.on": false,
                    "com.example.ghost": true,
                ])],
            uid: 501)

        #expect(try #require(record("com.example.off", .system, in: records)).disabledOverride == true)
        #expect(try #require(record("com.example.on", .system, in: records)).disabledOverride == false)
        #expect(try #require(record("com.example.untouched", .system, in: records)).disabledOverride == nil)
        // Runtime-only records pick up their override too.
        #expect(try #require(record("com.example.ghost", .system, in: records)).disabledOverride == true)
    }

    @Test func sameLabelInTwoDomains() throws {
        let label = "com.example.dual"
        let records = ServiceCatalog.merge(
            plists: [
                plist(label, source: .globalDaemons),
                plist(label, source: .globalAgents),
            ],
            snapshots: [
                DomainSnapshot(domain: .system, services: [RuntimeJobInfo(label: label, pid: 100)]),
                DomainSnapshot(domain: .gui(501), disabledOverrides: [label: true]),
            ],
            uid: 501)

        #expect(records.count == 2)

        let daemon = try #require(record(label, .system, in: records))
        #expect(daemon.kind == .daemon)
        #expect(daemon.runtime?.pid == 100)
        #expect(daemon.disabledOverride == nil)

        let agent = try #require(record(label, .gui(501), in: records))
        #expect(agent.kind == .agent)
        #expect(agent.runtime == nil)
        #expect(agent.disabledOverride == true)

        // Sorted by label then domain description: "gui/501" < "system".
        #expect(records.map(\.domain) == [.gui(501), .system])
    }

    @Test func duplicatePlistLabelsDoNotVanish() throws {
        let label = "com.example.shadowed"
        // Input order deliberately reversed; PlistSource.allCases order must
        // decide the winner, not input order.
        let records = ServiceCatalog.merge(
            plists: [
                plist(label, source: .globalDaemons),
                plist(label, source: .appleDaemons),
            ],
            snapshots: [DomainSnapshot(
                domain: .system,
                services: [RuntimeJobInfo(label: label, pid: 55)],
                disabledOverrides: [label: false])],
            uid: 501)

        #expect(records.count == 2)

        let winner = try #require(records.first { !$0.isShadowedCopy })
        #expect(winner.plist?.source == .appleDaemons)
        #expect(winner.runtime?.pid == 55)
        #expect(winner.disabledOverride == false)
        #expect(winner.shadowedCopyIndex == nil)

        let loser = try #require(records.first { $0.isShadowedCopy })
        #expect(loser.plist?.source == .globalDaemons)
        #expect(loser.runtime == nil)
        #expect(loser.label == label)
        #expect(loser.domain == .system)
        #expect(loser.shadowedCopyIndex == 1)

        // Distinct record ids so SwiftUI diffing never collides.
        #expect(winner.id != loser.id)
    }

    @Test func threeSameLabelPlistsKeepUniqueIdsAndPristineLabels() throws {
        let label = "com.example.tripled"
        let records = ServiceCatalog.merge(
            plists: [
                plist(label, source: .userAgents),
                plist(label, source: .globalAgents),
                plist(label, source: .appleAgents),
            ],
            snapshots: [DomainSnapshot(
                domain: .gui(501),
                services: [RuntimeJobInfo(label: label, pid: 9)],
                disabledOverrides: [label: true])],
            uid: 501)

        #expect(records.count == 3)
        // Labels are never mutated.
        #expect(records.allSatisfy { $0.label == label })
        // All ids distinct even with two shadowed copies.
        #expect(Set(records.map(\.id)).count == 3)

        // PlistSource.allCases order decides the winner and the copy order.
        let winner = try #require(records.first { !$0.isShadowedCopy })
        #expect(winner.plist?.source == .appleAgents)
        #expect(winner.runtime?.pid == 9)
        #expect(winner.disabledOverride == true)

        let copies = records.filter(\.isShadowedCopy).sorted { $0.shadowedCopyIndex! < $1.shadowedCopyIndex! }
        #expect(copies.map(\.shadowedCopyIndex) == [1, 2])
        #expect(copies.map(\.plist?.source) == [.globalAgents, .userAgents])
        #expect(copies.allSatisfy { $0.runtime == nil && $0.disabledOverride == nil })
    }

    @Test func realLabelEndingInDuplicateCannotCollideWithShadowedCopy() {
        let plain = "com.example.tool"
        let weird = "com.example.tool (duplicate)"
        let records = ServiceCatalog.merge(
            plists: [
                plist(plain, source: .globalAgents),
                plist(plain, source: .userAgents),
                plist(weird, source: .userAgents),
            ],
            snapshots: [],
            uid: 501)

        #expect(records.count == 3)
        #expect(Set(records.map(\.id)).count == 3)
        // The weird-but-real label stays a primary record.
        let weirdRecord = records.first { $0.label == weird }
        #expect(weirdRecord?.isShadowedCopy == false)
    }

    @Test func backgroundAgentJoinsUserDomainWithoutPhantoms() throws {
        // Present only in the user snapshot (a Background-session agent),
        // absent from gui: the plist record must join user/501 with the
        // real runtime, no gui Not-loaded phantom, no plist-less twin.
        let label = "com.apple.contactsd"
        let records = ServiceCatalog.merge(
            plists: [plist(label, source: .appleAgents)],
            snapshots: [
                DomainSnapshot(domain: .gui(501)),
                DomainSnapshot(domain: .user(501),
                               services: [RuntimeJobInfo(label: label, pid: 1703)],
                               disabledOverrides: [label: false]),
            ],
            uid: 501)

        #expect(records.count == 1)
        let merged = try #require(records.first)
        #expect(merged.domain == .user(501))
        #expect(merged.status == .running)
        #expect(merged.runtime?.pid == 1703)
        #expect(merged.plist?.source == .appleAgents)
        // disabledOverride comes from the snapshot the record joined.
        #expect(merged.disabledOverride == false)
    }

    @Test func agentLabelInBothSessionsKeepsBothJobsVisible() throws {
        // gui wins the plist join; the user-domain job is a distinct real
        // job and must stay visible as its own runtime-only record.
        let label = "com.example.bothsessions"
        let records = ServiceCatalog.merge(
            plists: [plist(label, source: .globalAgents)],
            snapshots: [
                DomainSnapshot(domain: .gui(501),
                               services: [RuntimeJobInfo(label: label, pid: 11)]),
                DomainSnapshot(domain: .user(501),
                               services: [RuntimeJobInfo(label: label, pid: 22)]),
            ],
            uid: 501)

        #expect(records.count == 2)

        let joined = try #require(record(label, .gui(501), in: records))
        #expect(joined.plist?.source == .globalAgents)
        #expect(joined.runtime?.pid == 11)

        let runtimeOnly = try #require(record(label, .user(501), in: records))
        #expect(runtimeOnly.plist == nil)
        #expect(runtimeOnly.runtime?.pid == 22)
    }

    @Test func agentLabelInNeitherSessionDefaultsToGuiNotLoaded() throws {
        let label = "com.example.dormant-agent"
        let records = ServiceCatalog.merge(
            plists: [plist(label, source: .globalAgents)],
            snapshots: [
                DomainSnapshot(domain: .gui(501)),
                DomainSnapshot(domain: .user(501)),
            ],
            uid: 501)

        #expect(records.count == 1)
        let dormant = try #require(record(label, .gui(501), in: records))
        #expect(dormant.status == .notLoaded)
        #expect(dormant.runtime == nil)
    }

    @Test func emptyInputs() {
        #expect(ServiceCatalog.merge(plists: [], snapshots: [], uid: 501).isEmpty)
    }

    @Test func sortedByLabelThenDomain() {
        let records = ServiceCatalog.merge(
            plists: [
                plist("com.example.bbb", source: .globalDaemons),
                plist("com.example.aaa", source: .userAgents),
                plist("com.example.aaa", source: .globalDaemons),
            ],
            snapshots: [],
            uid: 501)
        #expect(records.map(\.label) == ["com.example.aaa", "com.example.aaa", "com.example.bbb"])
        #expect(records[0].domain.description < records[1].domain.description)
    }
}

// MARK: - Launchctl facade

private struct MockRunner: CommandRunning {
    var responses: [String: CommandResult]

    func run(_ executable: String, arguments: [String]) async throws -> CommandResult {
        #expect(executable == "/bin/launchctl")
        let key = arguments.joined(separator: " ")
        guard let result = responses[key] else {
            Issue.record("unexpected launchctl invocation: \(key)")
            throw LaunchctlError.parseFailure("no canned response for \(key)")
        }
        return result
    }
}

@Suite struct LaunchctlFacade {

    @Test func domainSnapshotParsesPrintOutput() async throws {
        let runner = MockRunner(responses: [
            "print system": CommandResult(
                standardOutput: try fixture("print-system"), standardError: "", exitCode: 0),
        ])
        let snapshot = try await Launchctl(runner: runner).domainSnapshot(.system)

        #expect(snapshot.domain == .system)
        #expect(snapshot.services.count == 438)
        #expect(snapshot.disabledOverrides["com.apple.ftpd"] == true)
        #expect(snapshot.metadata["type"] == "system")
    }

    @Test func jobDetailPassesDomainSlashLabel() async throws {
        let runner = MockRunner(responses: [
            "print gui/501/com.apple.Finder": CommandResult(
                standardOutput: try fixture("print-svc-gui-finder"), standardError: "", exitCode: 0),
        ])
        let detail = try await Launchctl(runner: runner)
            .jobDetail(domain: .gui(501), label: "com.apple.Finder")

        #expect(detail[field: "state"] == "running")
        #expect(detail[field: "pid"] == "688")
        #expect(detail[field: "path"] == "/System/Library/LaunchAgents/com.apple.Finder.plist")
    }

    @Test func jobDetailFailureThrowsServiceNotFound() async throws {
        let runner = MockRunner(responses: [
            "print system/com.apple.mDNSResponder": CommandResult(
                standardOutput: "", standardError: try fixture("print-svc-system-notfound"), exitCode: 113),
        ])
        do {
            _ = try await Launchctl(runner: runner)
                .jobDetail(domain: .system, label: "com.apple.mDNSResponder")
            Issue.record("expected jobDetail to throw")
        } catch let error as LaunchctlError {
            guard case .serviceNotFound(let domain, let label) = error else {
                Issue.record("expected serviceNotFound, got \(error)")
                return
            }
            #expect(domain == .system)
            #expect(label == "com.apple.mDNSResponder")
        }
    }
}

// MARK: - ProcessRunner

@Suite struct ProcessRunnerExecution {

    @Test func capturesBothStreamsAndExitCode() async throws {
        let result = try await ProcessRunner().run(
            "/bin/sh", arguments: ["-c", "echo out; echo err 1>&2; exit 3"])
        #expect(result.standardOutput == "out\n")
        #expect(result.standardError == "err\n")
        #expect(result.exitCode == 3)
    }

    @Test func largeOutputOnBothStreamsDoesNotDeadlock() async throws {
        // ~130KB per stream, well past the 64KB pipe buffer. Sequential
        // draining would deadlock here.
        let result = try await ProcessRunner().run(
            "/bin/sh", arguments: ["-c", "seq 1 20000; seq 1 20000 1>&2"])
        #expect(result.exitCode == 0)
        #expect(result.standardOutput.hasPrefix("1\n2\n"))
        #expect(result.standardOutput.hasSuffix("20000\n"))
        #expect(result.standardError.hasSuffix("20000\n"))
        #expect(result.standardOutput.count > 100_000)
        #expect(result.standardError.count > 100_000)
    }

    @Test func missingExecutableThrows() async {
        await #expect(throws: (any Error).self) {
            _ = try await ProcessRunner().run("/nonexistent/binary", arguments: [])
        }
    }
}
