import Foundation
import Testing
@testable import LaunchdKit

private func job(_ label: String, in snapshot: DomainSnapshot) -> RuntimeJobInfo? {
    snapshot.services.first { $0.label == label }
}

@Suite struct DomainSnapshotParsing {

    @Test func systemDomain() throws {
        let snapshot = LaunchctlParser.parseDomainSnapshot(try fixture("print-system"), domain: .system)

        #expect(snapshot.domain == .system)
        #expect(snapshot.services.count == 438)
        // The envelope reports its own service count; the table must match it.
        #expect(snapshot.metadata["service count"] == "438")
        #expect(snapshot.metadata["type"] == "system")
        #expect(snapshot.metadata["handle"] == "0")
        #expect(snapshot.metadata["creator"] == "launchd[1]")
        #expect(snapshot.metadata["properties"] == "uncorked | audit check done | bootcache hack")

        let running = try #require(job("com.apple.kernelmanager_helper", in: snapshot))
        #expect(running.pid == 770)
        #expect(running.lastExitStatus == nil)

        let notRunning = try #require(job("com.apple.wifiFirmwareLoader", in: snapshot))
        #expect(notRunning.pid == nil)
        #expect(notRunning.lastExitStatus == 0)

        let failed = try #require(job("com.example.svc088", in: snapshot))
        #expect(failed.pid == nil)
        #expect(failed.lastExitStatus == 78)

        // Status column annotation "(jt)" instead of "-" or an integer;
        // the row survives with an unknown exit status.
        let annotated = try #require(job("com.apple.modelmanagerd", in: snapshot))
        #expect(annotated.pid == 13907)
        #expect(annotated.lastExitStatus == nil)

        #expect(snapshot.disabledOverrides.count == 18)
        #expect(snapshot.disabledOverrides["com.apple.ftpd"] == true)
        #expect(snapshot.disabledOverrides["com.apple.bootpd"] == true)
        #expect(snapshot.disabledOverrides["com.apple.screensharing"] == false)
        #expect(snapshot.disabledOverrides["com.openssh.sshd"] == false)
    }

    @Test func guiDomain() throws {
        let snapshot = LaunchctlParser.parseDomainSnapshot(try fixture("print-gui"), domain: .gui(501))

        #expect(snapshot.services.count == 461)
        #expect(snapshot.metadata["service count"] == "461")
        #expect(snapshot.metadata["type"] == "login")
        #expect(snapshot.metadata["handle"] == "100025")
        #expect(snapshot.metadata["session"] == "Aqua")
        #expect(snapshot.metadata["properties"] == "gui | gui login")
        // Environment block entries must not leak into envelope metadata.
        #expect(snapshot.metadata["DISPLAY"] == nil)
        #expect(snapshot.metadata["SSH_AUTH_SOCK"] == nil)

        let sync = try #require(job("com.apple.syncdefaultsd", in: snapshot))
        #expect(sync.pid == 742)
        #expect(sync.lastExitStatus == nil)

        let finder = try #require(job("com.apple.Finder", in: snapshot))
        #expect(finder.pid == 688)

        let safari = try #require(job("com.apple.SafariHistoryServiceAgent", in: snapshot))
        #expect(safari.pid == nil)
        #expect(safari.lastExitStatus == nil)

        #expect(snapshot.disabledOverrides.count == 22)
        #expect(snapshot.disabledOverrides["com.apple.ScriptMenuApp"] == true)
        #expect(snapshot.disabledOverrides["com.example.svc054"] == true)
        #expect(snapshot.disabledOverrides["com.apple.Siri.agent"] == false)
    }

    @Test func userDomain() throws {
        let snapshot = LaunchctlParser.parseDomainSnapshot(try fixture("print-user"), domain: .user(501))

        #expect(snapshot.services.count == 82)
        #expect(snapshot.metadata["service count"] == "82")
        #expect(snapshot.metadata["type"] == "user")
        #expect(snapshot.metadata["session"] == "Background")

        let helper = try #require(job("com.apple.iCloudHelper", in: snapshot))
        #expect(helper.pid == nil)
        #expect(helper.lastExitStatus == 0)

        #expect(snapshot.disabledOverrides.count == 22)
        #expect(snapshot.disabledOverrides["com.apple.ManagedClientAgent.enrollagent"] == true)
        #expect(snapshot.disabledOverrides["com.apple.weather.menu"] == false)
    }

    @Test func emptyInput() {
        let snapshot = LaunchctlParser.parseDomainSnapshot("", domain: .system)
        #expect(snapshot.services.isEmpty)
        #expect(snapshot.disabledOverrides.isEmpty)
        #expect(snapshot.metadata.isEmpty)
    }

    @Test func garbageInput() {
        let garbage = "}}}{{\n\t\t\t\n%%% not launchctl output\n= {\n\t- - -\nservices = }\n"
        let snapshot = LaunchctlParser.parseDomainSnapshot(garbage, domain: .gui(501))
        #expect(snapshot.services.isEmpty)
        #expect(snapshot.disabledOverrides.isEmpty)
    }

    @Test func labelEndingInOpenBrace() throws {
        // A label ending in "{" must parse as a table row, not swallow the
        // rest of the domain as an unclosed block.
        let text = """
        gui/501 = {
        \ttype = login
        \thandle = 100025
        \tsecurity context = {
        \t\tuid = 501
        \t\tasid = 100025
        \t}
        \tservices = {
        \t\t     123      - \tcom.ok.first
        \t\t       0      0 \tcom.weird.brace{
        \t\t     456      - \tcom.ok.second
        \t\t       0      2 \tcom.ok.third
        \t}
        \tdisabled services = {
        \t\t"com.ok.first" => enabled
        \t\t"com.weird.brace{" => disabled
        \t}
        \tproperties = gui | gui login
        }
        """
        let snapshot = LaunchctlParser.parseDomainSnapshot(text, domain: .gui(501))

        #expect(snapshot.services.count == 4)
        let braced = try #require(job("com.weird.brace{", in: snapshot))
        #expect(braced.pid == nil)
        #expect(braced.lastExitStatus == 0)
        #expect(job("com.ok.second", in: snapshot)?.pid == 456)
        #expect(job("com.ok.third", in: snapshot)?.lastExitStatus == 2)

        #expect(snapshot.disabledOverrides.count == 2)
        #expect(snapshot.disabledOverrides["com.weird.brace{"] == true)
        #expect(snapshot.disabledOverrides["com.ok.first"] == false)

        #expect(snapshot.metadata["type"] == "login")
        #expect(snapshot.metadata["properties"] == "gui | gui login")
        // Security-context contents stay out of the envelope metadata.
        #expect(snapshot.metadata["uid"] == nil)
        #expect(snapshot.metadata["asid"] == nil)
    }

    @Test func gluedBraceInEnvelopeBlock() throws {
        // An opaque envelope block whose closing brace is glued onto the end
        // of a content line must not derail section detection or metadata
        // capture for everything after it.
        let text = """
        gui/501 = {
        \ttype = login
        \topaque data = {
        \t\t"blob" => \t\t"key-material" => \t}
        \tsecurity context = {
        \t\tuid = 501
        \t}
        \tservices = {
        \t\t     123      - \tcom.ok.first
        \t}
        \tdisabled services = {
        \t\t"com.ok.first" => enabled
        \t}
        \tproperties = gui | gui login
        }
        """
        let snapshot = LaunchctlParser.parseDomainSnapshot(text, domain: .gui(501))

        #expect(snapshot.services.count == 1)
        #expect(job("com.ok.first", in: snapshot)?.pid == 123)
        #expect(snapshot.disabledOverrides["com.ok.first"] == false)
        #expect(snapshot.metadata["type"] == "login")
        #expect(snapshot.metadata["properties"] == "gui | gui login")
        #expect(snapshot.metadata["uid"] == nil)
        #expect(snapshot.metadata["blob"] == nil)
    }

    @Test func labelContainingSpaces() throws {
        let text = """
        gui/501 = {
        \ttype = login
        \tservices = {
        \t\t     123      - \tcom.example.label with spaces
        \t\t       0      2 \tapplication.com.apple.Some App.100
        \t}
        }
        """
        let snapshot = LaunchctlParser.parseDomainSnapshot(text, domain: .gui(501))
        #expect(snapshot.services.count == 2)

        let spaced = try #require(job("com.example.label with spaces", in: snapshot))
        #expect(spaced.pid == 123)
        #expect(spaced.lastExitStatus == nil)

        let app = try #require(job("application.com.apple.Some App.100", in: snapshot))
        #expect(app.pid == nil)
        #expect(app.lastExitStatus == 2)
    }
}

@Suite struct DisabledOverridesParsing {

    @Test func systemOverrides() throws {
        let overrides = LaunchctlParser.parseDisabledOverrides(try fixture("print-disabled-system"))
        #expect(overrides.count == 18)
        #expect(overrides["com.apple.ftpd"] == true)
        #expect(overrides["com.apple.CSCSupportd"] == true)
        #expect(overrides["com.apple.mdmclient.daemon.runatboot"] == true)
        #expect(overrides["com.apple.smbd"] == false)
        #expect(overrides["com.apple.ftp-proxy"] == false)
    }

    @Test func guiOverrides() throws {
        let overrides = LaunchctlParser.parseDisabledOverrides(try fixture("print-disabled-gui"))
        #expect(overrides.count == 22)
        #expect(overrides["com.apple.FolderActionsDispatcher"] == true)
        #expect(overrides["com.apple.appleseed.seedusaged.postinstall"] == true)
        #expect(overrides["com.example.svc043"] == false)
    }

    @Test func unquotedLabelsAndJunk() {
        let text = "com.foo.bar => disabled\n\"com.foo.baz\" => enabled\nnonsense line\nx => maybe\n"
        let overrides = LaunchctlParser.parseDisabledOverrides(text)
        #expect(overrides.count == 2)
        #expect(overrides["com.foo.bar"] == true)
        #expect(overrides["com.foo.baz"] == false)
    }

    @Test func emptyInput() {
        #expect(LaunchctlParser.parseDisabledOverrides("").isEmpty)
    }
}

@Suite struct LegacyListParsing {

    @Test func fullFixture() throws {
        let jobs = LaunchctlParser.parseLegacyList(try fixture("list"))
        // 544 lines minus the PID/Status/Label header.
        #expect(jobs.count == 543)
        // The header must not survive as a row.
        #expect(!jobs.contains { $0.label == "Label" })

        let finder = try #require(jobs.first { $0.label == "com.apple.Finder" })
        #expect(finder.pid == 688)
        #expect(finder.lastExitStatus == 0)

        // Dash pid means not running.
        let safari = try #require(jobs.first { $0.label == "com.apple.SafariHistoryServiceAgent" })
        #expect(safari.pid == nil)
        #expect(safari.lastExitStatus == 0)

        // The one row with a non-zero exit status in the capture.
        let failed = try #require(jobs.first { $0.label == "com.example.svc042" })
        #expect(failed.pid == nil)
        #expect(failed.lastExitStatus == 78)
    }

    @Test func negativeStatusRow() {
        // Not present in the capture, but launchctl reports terminating
        // signals as negative statuses.
        let jobs = LaunchctlParser.parseLegacyList("PID\tStatus\tLabel\n-\t-9\tcom.example.killed\n")
        #expect(jobs.count == 1)
        #expect(jobs.first?.pid == nil)
        #expect(jobs.first?.lastExitStatus == -9)
    }

    @Test func emptyAndGarbageInput() {
        #expect(LaunchctlParser.parseLegacyList("").isEmpty)
        #expect(LaunchctlParser.parseLegacyList("random text\nwith no tabs\n{}\n").isEmpty)
        #expect(LaunchctlParser.parseLegacyList("a\tb\tc\n").isEmpty)
    }
}

@Suite struct JobDetailParsing {

    @Test func runningAgent() throws {
        let text = try fixture("print-svc-gui-finder")
        let detail = LaunchctlParser.parseJobDetail(text)

        #expect(detail.raw == text)
        // First scalar inside the outer block, in order.
        #expect(detail.fields.first?.name == "active count")
        #expect(detail.fields.first?.value == "7")

        #expect(detail[field: "path"] == "/System/Library/LaunchAgents/com.apple.Finder.plist")
        #expect(detail[field: "type"] == "LaunchAgent")
        #expect(detail[field: "state"] == "running")
        #expect(detail[field: "pid"] == "688")
        #expect(detail[field: "program"] == "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder")
        #expect(detail[field: "bundle id"] == "com.apple.finder")
        #expect(detail[field: "last exit code"] == "(never exited)")
        // Value containing its own " = " stays verbatim.
        #expect(detail[field: "checked allocations"] == "0 (queried = 1)")
        #expect(detail[field: "properties"] == "app | system service | exponential throttling | tle system")

        // Nested blocks are skipped: environment, endpoints, coalitions.
        #expect(detail[field: "DISPLAY"] == nil)
        #expect(detail[field: "PATH"] == nil)
        #expect(detail[field: "XPC_SERVICE_NAME"] == nil)
        #expect(detail[field: "port"] == nil)
        #expect(detail[field: "ID"] == nil)
    }

    @Test func loadedNotRunningAgent() throws {
        let detail = LaunchctlParser.parseJobDetail(try fixture("print-svc-gui-notrunning"))

        #expect(detail[field: "path"] ==
            "/System/Volumes/Preboot/Cryptexes/App/System/Library/LaunchAgents/com.apple.SafariHistoryServiceAgent.plist")
        #expect(detail[field: "state"] == "not running")
        #expect(detail[field: "program"] == "/System/Cryptexes/App/usr/libexec/SafariHistoryServiceAgent")
        #expect(detail[field: "runs"] == "0")
        #expect(detail[field: "last exit code"] == "(never exited)")
        #expect(detail[field: "spawn type"] == "daemon (3)")
        #expect(detail[field: "jetsam memory limit (active)"] == "(unlimited)")
        // No pid line when the job is not running.
        #expect(detail[field: "pid"] == nil)
        // Scalars nested inside event triggers must not surface.
        #expect(detail[field: "keepalive"] == nil)
        #expect(detail[field: "service"] == nil)
    }

    @Test func gluedClosingBracesKeepTrailingFields() throws {
        // Modeled on gui/501/com.apple.networkserviceproxy: opaque XPC
        // descriptor values print with no trailing newline, so nested blocks
        // close with a brace glued onto the end of a content line. The
        // trailing top-level scalars must still be captured.
        let text = """
        gui/501/com.example.gluey = {
        \tactive count = 9
        \tpath = /System/Library/LaunchAgents/com.example.gluey.plist
        \tstate = running
        \tlast exit code = (never exited)

        \tevent triggers = {
        \t\tnew-handles => {
        \t\t\tkeepalive = 0
        \t\t\tservice = com.example.gluey
        \t\t\tdescriptor = {
        \t\t\t\t"aux-data" => {
        \t\t\t\t\t"ServerAuxilaryData" => \t\t\t\t\t"ManagerAuxilaryData" => \t\t\t\t}
        \t\t\t\t"handles-array" => [
        \t\t\t\t\t0 = {
        \t\t\t\t\t\t"file-descriptor" => \t\t\t\t\t\t"session-name" => "nsp_session"
        \t\t\t\t\t\t"type" => 1
        \t\t\t\t\t}
        \t\t\t\t\t1 = {
        \t\t\t\t\t\t"file-descriptor" => \t\t\t\t\t\t"type" => 3
        \t\t\t\t\t\t"control-unit" => 1
        \t\t\t\t\t\t"key-material" => \t\t\t\t\t}
        \t\t\t\t]
        \t\t\t}
        \t\t}
        \t}

        \tspawn type = daemon (3)
        \tjetsam priority = 40
        \tjob state = running
        \tproperties = partial import | example
        }
        """
        let detail = LaunchctlParser.parseJobDetail(text)

        // Fields before the glued-brace block.
        #expect(detail.fields.first?.name == "active count")
        #expect(detail[field: "active count"] == "9")
        #expect(detail[field: "state"] == "running")
        #expect(detail[field: "last exit code"] == "(never exited)")

        // Fields after it must survive the depth drift.
        #expect(detail[field: "spawn type"] == "daemon (3)")
        #expect(detail[field: "jetsam priority"] == "40")
        #expect(detail[field: "job state"] == "running")
        #expect(detail[field: "properties"] == "partial import | example")

        // Nested trigger content must not leak into the field list.
        #expect(detail[field: "keepalive"] == nil)
        #expect(detail[field: "service"] == nil)
        #expect(detail[field: "control-unit"] == nil)
    }

    @Test func emptyAndGarbageInput() {
        let empty = LaunchctlParser.parseJobDetail("")
        #expect(empty.raw.isEmpty)
        #expect(empty.fields.isEmpty)

        let garbage = LaunchctlParser.parseJobDetail("}}}\nnot a block\nkey = value outside any block\n")
        #expect(garbage.fields.isEmpty)
    }
}

@Suite struct FailureClassification {

    @Test func deniedFixtureMapsToServiceNotFound() throws {
        // Unprivileged per-service query in the system domain; launchctl
        // masks it as a lookup failure with exit code 113.
        let output = try fixture("print-svc-system-notfound")
        let error = LaunchctlParser.classifyFailure(
            exitCode: 113, output: output, domain: .system, label: "com.apple.mDNSResponder")
        guard case .serviceNotFound(let domain, let label) = error else {
            Issue.record("expected serviceNotFound, got \(error)")
            return
        }
        #expect(domain == .system)
        #expect(label == "com.apple.mDNSResponder")
    }

    @Test func labelRecoveredFromOutputWhenMissing() throws {
        let output = try fixture("print-svc-system-notfound")
        let error = LaunchctlParser.classifyFailure(
            exitCode: 113, output: output, domain: .system, label: nil)
        guard case .serviceNotFound(_, let label) = error else {
            Issue.record("expected serviceNotFound, got \(error)")
            return
        }
        #expect(label == "com.apple.mDNSResponder")
    }

    @Test(arguments: [
        "Not privileged to signal service.",
        "Permission denied",
        "Bootstrap failed: Operation not permitted",
    ])
    func permissionDenied(message: String) {
        let error = LaunchctlParser.classifyFailure(
            exitCode: 1, output: message, domain: .gui(501), label: "com.example.svc001")
        guard case .permissionDenied(let domain) = error else {
            Issue.record("expected permissionDenied, got \(error)")
            return
        }
        #expect(domain == .gui(501))
    }

    @Test func unknownFailureKeepsOutputAsStderr() {
        let error = LaunchctlParser.classifyFailure(
            exitCode: 64, output: "Usage: launchctl print <target>", domain: .system, label: nil)
        guard case .commandFailed(let code, let stderr) = error else {
            Issue.record("expected commandFailed, got \(error)")
            return
        }
        #expect(code == 64)
        #expect(stderr == "Usage: launchctl print <target>")
    }
}
