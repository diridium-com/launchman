import Foundation

/// Pure parsers for launchctl's human-oriented output. The format is not a
/// stable API, so every function here degrades gracefully: unknown blocks
/// are skipped and malformed lines are ignored.
public enum LaunchctlParser {

    // MARK: - Domain snapshot

    /// Parse a full `launchctl print <domain>` output: the services table,
    /// the disabled-overrides block if present, and the envelope's top-level
    /// scalar metadata.
    ///
    /// Structure is tracked by indentation, not brace counting: real output
    /// glues a block's closing brace onto the end of content lines (opaque
    /// XPC values print without a trailing newline), and a service label may
    /// itself end in "{". Envelope-level lines sit at exactly one tab;
    /// nested block content is deeper.
    public static func parseDomainSnapshot(_ text: String, domain: ServiceDomain) -> DomainSnapshot {
        var snapshot = DomainSnapshot(domain: domain)

        enum Section { case none, services, disabled }
        var section = Section.none
        // Indentation of the opener of an envelope block being skipped;
        // nil when at envelope level. A skipped block ends at the first
        // line back at (or above) its opener's indentation, so a closing
        // brace glued onto a content line cannot drift the state.
        var skippedBlockTabs: Int? = nil

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            switch section {
            case .services:
                // Rows first, so a label ending in "{" stays a row. Only a
                // bare "}" terminates the table.
                if trimmed == "}" {
                    section = .none
                } else if let info = parseServiceRow(line) {
                    snapshot.services.append(info)
                }
            case .disabled:
                if trimmed == "}" {
                    section = .none
                } else if let (label, isDisabled) = parseDisabledRow(trimmed) {
                    snapshot.disabledOverrides[label] = isDisabled
                }
            case .none:
                let tabs = leadingTabCount(of: line)
                if tabs == 0 { continue }  // domain header and envelope closer
                if let opener = skippedBlockTabs {
                    if tabs > opener { continue }
                    skippedBlockTabs = nil
                }
                if trimmed == "services = {" {
                    section = .services
                } else if trimmed == "disabled services = {" {
                    section = .disabled
                } else if trimmed.hasSuffix("{") {
                    skippedBlockTabs = tabs
                } else if let (key, value) = parseScalar(trimmed) {
                    snapshot.metadata[key] = value
                }
            }
        }
        return snapshot
    }

    // MARK: - Disabled overrides

    /// Parse `launchctl print-disabled <domain>` output. Also accepts a bare
    /// disabled-services block. true means disabled.
    public static func parseDisabledOverrides(_ text: String) -> [String: Bool] {
        var overrides: [String: Bool] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let (label, isDisabled) = parseDisabledRow(trimmed) {
                overrides[label] = isDisabled
            }
        }
        return overrides
    }

    // MARK: - Legacy list

    /// Parse legacy `launchctl list` output: TAB-separated rows under a
    /// "PID\tStatus\tLabel" header.
    public static func parseLegacyList(_ text: String) -> [RuntimeJobInfo] {
        var jobs: [RuntimeJobInfo] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3 else { continue }
            // The header row fails pid parsing and falls out here too.
            guard let pid = parsePID(fields[0]),
                  let status = parseExitStatus(fields[1]) else { continue }
            let label = fields[2].trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty else { continue }
            jobs.append(RuntimeJobInfo(label: label, pid: pid, lastExitStatus: status))
        }
        return jobs
    }

    // MARK: - Per-service detail

    /// Parse `launchctl print <domain>/<label>` output. Top-level scalar
    /// `key = value` lines become ordered fields; nested blocks (environment,
    /// endpoints, event triggers, ...) are skipped. Indentation decides what
    /// is top-level: scalars sit at exactly one tab, nested content deeper.
    /// Brace counting is unreliable here because opaque values glue a
    /// block's closing brace onto the end of a content line.
    public static func parseJobDetail(_ text: String) -> JobDetail {
        var fields: [JobDetail.Field] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            guard leadingTabCount(of: line) == 1 else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasSuffix("{") { continue }
            if let (key, value) = parseScalar(trimmed) {
                fields.append(JobDetail.Field(name: key, value: value))
            }
        }
        return JobDetail(raw: text, fields: fields)
    }

    // MARK: - Failure classification

    /// Map a non-zero launchctl exit into a typed error based on its output.
    public static func classifyFailure(exitCode: Int32, output: String,
                                       domain: ServiceDomain, label: String?) -> LaunchctlError {
        if output.contains("Could not find service") {
            return .serviceNotFound(domain: domain, label: label ?? quotedName(in: output) ?? "unknown")
        }
        if output.contains("Not privileged")
            || output.contains("Permission denied")
            || output.contains("Operation not permitted") {
            return .permissionDenied(domain: domain)
        }
        return .commandFailed(exitCode: exitCode, standardError: output)
    }

    // MARK: - Line-level helpers

    /// One services-table row: leading whitespace, right-aligned pid,
    /// whitespace, last-exit-status ("-" or an integer), a TAB, then the
    /// label. Labels can contain spaces.
    private static func parseServiceRow(_ line: Substring) -> RuntimeJobInfo? {
        let isSpace: (Character) -> Bool = { $0 == " " || $0 == "\t" }
        var rest = line.drop(while: isSpace)

        guard let pidEnd = rest.firstIndex(where: isSpace) else { return nil }
        guard let pid = parsePID(rest[..<pidEnd]) else { return nil }
        rest = rest[pidEnd...].drop(while: isSpace)

        guard let statusEnd = rest.firstIndex(where: isSpace) else { return nil }
        // Real captures contain annotations like "(jt)" in the status column;
        // keep the row and treat the exit status as unknown.
        let status = parseExitStatus(rest[..<statusEnd]) ?? nil

        // The label is everything after the tab that follows the status.
        guard let tab = rest[statusEnd...].firstIndex(of: "\t") else { return nil }
        let label = rest[rest.index(after: tab)...].trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return nil }

        return RuntimeJobInfo(label: label, pid: pid, lastExitStatus: status)
    }

    /// One disabled-overrides row: `"label" => enabled|disabled`. Quotes
    /// around the label are optional. Returns (label, isDisabled).
    private static func parseDisabledRow(_ trimmed: String) -> (String, Bool)? {
        guard let arrow = trimmed.range(of: " => ") else { return nil }
        var label = trimmed[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)
        if label.count >= 2, label.hasPrefix("\""), label.hasSuffix("\"") {
            label = String(label.dropFirst().dropLast())
        }
        guard !label.isEmpty else { return nil }
        switch trimmed[arrow.upperBound...].trimmingCharacters(in: .whitespaces) {
        case "disabled": return (label, true)
        case "enabled": return (label, false)
        default: return nil
        }
    }

    /// Number of leading tab characters; launchctl indents with tabs only.
    private static func leadingTabCount(of line: Substring) -> Int {
        line.prefix(while: { $0 == "\t" }).count
    }

    /// A `key = value` scalar line, already trimmed. Keys and values keep
    /// their exact text.
    private static func parseScalar(_ trimmed: String) -> (String, String)? {
        if let separator = trimmed.range(of: " = ") {
            let key = String(trimmed[..<separator.lowerBound])
            guard !key.isEmpty else { return nil }
            return (key, String(trimmed[separator.upperBound...]))
        }
        // A value can be empty ("properties = "); trimming ate the trailing space.
        if trimmed.hasSuffix(" =") {
            let key = String(trimmed.dropLast(2))
            guard !key.isEmpty else { return nil }
            return (key, "")
        }
        return nil
    }

    /// "-" (legacy list) and 0 (services table) both mean not running.
    private static func parsePID(_ token: Substring) -> pid_t?? {
        if token == "-" { return .some(nil) }
        guard let value = pid_t(token) else { return nil }
        return .some(value > 0 ? value : nil)
    }

    /// "-" means the job never exited. Negative values are the signal that
    /// terminated it.
    private static func parseExitStatus(_ token: Substring) -> Int?? {
        if token == "-" { return .some(nil) }
        guard let value = Int(token) else { return nil }
        return .some(value)
    }

    /// First double-quoted run in a message, e.g. the label in
    /// `Could not find service "com.foo" in domain for system`.
    private static func quotedName(in text: String) -> String? {
        guard let open = text.firstIndex(of: "\"") else { return nil }
        let after = text.index(after: open)
        guard let close = text[after...].firstIndex(of: "\"") else { return nil }
        let name = String(text[after..<close])
        return name.isEmpty ? nil : name
    }
}
