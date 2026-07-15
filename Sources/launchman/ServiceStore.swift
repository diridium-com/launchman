import Foundation
import LaunchdKit
import Observation

/// Observable state behind the whole browser window. All mutation happens on
/// the main actor; the slow work (plist scan, launchctl) runs off it.
@MainActor
@Observable
final class ServiceStore {
    private(set) var records: [ServiceRecord] = []
    private(set) var isLoading = false
    var lastError: String?
    private(set) var lastRefresh: Date?
    var searchText = ""
    var selectedSection: SidebarSection = .all
    var selectedRecordID: String?

    private let launchctl: Launchctl
    private let home: URL
    private let uid: uid_t

    init(launchctl: Launchctl = Launchctl(),
         home: URL = FileManager.default.homeDirectoryForCurrentUser,
         uid: uid_t = getuid()) {
        self.launchctl = launchctl
        self.home = home
        self.uid = uid
    }

    // MARK: - Derived views of the record set

    var sectionRecords: [ServiceRecord] {
        ServiceFilter.records(records, in: selectedSection)
    }

    var visibleRecords: [ServiceRecord] {
        ServiceFilter.search(sectionRecords, query: searchText)
    }

    func count(for section: SidebarSection) -> Int {
        ServiceFilter.records(records, in: section).count
    }

    var selectedRecord: ServiceRecord? {
        guard let selectedRecordID else { return nil }
        return records.first { $0.id == selectedRecordID }
    }

    /// Drop a selection whose record left the data or the current section.
    /// Search text is deliberately ignored: a refresh must not clear a
    /// selection the search box merely hides.
    func pruneSelection() {
        guard let id = selectedRecordID else { return }
        if !ServiceFilter.selectionSurvives(id: id, records: records, section: selectedSection) {
            selectedRecordID = nil
        }
    }

    // MARK: - Loading

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        let launchctl = self.launchctl
        let home = self.home
        let uid = self.uid

        let plistTask = Task.detached(priority: .userInitiated) {
            PlistCatalog.scanAll(home: home)
        }

        // print-disabled is the authoritative override sweep for the domains
        // that persist overrides. launchd keeps one per-user override store,
        // so the gui sweep folds into BOTH the gui and user snapshots below.
        let targets: [(domain: ServiceDomain, sweepDisabled: Bool)] = [
            (.system, true),
            (.gui(uid), true),
            (.user(uid), false),
        ]

        let results = await withTaskGroup(
            of: (index: Int, snapshot: DomainSnapshot?, sweep: [String: Bool]?, errors: [String]).self
        ) { group in
            for (index, target) in targets.enumerated() {
                group.addTask {
                    var errors: [String] = []
                    var snapshot: DomainSnapshot?
                    var sweep: [String: Bool]?
                    do {
                        snapshot = try await launchctl.domainSnapshot(target.domain)
                    } catch {
                        errors.append("\(target.domain): \(error.localizedDescription)")
                    }
                    if target.sweepDisabled, snapshot != nil {
                        do {
                            sweep = try await launchctl.disabledOverrides(target.domain)
                        } catch {
                            errors.append("print-disabled \(target.domain): \(error.localizedDescription)")
                        }
                    }
                    return (index, snapshot, sweep, errors)
                }
            }
            var collected: [(index: Int, snapshot: DomainSnapshot?, sweep: [String: Bool]?, errors: [String])] = []
            for await result in group {
                collected.append(result)
            }
            return collected.sorted { $0.index < $1.index }
        }

        // A failed domain must not sink the refresh: keep what succeeded.
        let guiSweep = results.first { $0.snapshot?.domain == .gui(uid) }?.sweep
        var snapshots: [DomainSnapshot] = []
        for result in results {
            guard var snapshot = result.snapshot else { continue }
            let sweep: [String: Bool]? = if case .user = snapshot.domain { guiSweep } else { result.sweep }
            if let sweep {
                snapshot.disabledOverrides.merge(sweep) { _, authoritative in authoritative }
            }
            snapshots.append(snapshot)
        }
        let errors = results.flatMap(\.errors)

        records = ServiceCatalog.merge(plists: await plistTask.value, snapshots: snapshots, uid: uid)
        lastRefresh = Date()
        lastError = errors.isEmpty ? nil : errors.joined(separator: "\n")
        pruneSelection()
    }

    /// Per-service `launchctl print`, fetched on demand by the detail view.
    func detail(for record: ServiceRecord) async -> Result<JobDetail, any Error> {
        do {
            return .success(try await launchctl.jobDetail(domain: record.domain, label: record.label))
        } catch {
            return .failure(error)
        }
    }
}
