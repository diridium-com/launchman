import Foundation

/// The fixed sections of the browser sidebar.
public enum SidebarSection: String, CaseIterable, Identifiable, Sendable {
    case all
    case systemDaemons
    case globalAgents
    case myAgents
    case runtimeOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: "All Services"
        case .systemDaemons: "System Daemons"
        case .globalAgents: "Global Agents"
        case .myAgents: "My Agents"
        case .runtimeOnly: "Runtime Only"
        }
    }

    /// SF Symbol shown next to the section name.
    public var symbolName: String {
        switch self {
        case .all: "square.grid.2x2"
        case .systemDaemons: "gearshape.2"
        case .globalAgents: "globe"
        case .myAgents: "person"
        case .runtimeOnly: "bolt"
        }
    }
}

/// Pure record filtering shared by the UI and its tests.
public enum ServiceFilter {

    /// The subset of records a sidebar section shows. Input order is kept.
    public static func records(_ records: [ServiceRecord], in section: SidebarSection) -> [ServiceRecord] {
        switch section {
        case .all:
            records
        case .systemDaemons:
            records.filter { $0.domain == .system }
        case .globalAgents:
            // Classified by source, not domain: agent plists may join the
            // gui or the user (Background) session of the per-user domain.
            records.filter {
                $0.plist?.source == .appleAgents || $0.plist?.source == .globalAgents
            }
        case .myAgents:
            records.filter { $0.plist?.source == .userAgents }
        case .runtimeOnly:
            records.filter { $0.plist == nil }
        }
    }

    /// Whether a selected record id should survive a data refresh.
    /// Membership is tested against the section-filtered records only,
    /// never the search text, so a refresh cannot drop a selection the
    /// search box merely hides. False when the record disappeared from
    /// the data or does not belong to the section.
    public static func selectionSurvives(id: String, records: [ServiceRecord],
                                         section: SidebarSection) -> Bool {
        self.records(records, in: section).contains { $0.id == id }
    }

    /// Case-insensitive substring match over label and program path. The
    /// query is trimmed first; an effectively empty query filters nothing.
    public static func search(_ records: [ServiceRecord], query: String) -> [ServiceRecord] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return records }
        return records.filter { record in
            record.label.range(of: needle, options: .caseInsensitive) != nil
                || record.plist?.program?.range(of: needle, options: .caseInsensitive) != nil
        }
    }
}
