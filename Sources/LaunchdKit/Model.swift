import Foundation

/// A launchd domain, the namespace a job runs in.
public enum ServiceDomain: Hashable, Sendable, CustomStringConvertible {
    case system
    case user(uid_t)
    case gui(uid_t)

    /// The domain-target string launchctl expects, e.g. "system" or "gui/501".
    public var description: String {
        switch self {
        case .system: "system"
        case .user(let uid): "user/\(uid)"
        case .gui(let uid): "gui/\(uid)"
        }
    }
}

public enum ServiceKind: String, Hashable, Sendable {
    case daemon
    case agent
}

/// One of the standard on-disk locations launchd job definitions live in.
public enum PlistSource: CaseIterable, Hashable, Sendable {
    case appleDaemons   // /System/Library/LaunchDaemons
    case appleAgents    // /System/Library/LaunchAgents
    case globalDaemons  // /Library/LaunchDaemons
    case globalAgents   // /Library/LaunchAgents
    case userAgents     // ~/Library/LaunchAgents

    /// Apple-owned locations are covered by SIP and can never be modified.
    public var isSIPProtected: Bool {
        self == .appleDaemons || self == .appleAgents
    }

    public var kind: ServiceKind {
        switch self {
        case .appleDaemons, .globalDaemons: .daemon
        case .appleAgents, .globalAgents, .userAgents: .agent
        }
    }

    /// Directory holding the plists. `home` is the current user's real home
    /// directory; it is only used for `userAgents`.
    public func directoryURL(home: URL) -> URL {
        switch self {
        case .appleDaemons: URL(filePath: "/System/Library/LaunchDaemons", directoryHint: .isDirectory)
        case .appleAgents: URL(filePath: "/System/Library/LaunchAgents", directoryHint: .isDirectory)
        case .globalDaemons: URL(filePath: "/Library/LaunchDaemons", directoryHint: .isDirectory)
        case .globalAgents: URL(filePath: "/Library/LaunchAgents", directoryHint: .isDirectory)
        case .userAgents: home.appending(path: "Library/LaunchAgents", directoryHint: .isDirectory)
        }
    }

    /// The domain jobs from this source are bootstrapped into.
    public func domain(uid: uid_t) -> ServiceDomain {
        switch self {
        case .appleDaemons, .globalDaemons: .system
        case .appleAgents, .globalAgents, .userAgents: .gui(uid)
        }
    }

    public var displayName: String {
        switch self {
        case .appleDaemons: "Apple Daemons"
        case .appleAgents: "Apple Agents"
        case .globalDaemons: "Global Daemons"
        case .globalAgents: "Global Agents"
        case .userAgents: "My Agents"
        }
    }
}

/// Live state of one job as reported by a domain-level `launchctl print`.
public struct RuntimeJobInfo: Hashable, Sendable {
    public var label: String
    /// nil when the job is loaded but not running.
    public var pid: pid_t?
    /// nil when the job has never exited ("-" in launchctl output).
    /// Negative values are the signal that terminated the job.
    public var lastExitStatus: Int?

    public init(label: String, pid: pid_t? = nil, lastExitStatus: Int? = nil) {
        self.label = label
        self.pid = pid
        self.lastExitStatus = lastExitStatus
    }
}

/// Everything parsed out of one domain-level `launchctl print <domain>`.
public struct DomainSnapshot: Sendable {
    public var domain: ServiceDomain
    public var services: [RuntimeJobInfo]
    /// Persistent enable/disable overrides ("disabled services" block).
    /// true means disabled.
    public var disabledOverrides: [String: Bool]
    /// Top-level scalar `key = value` pairs of the domain envelope.
    public var metadata: [String: String]

    public init(domain: ServiceDomain, services: [RuntimeJobInfo] = [],
                disabledOverrides: [String: Bool] = [:], metadata: [String: String] = [:]) {
        self.domain = domain
        self.services = services
        self.disabledOverrides = disabledOverrides
        self.metadata = metadata
    }
}

/// One job definition file on disk.
public struct ServicePlist: Hashable, Sendable, Identifiable {
    public var id: URL { url }
    public var url: URL
    public var source: PlistSource
    /// The Label key; falls back to the filename stem when missing or unreadable.
    public var label: String
    /// nil when the file could not be read or parsed; see `loadError`.
    public var content: [String: PlistValue]?
    public var loadError: String?

    public init(url: URL, source: PlistSource, label: String,
                content: [String: PlistValue]? = nil, loadError: String? = nil) {
        self.url = url
        self.source = source
        self.label = label
        self.content = content
        self.loadError = loadError
    }

    public var program: String? {
        if case .string(let s)? = content?["Program"] { return s }
        return programArguments?.first
    }

    public var programArguments: [String]? {
        guard case .array(let items)? = content?["ProgramArguments"] else { return nil }
        return items.compactMap { if case .string(let s) = $0 { s } else { nil } }
    }

    public var runAtLoad: Bool {
        if case .boolean(let b)? = content?["RunAtLoad"] { return b }
        return false
    }
}

/// A service as launchman presents it: the merge of an on-disk definition
/// and/or a live launchd job, in one domain.
public struct ServiceRecord: Hashable, Sendable, Identifiable {
    public var label: String
    public var domain: ServiceDomain
    public var kind: ServiceKind
    public var plist: ServicePlist?
    /// nil when the job is not loaded in the domain.
    public var runtime: RuntimeJobInfo?
    /// Persistent override state: true disabled, false explicitly enabled,
    /// nil when no override is recorded.
    public var disabledOverride: Bool?
    /// 1-based position among same-label definitions shadowed by the
    /// primary one; nil for the primary record.
    public var shadowedCopyIndex: Int?

    public var isShadowedCopy: Bool { shadowedCopyIndex != nil }

    public var id: String {
        if let shadowedCopyIndex {
            "\(domain)/\(label)#copy\(shadowedCopyIndex)"
        } else {
            "\(domain)/\(label)"
        }
    }

    public init(label: String, domain: ServiceDomain, kind: ServiceKind,
                plist: ServicePlist? = nil, runtime: RuntimeJobInfo? = nil,
                disabledOverride: Bool? = nil, shadowedCopyIndex: Int? = nil) {
        self.label = label
        self.domain = domain
        self.kind = kind
        self.plist = plist
        self.runtime = runtime
        self.disabledOverride = disabledOverride
        self.shadowedCopyIndex = shadowedCopyIndex
    }

    public enum Status: Hashable, Sendable {
        case running        // loaded, has a pid
        case loaded         // loaded, not running
        case notLoaded      // definition on disk only
    }

    public var status: Status {
        guard let runtime else { return .notLoaded }
        return runtime.pid != nil ? .running : .loaded
    }

    /// Records defined under /System can never be modified (SIP).
    public var isSIPProtected: Bool { plist?.source.isSIPProtected ?? false }

    public var isApple: Bool {
        label.hasPrefix("com.apple.") || label.hasPrefix("application.com.apple.") || isSIPProtected
    }
}

/// Parsed per-service `launchctl print <domain>/<label>` output.
public struct JobDetail: Sendable {
    /// The raw launchctl output, verbatim.
    public var raw: String
    /// Ordered top-level scalar `key = value` pairs.
    public var fields: [Field]

    public struct Field: Hashable, Sendable, Identifiable {
        public var name: String
        public var value: String
        public var id: String { name }
        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    public init(raw: String, fields: [Field] = []) {
        self.raw = raw
        self.fields = fields
    }

    public subscript(field name: String) -> String? {
        fields.first { $0.name == name }?.value
    }
}

/// Result of running an external command.
public struct CommandResult: Hashable, Sendable {
    public var standardOutput: String
    public var standardError: String
    public var exitCode: Int32

    public init(standardOutput: String, standardError: String, exitCode: Int32) {
        self.standardOutput = standardOutput
        self.standardError = standardError
        self.exitCode = exitCode
    }
}

/// Abstraction over process execution so LaunchdKit is testable without
/// touching the real launchd.
public protocol CommandRunning: Sendable {
    func run(_ executable: String, arguments: [String]) async throws -> CommandResult
}

public enum LaunchctlError: Error, Sendable, LocalizedError {
    case commandFailed(exitCode: Int32, standardError: String)
    case serviceNotFound(domain: ServiceDomain, label: String)
    case permissionDenied(domain: ServiceDomain)
    case parseFailure(String)

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let code, let stderr):
            "launchctl exited with status \(code): \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
        case .serviceNotFound(let domain, let label):
            "Service \(label) was not found in domain \(domain)"
        case .permissionDenied(let domain):
            "Access to domain \(domain) was denied"
        case .parseFailure(let reason):
            "Could not parse launchctl output: \(reason)"
        }
    }
}
