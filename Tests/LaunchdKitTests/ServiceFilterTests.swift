import Foundation
import Testing
@testable import LaunchdKit

private let testUID: uid_t = 501

private func plist(_ label: String, source: PlistSource, program: String? = nil,
                   programArguments: [String]? = nil) -> ServicePlist {
    var content: [String: PlistValue] = ["Label": .string(label)]
    if let program { content["Program"] = .string(program) }
    if let programArguments {
        content["ProgramArguments"] = .array(programArguments.map { .string($0) })
    }
    return ServicePlist(url: URL(filePath: "/fixtures/\(label).plist"),
                        source: source, label: label, content: content)
}

private func record(_ label: String, domain: ServiceDomain, plist servicePlist: ServicePlist? = nil,
                    runtime: RuntimeJobInfo? = nil) -> ServiceRecord {
    let kind = servicePlist?.source.kind ?? (domain == .system ? ServiceKind.daemon : .agent)
    return ServiceRecord(label: label, domain: domain, kind: kind,
                         plist: servicePlist, runtime: runtime)
}

@Suite struct SidebarSectionProperties {

    @Test func idIsRawValue() {
        for section in SidebarSection.allCases {
            #expect(section.id == section.rawValue)
        }
    }

    @Test func displayNamesAndSymbolsAreDistinctAndNonEmpty() {
        let names = SidebarSection.allCases.map(\.displayName)
        let symbols = SidebarSection.allCases.map(\.symbolName)
        #expect(names.allSatisfy { !$0.isEmpty })
        #expect(symbols.allSatisfy { !$0.isEmpty })
        #expect(Set(names).count == SidebarSection.allCases.count)
        #expect(Set(symbols).count == SidebarSection.allCases.count)
    }
}

@Suite struct ServiceFilterSections {

    // One record per membership scenario, spanning every PlistSource and
    // every domain shape.
    let appleDaemon = record("com.apple.mDNSResponder", domain: .system,
                             plist: plist("com.apple.mDNSResponder", source: .appleDaemons))
    let globalDaemon = record("com.example.gdaemon", domain: .system,
                              plist: plist("com.example.gdaemon", source: .globalDaemons))
    let systemRuntime = record("com.example.sysruntime", domain: .system,
                               runtime: RuntimeJobInfo(label: "com.example.sysruntime", pid: 10))
    let appleAgent = record("com.apple.Finder", domain: .gui(testUID),
                            plist: plist("com.apple.Finder", source: .appleAgents))
    let globalAgent = record("com.example.gagent", domain: .gui(testUID),
                             plist: plist("com.example.gagent", source: .globalAgents))
    let myAgent = record("com.example.mine", domain: .gui(testUID),
                         plist: plist("com.example.mine", source: .userAgents))
    let guiRuntime = record("com.example.guiruntime", domain: .gui(testUID),
                            runtime: RuntimeJobInfo(label: "com.example.guiruntime", pid: nil))
    let userRuntime = record("com.example.userruntime", domain: .user(testUID),
                             runtime: RuntimeJobInfo(label: "com.example.userruntime", pid: 77))

    var all: [ServiceRecord] {
        [appleDaemon, globalDaemon, systemRuntime, appleAgent,
         globalAgent, myAgent, guiRuntime, userRuntime]
    }

    @Test func allSectionReturnsEverythingUnchanged() {
        #expect(ServiceFilter.records(all, in: .all) == all)
    }

    @Test func systemDaemonsIsTheSystemDomain() {
        #expect(ServiceFilter.records(all, in: .systemDaemons)
            == [appleDaemon, globalDaemon, systemRuntime])
    }

    @Test func globalAgentsIsGuiRecordsFromAppleOrGlobalAgentDirectories() {
        #expect(ServiceFilter.records(all, in: .globalAgents) == [appleAgent, globalAgent])
    }

    @Test func myAgentsIsTheUserAgentsSource() {
        #expect(ServiceFilter.records(all, in: .myAgents) == [myAgent])
    }

    @Test func runtimeOnlyIsRecordsWithoutAPlist() {
        #expect(ServiceFilter.records(all, in: .runtimeOnly)
            == [systemRuntime, guiRuntime, userRuntime])
    }

    @Test func emptyInputYieldsEmptyForEverySection() {
        for section in SidebarSection.allCases {
            #expect(ServiceFilter.records([], in: section).isEmpty)
        }
    }

    @Test func userDomainJoinedBackgroundAgentStaysInGlobalAgents() {
        // A Background-session agent joins the user domain, but its section
        // is decided by the plist source, not the domain it joined.
        let background = record("com.apple.contactsd", domain: .user(testUID),
                                plist: plist("com.apple.contactsd", source: .appleAgents),
                                runtime: RuntimeJobInfo(label: "com.apple.contactsd", pid: 1703))
        let records = all + [background]
        #expect(ServiceFilter.records(records, in: .globalAgents)
            == [appleAgent, globalAgent, background])
        // It is plist-backed, so it must not leak into Runtime Only.
        #expect(!ServiceFilter.records(records, in: .runtimeOnly).contains(background))
    }
}

@Suite struct SelectionSurvival {

    let tccd = record("com.apple.tccd", domain: .system,
                      plist: plist("com.apple.tccd", source: .appleDaemons))
    let agent = record("com.example.gagent", domain: .gui(testUID),
                       plist: plist("com.example.gagent", source: .globalAgents))

    var all: [ServiceRecord] { [tccd, agent] }

    @Test func selectionSurvivesRefreshRegardlessOfSearch() {
        // The predicate never sees the search text: a record that is still
        // in its section survives even when a search would exclude it.
        #expect(ServiceFilter.selectionSurvives(id: tccd.id, records: all, section: .all))
        #expect(ServiceFilter.selectionSurvives(id: tccd.id, records: all, section: .systemDaemons))
    }

    @Test func selectionDiesWhenRecordDisappears() {
        #expect(!ServiceFilter.selectionSurvives(id: tccd.id, records: [agent], section: .all))
    }

    @Test func selectionDiesWhenSectionExcludesRecord() {
        #expect(!ServiceFilter.selectionSurvives(id: tccd.id, records: all, section: .globalAgents))
        #expect(!ServiceFilter.selectionSurvives(id: agent.id, records: all, section: .systemDaemons))
    }
}

@Suite struct ServiceFilterSearch {

    let finder = record("com.apple.Finder", domain: .gui(testUID),
                        plist: plist("com.apple.Finder", source: .appleAgents,
                                     program: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"))
    let sshd = record("com.openssh.sshd", domain: .system,
                      plist: plist("com.openssh.sshd", source: .appleDaemons,
                                   programArguments: ["/usr/libexec/sshd-keygen-wrapper"]))
    let bare = record("com.example.bare", domain: .gui(testUID),
                      runtime: RuntimeJobInfo(label: "com.example.bare", pid: 5))

    var all: [ServiceRecord] { [finder, sshd, bare] }

    @Test func emptyQueryReturnsInputUnchanged() {
        #expect(ServiceFilter.search(all, query: "") == all)
    }

    @Test func whitespaceOnlyQueryReturnsInputUnchanged() {
        #expect(ServiceFilter.search(all, query: "   \t\n") == all)
    }

    @Test func labelFragmentMatches() {
        #expect(ServiceFilter.search(all, query: "finder") == [finder])
        #expect(ServiceFilter.search(all, query: "openssh") == [sshd])
    }

    @Test func programPathFragmentMatches() {
        // "CoreServices" only appears in Finder's Program path.
        #expect(ServiceFilter.search(all, query: "CoreServices") == [finder])
    }

    @Test func programArgumentsPathFragmentMatches() {
        // sshd's path comes from ProgramArguments[0], not Program.
        #expect(ServiceFilter.search(all, query: "libexec") == [sshd])
    }

    @Test func matchingIsCaseInsensitive() {
        #expect(ServiceFilter.search(all, query: "FINDER") == [finder])
        #expect(ServiceFilter.search(all, query: "coreservices") == [finder])
    }

    @Test func queryIsTrimmedBeforeMatching() {
        #expect(ServiceFilter.search(all, query: "  finder  ") == [finder])
    }

    @Test func recordWithoutPlistMatchesByLabelOnly() {
        #expect(ServiceFilter.search(all, query: "bare") == [bare])
    }

    @Test func noHitsYieldsEmpty() {
        #expect(ServiceFilter.search(all, query: "zzz-no-such-service").isEmpty)
    }
}
