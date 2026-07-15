import SwiftUI
import LaunchdKit

struct SidebarView: View {
    @Bindable var store: ServiceStore

    var body: some View {
        List(selection: $store.selectedSection) {
            ForEach(SidebarSection.allCases) { section in
                Label(section.displayName, systemImage: section.symbolName)
                    .badge(store.count(for: section))
                    .tag(section)
            }
        }
        .navigationSplitViewColumnWidth(min: 190, ideal: 210)
    }
}
