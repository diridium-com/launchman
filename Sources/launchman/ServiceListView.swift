import SwiftUI
import LaunchdKit

struct ServiceListView: View {
    @Bindable var store: ServiceStore

    var body: some View {
        VStack(spacing: 0) {
            if let error = store.lastError {
                ErrorBanner(text: error) { store.lastError = nil }
                Divider()
            }
            if store.visibleRecords.isEmpty {
                emptyState
            } else {
                List(store.visibleRecords, selection: $store.selectedRecordID) { record in
                    ServiceRow(record: record)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            countFooter
        }
        .searchable(text: $store.searchText, prompt: "Label or program path")
        .navigationTitle(store.selectedSection.displayName)
        .navigationSplitViewColumnWidth(min: 300, ideal: 360)
    }

    @ViewBuilder private var emptyState: some View {
        // Until the first load lands there is no data to search, so a
        // "No Results" verdict would be a lie; show the loading state.
        if store.isLoading && store.records.isEmpty {
            ProgressView("Loading services")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !store.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView.search(text: store.searchText)
        } else if store.isLoading {
            ProgressView("Loading services")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(
                "No Services",
                systemImage: "tray",
                description: Text("Nothing to show in \(store.selectedSection.displayName)."))
        }
    }

    private var countFooter: some View {
        let visible = store.visibleRecords.count
        let total = store.sectionRecords.count
        return Text(visible == total ? "\(total) services" : "\(visible) of \(total) services")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(.bar)
    }
}

private struct ServiceRow: View {
    let record: ServiceRecord

    var body: some View {
        HStack(spacing: 8) {
            statusDot
            Text(record.label)
                .lineLimit(1)
                .truncationMode(.middle)
            if record.isSIPProtected {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Defined under /System, protected by SIP")
            }
            if record.disabledOverride == true {
                Text("disabled")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().strokeBorder(.orange.opacity(0.6)))
            }
            if record.isShadowedCopy {
                Text("shadowed")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().strokeBorder(.secondary.opacity(0.6)))
                    .help("launchd uses a different file that defines the same label")
            }
            Spacer(minLength: 4)
            if let pid = record.runtime?.pid {
                Text(String(pid))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .help(record.label)
    }

    private var statusDot: some View {
        Image(systemName: record.status == .notLoaded ? "circle" : "circle.fill")
            .font(.system(size: 9))
            .foregroundStyle(statusColor)
            .help(statusHelp)
    }

    private var statusColor: Color {
        switch record.status {
        case .running: .green
        case .loaded: .gray
        case .notLoaded: .secondary
        }
    }

    private var statusHelp: String {
        switch record.status {
        case .running: "Running"
        case .loaded: "Loaded, not running"
        case .notLoaded: "Not loaded"
        }
    }
}

private struct ErrorBanner: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            Text(text)
                .font(.callout)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            Button(action: dismiss) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(8)
        .background(.yellow.opacity(0.12))
    }
}
