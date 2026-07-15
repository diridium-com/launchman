import Foundation

/// The merge that produces what the UI shows: on-disk definitions joined
/// with live domain snapshots into one ServiceRecord per (domain, label).
public enum ServiceCatalog {

    /// Every plist yields a record; daemon plists join the system snapshot,
    /// agent plists join the gui or user snapshot that carries their label.
    /// Snapshot services with no plist become runtime-only records. The
    /// same label may appear in several domains and yields a separate
    /// record for each.
    public static func merge(plists: [ServicePlist], snapshots: [DomainSnapshot],
                             uid: uid_t) -> [ServiceRecord] {
        struct Key: Hashable {
            var domain: ServiceDomain
            var label: String
        }

        // First snapshot per domain wins; duplicates would be a caller bug.
        var snapshotByDomain: [ServiceDomain: DomainSnapshot] = [:]
        for snapshot in snapshots where snapshotByDomain[snapshot.domain] == nil {
            snapshotByDomain[snapshot.domain] = snapshot
        }

        var runtimeByKey: [Key: RuntimeJobInfo] = [:]
        for (domain, snapshot) in snapshotByDomain {
            for job in snapshot.services {
                let key = Key(domain: domain, label: job.label)
                if runtimeByKey[key] == nil { runtimeByKey[key] = job }
            }
        }

        // Group plists by identity, ordered so the canonical location wins
        // when a name is shadowed (PlistSource.allCases order, then input
        // order for ties within one source).
        let sourceRank = Dictionary(uniqueKeysWithValues: PlistSource.allCases.enumerated().map { ($1, $0) })
        let ordered = plists.enumerated()
            .sorted { (sourceRank[$0.element.source]!, $0.offset) < (sourceRank[$1.element.source]!, $1.offset) }
            .map(\.element)

        var groupOrder: [Key] = []
        var groups: [Key: [ServicePlist]] = [:]
        for plist in ordered {
            let key = Key(domain: plist.source.domain(uid: uid), label: plist.label)
            if groups[key] == nil { groupOrder.append(key) }
            groups[key, default: []].append(plist)
        }

        var records: [ServiceRecord] = []
        var claimed: Set<Key> = []

        for key in groupOrder {
            let group = groups[key]!
            let winner = group[0]

            // launchd bootstraps agents into either the gui or the user
            // (Background) session of the per-user domain; join whichever
            // snapshot actually carries the label so status and pid are
            // truthful. gui wins when both carry it, and the user job then
            // stays visible as its own runtime-only record below. Daemons
            // join system only.
            let joinDomain: ServiceDomain
            if winner.source.kind == .daemon {
                joinDomain = .system
            } else if runtimeByKey[Key(domain: .gui(uid), label: key.label)] != nil {
                joinDomain = .gui(uid)
            } else if runtimeByKey[Key(domain: .user(uid), label: key.label)] != nil {
                joinDomain = .user(uid)
            } else {
                joinDomain = .gui(uid)
            }

            let joinKey = Key(domain: joinDomain, label: key.label)
            claimed.insert(joinKey)
            records.append(ServiceRecord(
                label: key.label,
                domain: joinDomain,
                kind: winner.source.kind,
                plist: winner,
                runtime: runtimeByKey[joinKey],
                disabledOverride: snapshotByDomain[joinDomain]?.disabledOverrides[key.label]))

            // Shadowed definitions stay visible instead of silently
            // disappearing; shadowedCopyIndex keeps their record id
            // distinct without touching the label.
            for (offset, loser) in group.dropFirst().enumerated() {
                records.append(ServiceRecord(
                    label: key.label,
                    domain: joinDomain,
                    kind: loser.source.kind,
                    plist: loser,
                    shadowedCopyIndex: offset + 1))
            }
        }

        for (domain, snapshot) in snapshotByDomain {
            for job in snapshot.services {
                let key = Key(domain: domain, label: job.label)
                guard !claimed.contains(key) else { continue }
                claimed.insert(key)
                records.append(ServiceRecord(
                    label: job.label,
                    domain: domain,
                    kind: domain == .system ? .daemon : .agent,
                    runtime: job,
                    disabledOverride: snapshot.disabledOverrides[job.label]))
            }
        }

        return records.sorted {
            ($0.label, $0.domain.description) < ($1.label, $1.domain.description)
        }
    }
}
