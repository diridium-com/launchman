import SwiftUI
import AppKit
import LaunchdKit

struct ServiceDetailView: View {
    let store: ServiceStore

    var body: some View {
        if let record = store.selectedRecord {
            ServiceDetail(record: record, store: store)
        } else {
            ContentUnavailableView(
                "No Selection",
                systemImage: "square.dashed",
                description: Text("Select a service to inspect its definition and live state."))
        }
    }
}

private struct ServiceDetail: View {
    let record: ServiceRecord
    let store: ServiceStore

    private enum LiveDetail {
        case loading
        case loaded(JobDetail)
        case failed(any Error)
    }

    /// Refetch live detail when the selection or the record set changes.
    private struct FetchKey: Equatable {
        var recordID: String
        var refresh: Date?
    }

    @State private var liveDetail: LiveDetail = .loading
    @State private var plistFileMissing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding()
            Divider()
            Form {
                factsSection
                definitionSection
                liveDetailSection
            }
            .formStyle(.grouped)
        }
        .task(id: FetchKey(recordID: record.id, refresh: store.lastRefresh)) {
            liveDetail = .loading
            plistFileMissing = record.plist.map {
                !FileManager.default.fileExists(atPath: $0.url.path)
            } ?? false
            let result = await store.detail(for: record)
            // A superseded fetch must never write under a newer selection's
            // header: bail on cancellation and re-key to the record id.
            guard !Task.isCancelled, store.selectedRecordID == record.id else { return }
            switch result {
            case .success(let detail):
                liveDetail = .loaded(detail)
            case .failure(let error):
                if error is CancellationError { return }
                liveDetail = .failed(error)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(record.label)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if record.isSIPProtected {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.secondary)
                        .help("Defined under /System, protected by SIP")
                }
            }
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    Image(systemName: record.status == .notLoaded ? "circle" : "circle.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(statusColor)
                    Text(statusPhrase)
                }
                Text("\(record.kind.rawValue) in \(record.domain.description)")
                    .foregroundStyle(.secondary)
                if let override = record.disabledOverride {
                    Text(override ? "disabled by override" : "enabled by override")
                        .font(.caption)
                        .foregroundStyle(override ? .orange : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().strokeBorder(.secondary.opacity(0.5)))
                }
            }
            .font(.callout)
        }
    }

    private var statusPhrase: String {
        switch record.status {
        case .running:
            if let pid = record.runtime?.pid { "Running pid \(pid)" } else { "Running" }
        case .loaded:
            "Loaded"
        case .notLoaded:
            "Not loaded"
        }
    }

    private var statusColor: Color {
        switch record.status {
        case .running: .green
        case .loaded: .gray
        case .notLoaded: .secondary
        }
    }

    // MARK: - Core facts

    private var factsSection: some View {
        Section("Overview") {
            LabeledContent("Status", value: statusPhrase)
            LabeledContent("Domain", value: record.domain.description)
            LabeledContent("Kind", value: record.kind.rawValue)
            LabeledContent("Override", value: overrideText)
            if let pid = record.runtime?.pid {
                LabeledContent("PID", value: String(pid))
            }
            if let exit = record.runtime?.lastExitStatus {
                LabeledContent("Last exit status", value: exit < 0 ? "signal \(-exit)" : String(exit))
            }
            if let source = record.plist?.source {
                LabeledContent("Source", value: source.displayName)
            }
            if record.isSIPProtected {
                LabeledContent("SIP", value: "Protected, read-only")
            }
        }
    }

    private var overrideText: String {
        switch record.disabledOverride {
        case true?: "Disabled"
        case false?: "Enabled (explicit)"
        case nil: "None"
        }
    }

    // MARK: - On-disk definition

    @ViewBuilder private var definitionSection: some View {
        if let plist = record.plist {
            Section("Definition") {
                if record.isShadowedCopy {
                    Label("Shadowed copy: launchd uses a different file that defines the same label.",
                          systemImage: "square.stack.3d.up.slash")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("File") {
                    HStack(spacing: 8) {
                        Text(plist.url.path)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if plistFileMissing {
                            Label("File no longer exists on disk", systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            Button("Show in Finder") {
                                if FileManager.default.fileExists(atPath: plist.url.path) {
                                    NSWorkspace.shared.activateFileViewerSelecting([plist.url])
                                } else {
                                    plistFileMissing = true
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                }
                if let program = plist.program {
                    LabeledContent("Program", value: program)
                }
                if let loadError = plist.loadError {
                    Label(loadError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                if let content = plist.content {
                    PlistTreeView(content: content)
                }
            }
        }
    }

    // MARK: - Live launchctl detail

    @ViewBuilder private var liveDetailSection: some View {
        Section("Live Detail") {
            switch liveDetail {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Querying launchctl")
                        .foregroundStyle(.secondary)
                }
            case .failed(let error):
                switch failureNote(for: error) {
                case .notLoaded:
                    Label("This service is not loaded, so launchd has no live state to report.",
                          systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                case .needsRoot:
                    Label("Reading live detail for this service requires root. Coming with the privileged helper in a later milestone.",
                          systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                case .message(let text):
                    Text(text)
                        .textSelection(.enabled)
                }
            case .loaded(let detail):
                if detail.fields.isEmpty {
                    Text("launchctl reported no top-level fields.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(detail.fields) { field in
                        LabeledContent(field.name, value: field.value)
                    }
                }
                DisclosureGroup("Raw output") {
                    ScrollView([.horizontal, .vertical]) {
                        Text(detail.raw)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(4)
                    }
                    .frame(height: 260)
                }
            }
        }
    }

    private enum FailureNote {
        case notLoaded
        case needsRoot
        case message(String)
    }

    /// The note follows the actual error, never the domain: a not-loaded
    /// service has no live state anywhere, root or not.
    private func failureNote(for error: any Error) -> FailureNote {
        if let launchctlError = error as? LaunchctlError {
            switch launchctlError {
            case .serviceNotFound where record.status == .notLoaded:
                return .notLoaded
            case .permissionDenied:
                return .needsRoot
            default:
                break
            }
        }
        return .message(error.localizedDescription)
    }
}
